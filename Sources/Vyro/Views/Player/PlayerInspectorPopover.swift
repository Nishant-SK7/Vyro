import AppKit
import VyroDesignSystem
import VyroMPVCore
import SwiftUI

enum InspectorTab: String, CaseIterable, Identifiable {
    case ambient = "Ambient"
    case speed = "Speed"
    case audio = "Audio"
    case subs = "Subs"
    case video = "Video"
    case glass = "Glass"
    case more = "More"

    var id: String { rawValue }
    var icon: String {
        switch self {
        case .ambient: return "sparkles"
        case .speed: return "speedometer"
        case .audio: return "speaker.wave.2.fill"
        case .subs: return "captions.bubble.fill"
        case .video: return "slider.horizontal.3"
        case .glass: return "square.on.square.dashed"
        case .more: return "ellipsis.circle.fill"
        }
    }
}

struct PlayerInspectorPopover: View {
    @EnvironmentObject private var appState: AppState
    @EnvironmentObject private var mpv: MPVEngine
    @EnvironmentObject private var glassSettings: GlassSettings
    @EnvironmentObject private var ambientSettings: AmbientSettings

    @State private var selectedTab: InspectorTab = .ambient

    var maxScrollHeight: CGFloat = 330
    var onResetPosition: (() -> Void)? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            // Subtle top drag handle (double-click resets position)
            HStack {
                Spacer()
                Capsule()
                    .fill(Color.white.opacity(0.28))
                    .frame(width: 44, height: 4.5)
                Spacer()
            }
            .padding(.top, 2)
            .padding(.bottom, 2)
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
            .onTapGesture(count: 2) {
                onResetPosition?()
            }
            .help("Drag to move settings anywhere (double-click to reset)")

            // Compact icon tab switcher
            HStack(spacing: 4) {
                ForEach(InspectorTab.allCases) { tab in
                    let active = selectedTab == tab
                    Button {
                        withAnimation(glassSettings.animation(VyroTheme.snappySpring)) {
                            selectedTab = tab
                        }
                    } label: {
                        VStack(spacing: 3) {
                            Image(systemName: tab.icon)
                                .font(.system(size: 13, weight: .semibold))
                            Text(tab.rawValue)
                                .font(.system(size: 9.5, weight: .medium))
                                .lineLimit(1)
                                .minimumScaleFactor(0.8)
                        }
                        .foregroundStyle(active ? VyroTheme.accent : .white.opacity(0.75))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(active ? Color.white.opacity(0.14) : Color.clear)
                        )
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }

            Divider().overlay(Color.white.opacity(0.12))

            ScrollView {
                Group {
                    switch selectedTab {
                    case .ambient: ambientPanel
                    case .speed: speedPanel
                    case .audio: audioPanel
                    case .subs: subsPanel
                    case .video: videoPanel
                    case .glass: glassPanel
                    case .more: morePanel
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(PillScrollerAttachment(insets: NSEdgeInsets(top: 4, left: 0, bottom: 4, right: 0)))
            }
            .frame(maxHeight: maxScrollHeight)
        }
        .padding(.horizontal, 16)
        .padding(.top, 8)
        .padding(.bottom, 16)
        .frame(width: 400)
        .vyroGlass(glassSettings, cornerRadius: 20, tintOpacity: 0.55)
    }

    // MARK: - Ambient Mode (matches reference screenshot menu!)

    private var ambientPanel: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Ambient Mode")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(.white)

            ForEach(AmbientMode.allCases) { mode in
                Button {
                    withAnimation(glassSettings.animation(VyroTheme.snappySpring)) {
                        ambientSettings.useCustom = false
                        ambientSettings.mode = mode
                    }
                } label: {
                    HStack {
                        Text(mode.rawValue)
                            .font(.system(size: 13, weight: ambientSettings.mode == mode ? .semibold : .regular))
                            .foregroundStyle(.white)
                        Spacer()
                        if ambientSettings.mode == mode {
                            Image(systemName: "checkmark")
                                .font(.system(size: 13, weight: .bold))
                                .foregroundStyle(VyroTheme.accent)
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .fill(Color.white.opacity(ambientSettings.mode == mode ? 0.14 : 0.06))
                    )
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }

            Divider().overlay(Color.white.opacity(0.10))

            Picker("Scope", selection: $ambientSettings.scope) {
                ForEach(AmbientScope.allCases) { scope in
                    Text(scope.rawValue).tag(scope)
                }
            }
            .pickerStyle(.segmented)

            Toggle("Fine-tune manually", isOn: $ambientSettings.useCustom)
                .font(.system(size: 12))
            if ambientSettings.useCustom {
                labeledSlider("Blur", value: $ambientSettings.blurSigma, range: 4...40)
                labeledSlider("Saturation", value: $ambientSettings.saturation, range: 0.5...2.2)
                labeledSlider("Opacity", value: $ambientSettings.opacity, range: 0.05...1.0)
                labeledSlider("Smoothing", value: $ambientSettings.smoothing, range: 0.03...0.45)
            }
            Toggle("Auto-detect baked-in black bars", isOn: $ambientSettings.cropDetectEnabled)
                .font(.system(size: 12))
        }
    }

    // MARK: - Playback Speed

    private var speedPanel: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Playback Speed")
                    .font(.system(size: 14, weight: .semibold))
                Spacer()
                Text(PlaybackSpeedPresets.label(for: mpv.speed))
                    .font(.system(size: 13, weight: .bold, design: .monospaced))
                    .foregroundStyle(VyroTheme.accent)
                Button("Reset") { mpv.setSpeed(1.0) }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
            }

            Slider(
                value: Binding(get: { mpv.speed }, set: { mpv.setSpeed($0) }),
                in: PlaybackSpeedPresets.minSpeed...PlaybackSpeedPresets.maxSpeed
            )
            .tint(VyroTheme.accent)

            LazyVGrid(columns: [GridItem(.adaptive(minimum: 56), spacing: 6)], spacing: 6) {
                ForEach(PlaybackSpeedPresets.values, id: \.self) { val in
                    let active = abs(mpv.speed - val) < 0.02
                    Button {
                        mpv.setSpeed(val)
                    } label: {
                        Text(PlaybackSpeedPresets.label(for: val))
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(active ? .black : .white)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 5)
                            .background(Capsule().fill(active ? VyroTheme.accent : Color.white.opacity(0.08)))
                    }
                    .buttonStyle(.plain)
                }
            }

            Toggle("Pitch correction (natural voices)", isOn: Binding(
                get: { mpv.pitchCorrection },
                set: { mpv.setPitchCorrection($0) }
            ))
            .font(.system(size: 12))
        }
    }

    // MARK: - Audio & 10-Band EQ (VLC parity)

    private var audioPanel: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Audio Track & Output").font(.system(size: 14, weight: .semibold))

            if !mpv.audioTracks.isEmpty {
                Picker("Track", selection: Binding(
                    get: { mpv.selectedAudioID > 0 ? mpv.selectedAudioID : 0 },
                    set: { mpv.setAudioTrack($0) }
                )) {
                    Text("Off").tag(0)
                    ForEach(mpv.audioTracks) { track in
                        Text(track.displayName).tag(track.id)
                    }
                }
            }

            if !mpv.audioDevices.isEmpty {
                Picker("Output", selection: Binding(
                    get: { mpv.currentAudioDevice },
                    set: { mpv.setAudioDevice($0) }
                )) {
                    ForEach(mpv.audioDevices) { dev in
                        Text(dev.description).tag(dev.id)
                    }
                }
            }

            HStack {
                Text(String(format: "Audio Delay: %+.0f ms", mpv.audioDelay * 1000))
                    .font(.system(size: 12, design: .monospaced))
                Spacer()
                Button("-50ms") { mpv.adjustAudioDelay(by: -0.05) }.controlSize(.small)
                Button("+50ms") { mpv.adjustAudioDelay(by: 0.05) }.controlSize(.small)
            }

            Divider().overlay(Color.white.opacity(0.10))

            HStack {
                Toggle("10-Band Equalizer", isOn: Binding(
                    get: { mpv.audioEQ.enabled },
                    set: { mpv.audioEQ.enabled = $0; mpv.applyAudioEQ() }
                ))
                .font(.system(size: 13, weight: .semibold))
                Spacer()
                Picker("", selection: Binding(
                    get: { mpv.audioEQ.activePreset },
                    set: { newValue in
                        mpv.audioEQ.applyPreset(newValue)
                        mpv.applyAudioEQ()
                        mpv.showOSD("EQ: \(newValue.rawValue)")
                    }
                )) {
                    ForEach(AudioEQPreset.allCases) { p in
                        Text(p.rawValue).tag(p)
                    }
                }
                .labelsHidden()
                .frame(width: 130)
            }

            if mpv.audioEQ.enabled {
                VStack(spacing: 8) {
                    labeledSlider("Preamp (dB)", value: Binding(
                        get: { mpv.audioEQ.preampDB },
                        set: { mpv.audioEQ.preampDB = $0; mpv.applyAudioEQ() }
                    ), range: -12...12)

                    HStack(alignment: .bottom, spacing: 6) {
                        ForEach(Array(AudioEQState.frequencies.enumerated()), id: \.offset) { idx, freq in
                            VStack(spacing: 4) {
                                Text(String(format: "%+.0f", mpv.audioEQ.bands[idx]))
                                    .font(.system(size: 8.5, design: .monospaced))
                                    .foregroundStyle(.white.opacity(0.7))
                                VerticalEQSlider(
                                    value: Binding(
                                        get: { mpv.audioEQ.bands[idx] },
                                        set: {
                                            mpv.audioEQ.bands[idx] = $0
                                            mpv.applyAudioEQ()
                                        }
                                    ),
                                    range: -12...12
                                )
                                .frame(height: 86)
                                Text(freq >= 1000 ? "\(freq / 1000)k" : "\(freq)")
                                    .font(.system(size: 8.5, design: .monospaced))
                                    .foregroundStyle(.secondary)
                            }
                            .frame(maxWidth: .infinity)
                        }
                    }
                }
            }

            Toggle("Dynamic Range Compressor (Night Mode)", isOn: Binding(
                get: { mpv.audioEQ.compressorEnabled },
                set: { mpv.audioEQ.compressorEnabled = $0; mpv.applyAudioEQ() }
            ))
            .font(.system(size: 12))

            Toggle("Stereo Widener / Spatializer", isOn: Binding(
                get: { mpv.audioEQ.stereoWidenerEnabled },
                set: { mpv.audioEQ.stereoWidenerEnabled = $0; mpv.applyAudioEQ() }
            ))
            .font(.system(size: 12))

            Toggle("Live Room Presence (Hall Ambience)", isOn: Binding(
                get: { mpv.audioEQ.livePresenceEnabled },
                set: { mpv.audioEQ.livePresenceEnabled = $0; mpv.applyAudioEQ() }
            ))
            .font(.system(size: 12))

            Picker("Stereo Mode", selection: Binding(
                get: { mpv.audioEQ.stereoMode },
                set: { mpv.audioEQ.stereoMode = $0; mpv.applyAudioEQ() }
            )) {
                ForEach(StereoMode.allCases) { m in Text(m.rawValue).tag(m) }
            }
            .pickerStyle(.segmented)
        }
    }

    // MARK: - Subtitles (Dual + Sync)

    private var subsPanel: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Subtitles").font(.system(size: 14, weight: .semibold))
                Spacer()
                Button("Load File…") {
                    let panel = NSOpenPanel()
                    panel.canChooseFiles = true
                    panel.canChooseDirectories = false
                    if panel.runModal() == .OK, let url = panel.url {
                        appState.openExternalFile(url: url, grantSingleFile: true)
                    }
                }
                .controlSize(.small)
            }

            Picker("Primary", selection: Binding(
                get: { mpv.selectedSubtitleID > 0 ? mpv.selectedSubtitleID : 0 },
                set: { mpv.setSubtitleTrack($0) }
            )) {
                Text("Off").tag(0)
                ForEach(mpv.subtitleTracks) { track in
                    Text(track.displayName).tag(track.id)
                }
            }

            Picker("Secondary", selection: Binding(
                get: { mpv.selectedSecondarySubtitleID > 0 ? mpv.selectedSecondarySubtitleID : 0 },
                set: { mpv.setSecondarySubtitleTrack($0) }
            )) {
                Text("Off").tag(0)
                ForEach(mpv.subtitleTracks) { track in
                    Text(track.displayName).tag(track.id)
                }
            }

            HStack {
                Text(String(format: "Delay: %+.0f ms", mpv.subtitleDelay * 1000))
                    .font(.system(size: 12, design: .monospaced))
                Spacer()
                Button("-50ms (G)") { mpv.adjustSubtitleDelay(by: -0.05) }.controlSize(.small)
                Button("+50ms (H)") { mpv.adjustSubtitleDelay(by: 0.05) }.controlSize(.small)
            }

            labeledSlider("Scale", value: Binding(get: { mpv.subtitleScale }, set: { mpv.setSubtitleScale($0) }), range: 0.5...2.2)
            labeledSlider("Vertical Position", value: Binding(get: { mpv.subtitlePosition }, set: { mpv.setSubtitlePosition($0) }), range: 10...120)
        }
    }

    // MARK: - Video Filters, Geometry & Anime4K

    private var videoPanel: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Video & Anime4K").font(.system(size: 14, weight: .semibold))
                Spacer()
                Button("Reset") { mpv.resetVideoFilters() }.controlSize(.small)
            }

            Picker("Anime4K", selection: Binding(
                get: { mpv.anime4KMode },
                set: { mpv.applyAnime4K(mode: $0, quality: mpv.anime4KQuality) }
            )) {
                ForEach(Anime4KManager.Mode.allCases) { m in Text(m.title).tag(m) }
            }

            Picker("Shader Quality", selection: Binding(
                get: { mpv.anime4KQuality },
                set: { mpv.applyAnime4K(mode: mpv.anime4KMode, quality: $0) }
            )) {
                ForEach(Anime4KManager.Quality.allCases) { q in Text(q.title).tag(q) }
            }
            .pickerStyle(.segmented)

            Divider().overlay(Color.white.opacity(0.10))

            Picker("Aspect", selection: Binding(
                get: { mpv.videoFilters.aspect },
                set: { mpv.videoFilters.aspect = $0; mpv.applyVideoFilters() }
            )) {
                ForEach(AspectRatioPreset.allCases) { a in Text(a.rawValue).tag(a) }
            }

            Picker("Crop", selection: Binding(
                get: { mpv.videoFilters.crop },
                set: { mpv.videoFilters.crop = $0; mpv.applyVideoFilters() }
            )) {
                ForEach(CropPreset.allCases) { c in Text(c.rawValue).tag(c) }
            }

            HStack {
                Button("Rotate 90°") {
                    mpv.videoFilters.rotate = (mpv.videoFilters.rotate + 90) % 360
                    mpv.applyVideoFilters()
                }
                Toggle("Flip H", isOn: Binding(
                    get: { mpv.videoFilters.flipHorizontal },
                    set: { mpv.videoFilters.flipHorizontal = $0; mpv.applyVideoFilters() }
                ))
                Toggle("Flip V", isOn: Binding(
                    get: { mpv.videoFilters.flipVertical },
                    set: { mpv.videoFilters.flipVertical = $0; mpv.applyVideoFilters() }
                ))
            }
            .font(.system(size: 12))

            Picker("Deinterlace", selection: Binding(
                get: { mpv.videoFilters.deinterlace },
                set: { mpv.videoFilters.deinterlace = $0; mpv.applyVideoFilters() }
            )) {
                ForEach(DeinterlaceMode.allCases) { d in Text(d.rawValue).tag(d) }
            }
            .pickerStyle(.segmented)

            Picker("Deband", selection: Binding(
                get: { mpv.videoFilters.deband },
                set: { mpv.videoFilters.deband = $0; mpv.applyVideoFilters() }
            )) {
                ForEach(DebandMode.allCases) { d in Text(d.rawValue).tag(d) }
            }
            .pickerStyle(.segmented)

            labeledSlider("Brightness", value: Binding(get: { mpv.videoFilters.brightness }, set: { mpv.videoFilters.brightness = $0; mpv.applyVideoFilters() }), range: -50...50)
            labeledSlider("Contrast", value: Binding(get: { mpv.videoFilters.contrast }, set: { mpv.videoFilters.contrast = $0; mpv.applyVideoFilters() }), range: -50...50)
            labeledSlider("Saturation", value: Binding(get: { mpv.videoFilters.saturation }, set: { mpv.videoFilters.saturation = $0; mpv.applyVideoFilters() }), range: -50...50)
            labeledSlider("Gamma", value: Binding(get: { mpv.videoFilters.gamma }, set: { mpv.videoFilters.gamma = $0; mpv.applyVideoFilters() }), range: -50...50)
            labeledSlider("Hue", value: Binding(get: { mpv.videoFilters.hue }, set: { mpv.videoFilters.hue = $0; mpv.applyVideoFilters() }), range: -50...50)
            labeledSlider("Sharpen", value: Binding(get: { mpv.videoFilters.sharpness }, set: { mpv.videoFilters.sharpness = $0; mpv.applyVideoFilters() }), range: -5...5)
        }
    }

    // MARK: - Liquid Glass Controls

    private var glassPanel: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Liquid Glass UI").font(.system(size: 14, weight: .semibold))
                Spacer()
                Button("Reset") { glassSettings.resetDefaults() }.controlSize(.small)
            }
            Toggle("Enable Liquid Glass", isOn: $glassSettings.isEnabled)
            Toggle("Smooth Animations (120Hz)", isOn: $glassSettings.smoothAnimations)

            Picker("Glass Style", selection: $glassSettings.style) {
                ForEach(GlassStyle.allCases) { s in Text(s.rawValue).tag(s) }
            }
            .pickerStyle(.segmented)
            .disabled(!glassSettings.isEnabled)

            labeledSlider("Tint Opacity", value: $glassSettings.tintOpacity, range: 0.05...0.9)
                .disabled(!glassSettings.isEnabled)
            labeledSlider("Specular Border", value: $glassSettings.borderOpacity, range: 0.0...0.6)
                .disabled(!glassSettings.isEnabled)
            labeledSlider("Corner Radius", value: $glassSettings.cornerRadius, range: 8...32)
            labeledSlider("Auto-Hide Controls (s)", value: $glassSettings.autoHideDelay, range: 1...10)
        }
    }

    // MARK: - More (Chapters, Bookmarks, Tools, MediaInfo)

    private var morePanel: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Tools & Navigation").font(.system(size: 14, weight: .semibold))

            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
                Button("Frame -1") { mpv.frameStepBackward() }
                Button("Frame +1") { mpv.frameStepForward() }
                Button(mpv.abLoopA == nil ? "Set A-B Loop" : (mpv.abLoopB == nil ? "Set B Point" : "Clear A-B")) {
                    mpv.toggleABLoop()
                }
                Button("Snapshot (⌘⌥S)") { mpv.takeSnapshot() }
                Button(mpv.isRecording ? "Stop Recording" : "Record Stream") { mpv.toggleRecording() }
                Button("Stats Overlay") { mpv.toggleStatsOverlay() }
                Button("Add Bookmark (⌘B)") { appState.addBookmark() }
                Button("Inspect Info") { appState.inspectCurrentMedia() }
            }
            .buttonStyle(.bordered)
            .controlSize(.small)

            if let info = appState.activeMediaInfo {
                Text(info.summary)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(VyroTheme.accent)
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 8).fill(Color.white.opacity(0.06)))
            }

            if !mpv.chapters.isEmpty {
                Divider().overlay(Color.white.opacity(0.10))
                Text("Chapters").font(.system(size: 12.5, weight: .semibold))
                ForEach(mpv.chapters) { ch in
                    Button {
                        mpv.seek(to: ch.time, exact: true)
                    } label: {
                        HStack {
                            Text(ch.title).lineLimit(1)
                            Spacer()
                            Text(MPVEngine.formatTime(ch.time))
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(.secondary)
                        }
                    }
                    .buttonStyle(.plain)
                }
            }

            if !appState.currentBookmarks.isEmpty {
                Divider().overlay(Color.white.opacity(0.10))
                Text("Bookmarks").font(.system(size: 12.5, weight: .semibold))
                ForEach(appState.currentBookmarks) { bm in
                    HStack {
                        Button {
                            mpv.seek(to: bm.timestamp, exact: true)
                        } label: {
                            HStack {
                                Image(systemName: "bookmark.fill").foregroundStyle(VyroTheme.accent)
                                Text(bm.label).lineLimit(1)
                                Spacer()
                                Text(MPVEngine.formatTime(bm.timestamp))
                                    .font(.system(size: 11, design: .monospaced))
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .buttonStyle(.plain)
                        Button {
                            appState.deleteBookmark(id: bm.id)
                        } label: {
                            Image(systemName: "trash").font(.caption)
                        }
                        .buttonStyle(.borderless)
                    }
                }
            }
        }
    }

    private func labeledSlider(_ title: String, value: Binding<Double>, range: ClosedRange<Double>) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(title).font(.system(size: 11.5)).foregroundStyle(.secondary)
                Spacer()
                Text(String(format: "%.2f", value.wrappedValue))
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.85))
            }
            Slider(value: value, in: range).tint(VyroTheme.accent)
        }
    }
}

/// Crisp, non-overlapping vertical capsule slider for the 10-band Audio Equalizer.
private struct VerticalEQSlider: View {
    @Binding var value: Double
    let range: ClosedRange<Double>

    var body: some View {
        GeometryReader { geo in
            let height = max(geo.size.height, 1)
            let span = max(range.upperBound - range.lowerBound, 0.0001)
            let norm = min(max((value - range.lowerBound) / span, 0), 1)
            let thumbY = (1.0 - norm) * height

            ZStack {
                Capsule()
                    .fill(Color.white.opacity(0.18))
                    .frame(width: 5)
                // Active bar from center (0 dB) to current thumb
                let midY = height * 0.5
                let topY = min(midY, thumbY)
                let barH = max(abs(thumbY - midY), 2)
                Capsule()
                    .fill(VyroTheme.accent)
                    .frame(width: 5, height: barH)
                    .position(x: geo.size.width / 2, y: topY + barH / 2)
                Circle()
                    .fill(Color.white)
                    .frame(width: 12, height: 12)
                    .shadow(color: .black.opacity(0.35), radius: 2)
                    .position(x: geo.size.width / 2, y: thumbY)
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { drag in
                        let pct = 1.0 - min(max(drag.location.y / height, 0), 1)
                        value = range.lowerBound + pct * span
                    }
            )
        }
    }
}
