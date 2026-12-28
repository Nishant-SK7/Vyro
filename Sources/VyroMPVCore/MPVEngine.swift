import CLibMPV
import Foundation

/// Lightweight observable clock isolated from `MPVEngine` so `time-pos` ticks only redraw
/// the timeline seekbar — never the whole player window, inspector, or glass overlays.
public final class MPVPlaybackClock: ObservableObject {
    @Published public var position: Double = 0
    public init() {}
}

/// Main-actor observable controller wrapping libmpv (`mpv_handle` + `mpv_render_context`).
/// Uses event-driven `mpv_observe_property` callbacks rather than continuous polling.
public final class MPVEngine: ObservableObject {
    public let clock = MPVPlaybackClock()
    public private(set) var handle: OpaquePointer?
    private let eventQueue = DispatchQueue(label: "com.vyro.mpv.events", qos: .userInitiated)
    private var isShuttingDown = false
    private let lock = NSRecursiveLock()

    public let anime4KManager = Anime4KManager()
    public let trackSelector = SmartTrackSelector()

    // Observable player state (updated on main queue).
    @Published public var isPaused: Bool = true
    @Published public var isIdle: Bool = true
    @Published public var isBuffering: Bool = false
    public var position: Double {
        get { clock.position }
        set { clock.position = newValue }
    }
    @Published public var duration: Double = 0
    @Published public var volume: Double = 100
    @Published public var isMuted: Bool = false
    @Published public var speed: Double = 1.0
    @Published public var pitchCorrection: Bool = true
    @Published public var mediaTitle: String = ""
    @Published public var currentPath: String = ""
    @Published public var videoWidth: Int = 0
    @Published public var videoHeight: Int = 0
    @Published public var videoAspect: Double = 16.0 / 9.0
    @Published public var audioTracks: [TrackInfo] = []
    @Published public var subtitleTracks: [TrackInfo] = []
    @Published public var chapters: [ChapterInfo] = []
    @Published public var audioDevices: [AudioDeviceInfo] = []
    @Published public var currentAudioDevice: String = "auto"
    @Published public var selectedAudioID: Int = 0
    @Published public var selectedSubtitleID: Int = 0
    @Published public var selectedSecondarySubtitleID: Int = 0
    @Published public var audioDelay: Double = 0
    @Published public var subtitleDelay: Double = 0
    @Published public var subtitleScale: Double = 1.0
    @Published public var subtitlePosition: Double = 100
    @Published public var abLoopA: Double?
    @Published public var abLoopB: Double?
    @Published public var repeatMode: RepeatMode = .off
    @Published public var anime4KMode: Anime4KManager.Mode = .off
    @Published public var anime4KQuality: Anime4KManager.Quality = .fast
    @Published public var videoFilters = VideoFilterState()
    @Published public var audioEQ = AudioEQState()
    @Published public var isRecording: Bool = false
    @Published public var osdMessage: String?
    @Published public var playbackError: String?

    /// Optional hook fired after file finishes loading (used by AppState to restore saved state).
    public var onFileLoaded: ((String) -> Void)?
    /// Optional hook fired when playback position should be persisted.
    public var onProgressCheckpoint: (() -> Void)?
    /// Optional hook fired when EOF is reached cleanly.
    public var onEOF: (() -> Void)?

    private var osdHideWorkItem: DispatchWorkItem?
    private var lastSavedSpeed: Double = 1.0
    private var isBoosted: Bool = false
    private var lastSelectedSubtitleID: Int = 0
    private var lastCheckpointTime: TimeInterval = 0
    private var lastPositionEmitTime: TimeInterval = 0
    private var isRenderContextReady = false
    private var pendingLoad: (path: String, title: String?, resumeAt: Double)?

    public init() {
        setupMPV()
    }

    deinit {
        shutdown()
    }

    private func setupMPV() {
        guard let mpv = mpv_create() else {
            return
        }
        self.handle = mpv

        // Core video & Apple Silicon hardware decoding.
        setOption("vo", "libmpv")
        // Zero-copy Apple Silicon VideoToolbox decode first with safe fallbacks.
        setOption("hwdec", "videotoolbox,videotoolbox-copy,auto-copy,no")
        setOption("hwdec-codecs", "all")
        setOption("background", "none")
        setOption("border-background", "none")
        setOption("background-color", "#00000000")
        // Fast, responsive seeking & smooth scrubbing cache.
        setOption("cache", "yes")
        setOption("demuxer-seekable-cache", "yes")
        setOption("demuxer-max-bytes", "150MiB")
        setOption("demuxer-max-back-bytes", "75MiB")
        setOption("hr-seek", "no")
        setOption("hr-seek-framedrop", "yes")
        setOption("vd-lavc-fast", "yes")
        setOption("keep-open", "yes")
        setOption("idle", "yes")
        setOption("input-default-bindings", "no")
        setOption("input-vo-keyboard", "no")
        setOption("osd-level", "0")
        setOption("audio-pitch-correction", "yes")
        setOption("volume-max", "200")
        setOption("alang", "")
        setOption("slang", "")
        setOption("sub-auto", "fuzzy")
        setOption("screenshot-format", "png")
        let desktop = FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask).first?.path ?? NSHomeDirectory()
        setOption("screenshot-directory", desktop)
        setOption("ytdl", "yes")
        setOption("msg-level", "all=warn")

        // Load user's optional mpv.conf if present.
        if let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first {
            let confDir = appSupport.appendingPathComponent("Vyro", isDirectory: true)
            try? FileManager.default.createDirectory(at: confDir, withIntermediateDirectories: true)
            setOption("config-dir", confDir.path)
            setOption("config", "yes")
        }

        guard mpv_initialize(mpv) >= 0 else {
            mpv_destroy(mpv)
            self.handle = nil
            return
        }

        observe("pause", format: MPV_FORMAT_FLAG)
        observe("idle-active", format: MPV_FORMAT_FLAG)
        observe("paused-for-cache", format: MPV_FORMAT_FLAG)
        observe("eof-reached", format: MPV_FORMAT_FLAG)
        observe("time-pos", format: MPV_FORMAT_DOUBLE)
        observe("duration", format: MPV_FORMAT_DOUBLE)
        observe("volume", format: MPV_FORMAT_DOUBLE)
        observe("mute", format: MPV_FORMAT_FLAG)
        observe("speed", format: MPV_FORMAT_DOUBLE)
        observe("media-title", format: MPV_FORMAT_STRING)
        observe("video-params/w", format: MPV_FORMAT_INT64)
        observe("video-params/h", format: MPV_FORMAT_INT64)
        observe("video-params/aspect", format: MPV_FORMAT_DOUBLE)
        observe("aid", format: MPV_FORMAT_INT64)
        observe("sid", format: MPV_FORMAT_INT64)
        observe("secondary-sid", format: MPV_FORMAT_INT64)
        observe("audio-delay", format: MPV_FORMAT_DOUBLE)
        observe("sub-delay", format: MPV_FORMAT_DOUBLE)
        observe("track-list/count", format: MPV_FORMAT_INT64)
        observe("chapter-list/count", format: MPV_FORMAT_INT64)
        observe("audio-device-list", format: MPV_FORMAT_STRING)

        mpv_request_log_messages(mpv, "warn")
        startEventLoop()
    }

    public func shutdown() {
        lock.lock()
        guard !isShuttingDown, let mpv = handle else {
            lock.unlock()
            return
        }
        isShuttingDown = true
        handle = nil
        lock.unlock()

        mpv_wakeup(mpv)
        mpv_terminate_destroy(mpv)
    }

    // MARK: - Low-level helpers

    private func setOption(_ name: String, _ value: String) {
        lock.lock()
        defer { lock.unlock() }
        guard let mpv = handle else { return }
        mpv_set_option_string(mpv, name, value)
    }

    private func observe(_ name: String, format: mpv_format) {
        lock.lock()
        defer { lock.unlock() }
        guard let mpv = handle else { return }
        mpv_observe_property(mpv, 0, name, format)
    }

    public func setPropertyString(_ name: String, _ value: String) {
        lock.lock()
        defer { lock.unlock() }
        guard let mpv = handle else { return }
        mpv_set_property_string(mpv, name, value)
    }

    public func setPropertyDouble(_ name: String, _ value: Double) {
        lock.lock()
        defer { lock.unlock() }
        guard let mpv = handle else { return }
        var v = value
        mpv_set_property(mpv, name, MPV_FORMAT_DOUBLE, &v)
    }

    public func setPropertyInt(_ name: String, _ value: Int64) {
        lock.lock()
        defer { lock.unlock() }
        guard let mpv = handle else { return }
        var v = value
        mpv_set_property(mpv, name, MPV_FORMAT_INT64, &v)
    }

    public func setPropertyFlag(_ name: String, _ value: Bool) {
        lock.lock()
        defer { lock.unlock() }
        guard let mpv = handle else { return }
        var v: Int32 = value ? 1 : 0
        mpv_set_property(mpv, name, MPV_FORMAT_FLAG, &v)
    }

    public func getPropertyString(_ name: String) -> String? {
        lock.lock()
        defer { lock.unlock() }
        guard let mpv = handle, let cstr = mpv_get_property_string(mpv, name) else { return nil }
        defer { mpv_free(cstr) }
        return String(cString: cstr)
    }

    public func getPropertyDouble(_ name: String) -> Double? {
        lock.lock()
        defer { lock.unlock() }
        guard let mpv = handle else { return nil }
        var v: Double = 0
        return mpv_get_property(mpv, name, MPV_FORMAT_DOUBLE, &v) >= 0 ? v : nil
    }

    public func getPropertyInt(_ name: String) -> Int64? {
        lock.lock()
        defer { lock.unlock() }
        guard let mpv = handle else { return nil }
        var v: Int64 = 0
        return mpv_get_property(mpv, name, MPV_FORMAT_INT64, &v) >= 0 ? v : nil
    }

    public func command(_ args: [String]) {
        lock.lock()
        defer { lock.unlock() }
        guard let mpv = handle else { return }
        var cStrings: [UnsafeMutablePointer<CChar>?] = args.map { strdup($0) }
        cStrings.append(nil)
        defer {
            for ptr in cStrings {
                if let ptr { free(ptr) }
            }
        }
        cStrings.withUnsafeMutableBufferPointer { buffer in
            buffer.baseAddress?.withMemoryRebound(to: UnsafePointer<CChar>?.self, capacity: buffer.count) { rebound in
                _ = mpv_command(mpv, rebound)
            }
        }
    }

    // MARK: - Event Loop

    private func startEventLoop() {
        eventQueue.async { [weak self] in
            while let self {
                self.lock.lock()
                let mpv = self.handle
                let stopping = self.isShuttingDown
                self.lock.unlock()
                guard !stopping, let mpv else { break }

                guard let event = mpv_wait_event(mpv, 0.25) else { continue }
                let eventId = event.pointee.event_id
                if eventId == MPV_EVENT_NONE { continue }
                if eventId == MPV_EVENT_SHUTDOWN { break }

                self.handleEvent(event.pointee)
            }
        }
    }

    private func handleEvent(_ event: mpv_event) {
        switch event.event_id {
        case MPV_EVENT_LOG_MESSAGE:
            if let dataPtr = event.data {
                let msg = dataPtr.assumingMemoryBound(to: mpv_event_log_message.self).pointee
                let prefix = String(cString: msg.prefix)
                let text = String(cString: msg.text).trimmingCharacters(in: .whitespacesAndNewlines)
                if !text.isEmpty {
                    NSLog("Vyro/mpv [%@]: %@", prefix, text)
                }
            }
        case MPV_EVENT_FILE_LOADED:
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.playbackError = nil
                self.refreshTracksAndChapters()
                self.onFileLoaded?(self.currentPath)
            }
        case MPV_EVENT_END_FILE:
            if let dataPtr = event.data {
                let endFile = dataPtr.assumingMemoryBound(to: mpv_event_end_file.self).pointee
                if endFile.reason == MPV_END_FILE_REASON_ERROR {
                    let errStr = String(cString: mpv_error_string(endFile.error))
                    DispatchQueue.main.async { [weak self] in
                        self?.playbackError = "Playback failed: \(errStr)"
                        self?.showOSD("Error: \(errStr)")
                    }
                }
            }
        case MPV_EVENT_PROPERTY_CHANGE:
            guard let dataPtr = event.data else { return }
            let prop = dataPtr.assumingMemoryBound(to: mpv_event_property.self).pointee
            let name = String(cString: prop.name)
            DispatchQueue.main.async { [weak self] in
                self?.handlePropertyChange(name: name, format: prop.format, data: prop.data)
            }
        default:
            break
        }
    }

    private func handlePropertyChange(name: String, format: mpv_format, data: UnsafeMutableRawPointer?) {
        switch name {
        case "pause":
            if format == MPV_FORMAT_FLAG, let data {
                isPaused = data.assumingMemoryBound(to: Int32.self).pointee != 0
                if isPaused {
                    onProgressCheckpoint?()
                }
            }
        case "idle-active":
            if format == MPV_FORMAT_FLAG, let data {
                isIdle = data.assumingMemoryBound(to: Int32.self).pointee != 0
            }
        case "paused-for-cache":
            if format == MPV_FORMAT_FLAG, let data {
                isBuffering = data.assumingMemoryBound(to: Int32.self).pointee != 0
            }
        case "eof-reached":
            if format == MPV_FORMAT_FLAG, let data, data.assumingMemoryBound(to: Int32.self).pointee != 0 {
                onEOF?()
            }
        case "time-pos":
            if format == MPV_FORMAT_DOUBLE, let data {
                let newPos = data.assumingMemoryBound(to: Double.self).pointee
                let now = Date.timeIntervalSinceReferenceDate
                // Emit immediately on seeks (>= 0.5s jump), otherwise ~4Hz to avoid SwiftUI churn while dragging UI.
                if abs(newPos - position) >= 0.5 || (now - lastPositionEmitTime) >= 0.25 {
                    lastPositionEmitTime = now
                    position = newPos
                }
                if now - lastCheckpointTime >= 5.0 {
                    lastCheckpointTime = now
                    onProgressCheckpoint?()
                }
            }
        case "duration":
            if format == MPV_FORMAT_DOUBLE, let data {
                duration = max(0, data.assumingMemoryBound(to: Double.self).pointee)
            }
        case "volume":
            if format == MPV_FORMAT_DOUBLE, let data {
                volume = data.assumingMemoryBound(to: Double.self).pointee
            }
        case "mute":
            if format == MPV_FORMAT_FLAG, let data {
                isMuted = data.assumingMemoryBound(to: Int32.self).pointee != 0
            }
        case "speed":
            if format == MPV_FORMAT_DOUBLE, let data {
                speed = data.assumingMemoryBound(to: Double.self).pointee
            }
        case "media-title":
            if let value = getPropertyString("media-title"), !value.isEmpty {
                mediaTitle = value
            }
        case "video-params/w":
            if format == MPV_FORMAT_INT64, let data {
                videoWidth = Int(data.assumingMemoryBound(to: Int64.self).pointee)
            }
        case "video-params/h":
            if format == MPV_FORMAT_INT64, let data {
                videoHeight = Int(data.assumingMemoryBound(to: Int64.self).pointee)
            }
        case "video-params/aspect":
            if format == MPV_FORMAT_DOUBLE, let data {
                let a = data.assumingMemoryBound(to: Double.self).pointee
                if a > 0.05 { videoAspect = a }
            }
        case "aid":
            let raw = Int(getPropertyInt("aid") ?? 0)
            selectedAudioID = raw > 0 ? raw : 0
        case "sid":
            let raw = Int(getPropertyInt("sid") ?? 0)
            selectedSubtitleID = raw > 0 ? raw : 0
        case "secondary-sid":
            let raw = Int(getPropertyInt("secondary-sid") ?? 0)
            selectedSecondarySubtitleID = raw > 0 ? raw : 0
        case "audio-delay":
            if format == MPV_FORMAT_DOUBLE, let data {
                audioDelay = data.assumingMemoryBound(to: Double.self).pointee
            }
        case "sub-delay":
            if format == MPV_FORMAT_DOUBLE, let data {
                subtitleDelay = data.assumingMemoryBound(to: Double.self).pointee
            }
        case "track-list/count", "chapter-list/count":
            refreshTracksAndChapters()
        case "audio-device-list":
            refreshAudioDevices()
        default:
            break
        }
    }

    // MARK: - Playback Controls

    public func markRenderContextReady() {
        lock.lock()
        isRenderContextReady = true
        let next = pendingLoad
        pendingLoad = nil
        lock.unlock()

        if let next {
            performLoad(path: next.path, title: next.title, resumeAt: next.resumeAt)
        }
    }

    public func markRenderContextDestroyed() {
        lock.lock()
        isRenderContextReady = false
        lock.unlock()
    }

    public func load(path: String, title: String? = nil, resumeAt: Double = 0) {
        playbackError = nil
        // Reset previous video's dimensions so the next video always sizes its window accurately.
        videoWidth = 0
        videoHeight = 0
        videoAspect = 0
        position = 0
        duration = 0
        currentPath = path
        if let title, !title.isEmpty {
            mediaTitle = title
        } else {
            mediaTitle = URL(fileURLWithPath: path).lastPathComponent
        }

        lock.lock()
        let ready = isRenderContextReady
        if !ready {
            pendingLoad = (path, title, resumeAt)
        }
        lock.unlock()

        guard ready else {
            NSLog("Vyro: Deferring loadfile until render context is ready")
            return
        }
        performLoad(path: path, title: title, resumeAt: resumeAt)
    }

    private func performLoad(path: String, title: String?, resumeAt: Double) {
        abLoopA = nil
        abLoopB = nil
        lastSelectedSubtitleID = 0
        command(["loadfile", path, "replace"])
        setPropertyFlag("pause", false)
        if resumeAt > 2.0 {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
                self?.seek(to: resumeAt, exact: true)
            }
        }
    }

    public func togglePlayPause() {
        command(["cycle", "pause"])
        showOSD(isPaused ? "Play" : "Pause")
    }

    public func setPaused(_ paused: Bool) {
        setPropertyFlag("pause", paused)
    }

    public func stop() {
        onProgressCheckpoint?()
        command(["stop"])
        position = 0
        duration = 0
        videoWidth = 0
        videoHeight = 0
        videoAspect = 0
    }

    public func seek(to seconds: Double, exact: Bool = true) {
        let clamped = max(0, duration > 0 ? min(seconds, duration) : seconds)
        command(["seek", String(format: "%.3f", clamped), exact ? "absolute+exact" : "absolute+keyframes"])
    }

    public func seek(by delta: Double, exact: Bool = false) {
        let mode = exact ? "relative+exact" : "relative+keyframes"
        command(["seek", String(format: "%.3f", delta), mode])
        let sign = delta >= 0 ? "+" : ""
        showOSD("\(sign)\(Int(delta))s")
    }

    public func frameStepForward() {
        command(["frame-step"])
        showOSD("Frame +1")
    }

    public func frameStepBackward() {
        command(["frame-back-step"])
        showOSD("Frame -1")
    }

    public func setSpeed(_ newSpeed: Double) {
        let clamped = min(max(newSpeed, PlaybackSpeedPresets.minSpeed), PlaybackSpeedPresets.maxSpeed)
        setPropertyDouble("speed", clamped)
        speed = clamped
        if !isBoosted {
            lastSavedSpeed = clamped
        }
        showOSD("Speed \(PlaybackSpeedPresets.label(for: clamped))")
    }

    public func beginTemporarySpeedBoost(boostSpeed: Double = 2.0) {
        guard !isBoosted else { return }
        lastSavedSpeed = speed
        isBoosted = true
        setPropertyDouble("speed", boostSpeed)
        speed = boostSpeed
        showOSD("\(PlaybackSpeedPresets.label(for: boostSpeed)) Boost")
    }

    public func endTemporarySpeedBoost() {
        guard isBoosted else { return }
        isBoosted = false
        setPropertyDouble("speed", lastSavedSpeed)
        speed = lastSavedSpeed
        showOSD("Speed \(PlaybackSpeedPresets.label(for: lastSavedSpeed))")
    }

    public func setPitchCorrection(_ enabled: Bool) {
        pitchCorrection = enabled
        setPropertyFlag("audio-pitch-correction", enabled)
    }

    public func setVolume(_ value: Double) {
        let clamped = min(max(value, 0), 200)
        setPropertyDouble("volume", clamped)
        volume = clamped
    }

    public func toggleMute() {
        command(["cycle", "mute"])
        showOSD(isMuted ? "Unmuted" : "Muted")
    }

    public func setAudioTrack(_ id: Int) {
        if id <= 0 {
            setPropertyString("aid", "no")
        } else {
            setPropertyInt("aid", Int64(id))
        }
        selectedAudioID = id
    }

    public func setSubtitleTrack(_ id: Int) {
        if id <= 0 {
            if selectedSubtitleID > 0 {
                lastSelectedSubtitleID = selectedSubtitleID
            }
            setPropertyString("sid", "no")
        } else {
            lastSelectedSubtitleID = id
            setPropertyInt("sid", Int64(id))
        }
        selectedSubtitleID = id
    }

    public func cycleAudioTrack() {
        guard !audioTracks.isEmpty else {
            showOSD("No audio tracks")
            return
        }
        if audioTracks.count == 1 {
            let only = audioTracks[0]
            setAudioTrack(only.id)
            showOSD("Audio: \(only.displayName)")
            return
        }
        let currentIdx = audioTracks.firstIndex(where: { $0.id == selectedAudioID }) ?? -1
        let next = audioTracks[(currentIdx + 1) % audioTracks.count]
        setAudioTrack(next.id)
        showOSD("Audio: \(next.displayName)")
    }

    public func cycleSubtitleTrack() {
        guard !subtitleTracks.isEmpty else {
            showOSD("No subtitle tracks")
            return
        }
        if selectedSubtitleID <= 0 {
            let first = subtitleTracks[0]
            setSubtitleTrack(first.id)
            showOSD("Subtitles: \(first.displayName)")
        } else if let idx = subtitleTracks.firstIndex(where: { $0.id == selectedSubtitleID }) {
            if idx + 1 < subtitleTracks.count {
                let next = subtitleTracks[idx + 1]
                setSubtitleTrack(next.id)
                showOSD("Subtitles: \(next.displayName)")
            } else {
                setSubtitleTrack(0)
                showOSD("Subtitles: Off")
            }
        } else {
            setSubtitleTrack(0)
            showOSD("Subtitles: Off")
        }
    }

    public func toggleSubtitles() {
        guard !subtitleTracks.isEmpty else {
            showOSD("No subtitle tracks")
            return
        }
        if selectedSubtitleID > 0 {
            lastSelectedSubtitleID = selectedSubtitleID
            setSubtitleTrack(0)
            showOSD("Subtitles: Off")
        } else if lastSelectedSubtitleID > 0,
                  let restored = subtitleTracks.first(where: { $0.id == lastSelectedSubtitleID }) {
            setSubtitleTrack(restored.id)
            showOSD("Subtitles: \(restored.displayName)")
        } else if let first = subtitleTracks.first {
            setSubtitleTrack(first.id)
            showOSD("Subtitles: \(first.displayName)")
        }
    }

    public func showPositionOSD() {
        let posText = Self.formatTime(position)
        if duration > 0 {
            let pct = Int(((position / duration) * 100).rounded())
            showOSD("\(posText) / \(Self.formatTime(duration)) (\(pct)%)")
        } else {
            showOSD(posText)
        }
    }

    public func nextChapter() {
        guard !chapters.isEmpty else {
            showOSD("No chapters")
            return
        }
        let currentIdx = chapters.lastIndex(where: { $0.time <= position + 0.5 }) ?? -1
        let targetIdx = min(currentIdx + 1, chapters.count - 1)
        if targetIdx == currentIdx && currentIdx == chapters.count - 1 {
            showOSD("Last chapter: \(chapters[currentIdx].title)")
            return
        }
        let chapter = chapters[max(0, targetIdx)]
        seek(to: chapter.time, exact: true)
        showOSD("Chapter: \(chapter.title)")
    }

    public func previousChapter() {
        guard !chapters.isEmpty else {
            showOSD("No chapters")
            return
        }
        let currentIdx = chapters.lastIndex(where: { $0.time <= position + 0.5 }) ?? 0
        // If more than 3 seconds into the current chapter, jump back to its start; otherwise go to previous.
        let targetIdx: Int
        if currentIdx >= 0 && (position - chapters[currentIdx].time) > 3.0 {
            targetIdx = currentIdx
        } else {
            targetIdx = max(0, currentIdx - 1)
        }
        let chapter = chapters[targetIdx]
        seek(to: chapter.time, exact: true)
        showOSD("Chapter: \(chapter.title)")
    }

    public func cycleRepeatMode() {
        let modes: [RepeatMode] = [.off, .all, .one]
        let idx = modes.firstIndex(of: repeatMode) ?? 0
        setRepeatMode(modes[(idx + 1) % modes.count])
    }

    public func cycleAspectRatio() {
        let all = AspectRatioPreset.allCases
        let idx = all.firstIndex(of: videoFilters.aspect) ?? 0
        let next = all[(idx + 1) % all.count]
        videoFilters.aspect = next
        applyVideoFilters()
        showOSD("Aspect Ratio: \(next.rawValue)")
    }

    public func cycleCropRatio() {
        let all = CropPreset.allCases
        let idx = all.firstIndex(of: videoFilters.crop) ?? 0
        let next = all[(idx + 1) % all.count]
        videoFilters.crop = next
        applyVideoFilters()
        showOSD("Crop: \(next.rawValue)")
    }

    public func toggleDeinterlace() {
        let next: DeinterlaceMode = (videoFilters.deinterlace == .off) ? .on : .off
        videoFilters.deinterlace = next
        applyVideoFilters()
        showOSD("Deinterlace: \(next.rawValue)")
    }

    public func cycleZoomMode() {
        let presets: [(zoom: Double, label: String)] = [
            (0.0, "100% (Fit)"),
            (0.15, "111%"),
            (0.32, "125%"),
            (0.58, "150%"),
            (1.0, "200%")
        ]
        let currentIdx = presets.firstIndex(where: { abs($0.zoom - videoFilters.zoom) < 0.05 }) ?? -1
        let next = presets[(currentIdx + 1) % presets.count]
        videoFilters.zoom = next.zoom
        applyVideoFilters()
        showOSD("Zoom: \(next.label)")
    }

    public func setSecondarySubtitleTrack(_ id: Int) {
        if id <= 0 {
            setPropertyString("secondary-sid", "no")
        } else {
            setPropertyInt("secondary-sid", Int64(id))
        }
        selectedSecondarySubtitleID = id
    }

    public func loadExternalSubtitle(url: URL) {
        command(["sub-add", url.path, "select"])
        showOSD("Loaded \(url.lastPathComponent)")
    }

    public func loadExternalAudio(url: URL) {
        command(["audio-add", url.path, "select"])
        showOSD("Loaded \(url.lastPathComponent)")
    }

    public func adjustAudioDelay(by deltaSeconds: Double) {
        let next = audioDelay + deltaSeconds
        setPropertyDouble("audio-delay", next)
        audioDelay = next
        showOSD(String(format: "Audio Delay %+.0f ms", next * 1000))
    }

    public func adjustSubtitleDelay(by deltaSeconds: Double) {
        let next = subtitleDelay + deltaSeconds
        setPropertyDouble("sub-delay", next)
        subtitleDelay = next
        showOSD(String(format: "Sub Delay %+.0f ms", next * 1000))
    }

    public func setSubtitleScale(_ scale: Double) {
        subtitleScale = scale
        setPropertyDouble("sub-scale", scale)
    }

    public func setSubtitlePosition(_ pos: Double) {
        subtitlePosition = pos
        setPropertyDouble("sub-pos", pos)
    }

    public func setAudioDevice(_ id: String) {
        currentAudioDevice = id
        setPropertyString("audio-device", id)
    }

    public func toggleABLoop() {
        if abLoopA == nil {
            abLoopA = position
            setPropertyDouble("ab-loop-a", position)
            showOSD(String(format: "A-B Loop A: %@", Self.formatTime(position)))
        } else if abLoopB == nil {
            abLoopB = position
            setPropertyDouble("ab-loop-b", position)
            showOSD("A-B Loop Active")
        } else {
            abLoopA = nil
            abLoopB = nil
            setPropertyString("ab-loop-a", "no")
            setPropertyString("ab-loop-b", "no")
            showOSD("A-B Loop Cleared")
        }
    }

    public func setRepeatMode(_ mode: RepeatMode) {
        repeatMode = mode
        switch mode {
        case .off: setPropertyString("loop-file", "no")
        case .one: setPropertyString("loop-file", "inf")
        case .all: setPropertyString("loop-file", "no")
        }
        showOSD("Repeat: \(mode.rawValue)")
    }

    public func takeSnapshot() {
        command(["screenshot", "video"])
        showOSD("Snapshot saved to Desktop")
    }

    public func toggleStatsOverlay() {
        command(["script-binding", "stats/display-stats-toggle"])
    }

    public func toggleRecording() {
        if isRecording {
            setPropertyString("stream-record", "")
            isRecording = false
            showOSD("Recording stopped")
        } else {
            let desktop = FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask).first ?? URL(fileURLWithPath: NSHomeDirectory())
            let stamp = Int(Date().timeIntervalSince1970)
            let out = desktop.appendingPathComponent("Vyro-Recording-\(stamp).mkv").path
            setPropertyString("stream-record", out)
            isRecording = true
            showOSD("Recording stream…")
        }
    }

    // MARK: - Video Filters & Geometry

    public func applyVideoFilters() {
        setPropertyDouble("brightness", videoFilters.brightness)
        setPropertyDouble("contrast", videoFilters.contrast)
        setPropertyDouble("saturation", videoFilters.saturation)
        setPropertyDouble("gamma", videoFilters.gamma)
        setPropertyDouble("hue", videoFilters.hue)
        setPropertyDouble("sharpen", videoFilters.sharpness)
        setPropertyDouble("video-zoom", videoFilters.zoom)
        setPropertyDouble("video-pan-x", videoFilters.panX)
        setPropertyDouble("video-pan-y", videoFilters.panY)
        setPropertyInt("video-rotate", Int64(videoFilters.rotate))
        setPropertyString("video-aspect-override", videoFilters.aspect.mpvValue)
        setPropertyString("deinterlace", videoFilters.deinterlace.mpvValue)
        setPropertyString("deband", videoFilters.deband == .gpu ? "yes" : "no")

        var vfParts: [String] = []
        if videoFilters.flipHorizontal { vfParts.append("hflip") }
        if videoFilters.flipVertical { vfParts.append("vflip") }
        if videoFilters.deband == .cpu { vfParts.append("gradfun=radius=12") }
        if videoFilters.crop != .none {
            let ratio: String
            switch videoFilters.crop {
            case .r16x9: ratio = "16/9"
            case .r21x9: ratio = "21/9"
            case .r239x1: ratio = "2.39"
            case .r4x3: ratio = "4/3"
            case .r1x1: ratio = "1"
            case .none: ratio = ""
            }
            if !ratio.isEmpty {
                vfParts.append("lavfi=[crop=w='min(iw,ih*\(ratio))':h='min(ih,iw/\(ratio))']")
            }
        }
        setPropertyString("vf", vfParts.joined(separator: ","))
    }

    public func resetVideoFilters() {
        videoFilters = VideoFilterState()
        applyVideoFilters()
        showOSD("Video Filters Reset")
    }

    // MARK: - Audio 10-Band EQ & Effects

    public func applyAudioEQ() {
        var lavfiChain: [String] = []

        if audioEQ.enabled {
            if abs(audioEQ.preampDB) > 0.05 {
                lavfiChain.append(String(format: "volume=%.1fdB", audioEQ.preampDB))
            }
            for (idx, freq) in AudioEQState.frequencies.enumerated() where idx < audioEQ.bands.count {
                let gain = audioEQ.bands[idx]
                if abs(gain) > 0.05 {
                    lavfiChain.append(String(format: "equalizer=f=%d:t=o:w=1:g=%.1f", freq, gain))
                }
            }
        }

        if audioEQ.compressorEnabled {
            lavfiChain.append("dynaudnorm=f=150:g=15")
        }
        if audioEQ.stereoWidenerEnabled {
            lavfiChain.append("extrastereo=m=2.2")
        } else if audioEQ.livePresenceEnabled {
            // Subtle soundstage expansion so instruments and crowd wrap around you.
            lavfiChain.append("extrastereo=m=1.45")
        }
        if audioEQ.livePresenceEnabled {
            // Early room reflections (28ms / 52ms) create a realistic live-hall feel without muddy echo.
            lavfiChain.append("aecho=0.88:0.78:28|52:0.16|0.09")
        }

        switch audioEQ.stereoMode {
        case .stereo:
            setPropertyString("audio-channels", "auto-safe")
        case .mono:
            setPropertyString("audio-channels", "mono")
        case .left:
            setPropertyString("audio-channels", "auto-safe")
            lavfiChain.append("pan=stereo|c0=c0|c1=c0")
        case .right:
            setPropertyString("audio-channels", "auto-safe")
            lavfiChain.append("pan=stereo|c0=c1|c1=c1")
        }

        if lavfiChain.isEmpty {
            setPropertyString("af", "")
        } else {
            let filterStr = "lavfi=[\(lavfiChain.joined(separator: ","))]"
            setPropertyString("af", filterStr)
        }
    }

    // MARK: - Anime4K

    public func applyAnime4K(mode: Anime4KManager.Mode, quality: Anime4KManager.Quality) {
        anime4KMode = mode
        anime4KQuality = quality
        let chain = anime4KManager.shaderChain(mode: mode, quality: quality)
        if chain.isEmpty {
            setPropertyString("glsl-shaders", "")
            showOSD("Anime4K: Off")
        } else {
            setPropertyString("glsl-shaders", chain)
            showOSD("Anime4K: \(mode.rawValue) (\(quality.suffix))")
        }
    }

    // MARK: - Track & Chapter Reading

    public func refreshTracksAndChapters() {
        let count = Int(getPropertyInt("track-list/count") ?? 0)
        var audio: [TrackInfo] = []
        var subs: [TrackInfo] = []

        for i in 0..<count {
            guard let id = getPropertyInt("track-list/\(i)/id"),
                  let type = getPropertyString("track-list/\(i)/type") else { continue }
            let info = TrackInfo(
                id: Int(id),
                type: type,
                lang: getPropertyString("track-list/\(i)/lang") ?? "",
                title: getPropertyString("track-list/\(i)/title") ?? "",
                codec: getPropertyString("track-list/\(i)/codec") ?? "",
                isDefault: (getPropertyInt("track-list/\(i)/default") ?? 0) != 0,
                isForced: (getPropertyInt("track-list/\(i)/forced") ?? 0) != 0,
                isHearingImpaired: (getPropertyInt("track-list/\(i)/hearing-impaired") ?? 0) != 0,
                isExternal: (getPropertyInt("track-list/\(i)/external") ?? 0) != 0,
                isImage: (getPropertyInt("track-list/\(i)/image") ?? 0) != 0,
                isSelected: (getPropertyInt("track-list/\(i)/selected") ?? 0) != 0
            )
            if type == "audio" { audio.append(info) }
            if type == "sub" { subs.append(info) }
        }
        self.audioTracks = audio
        self.subtitleTracks = subs

        let chCount = Int(getPropertyInt("chapter-list/count") ?? 0)
        var chs: [ChapterInfo] = []
        for i in 0..<chCount {
            let t = getPropertyDouble("chapter-list/\(i)/time") ?? 0
            let title = getPropertyString("chapter-list/\(i)/title") ?? "Chapter \(i + 1)"
            chs.append(ChapterInfo(id: i, title: title, time: t))
        }
        self.chapters = chs
    }

    public func refreshAudioDevices() {
        guard let jsonString = getPropertyString("audio-device-list"),
              let data = jsonString.data(using: .utf8),
              let array = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
            return
        }
        audioDevices = array.compactMap { entry in
            guard let name = entry["name"] as? String else { return nil }
            let desc = (entry["description"] as? String) ?? name
            return AudioDeviceInfo(id: name, description: desc)
        }
    }

    public func showOSD(_ text: String) {
        osdHideWorkItem?.cancel()
        osdMessage = text
        let work = DispatchWorkItem { [weak self] in
            self?.osdMessage = nil
        }
        osdHideWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5, execute: work)
    }

    public static func formatTime(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "0:00" }
        let total = Int(seconds.rounded(.down))
        let h = total / 3600
        let m = (total % 3600) / 60
        let s = total % 60
        if h > 0 {
            return String(format: "%d:%02d:%02d", h, m, s)
        }
        return String(format: "%d:%02d", m, s)
    }
}
