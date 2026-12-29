import AppKit
import Combine
import SwiftUI
import VyroAmbientRenderer
import VyroDesignSystem
import VyroMediaLibrary
import VyroMPVCore
import VyroPersistence
import VyroPermissions
import Foundation
import IOKit.pwr_mgt
import MediaPlayer
import Security

public enum SidebarDestination: Hashable {
    case home
    case library(MediaCategory)
    case files
    case playlists
    case network
}

@MainActor
public final class AppState: ObservableObject {
    public let database: VyroDatabase?
    public let permissionManager: FolderPermissionManager
    public let libraryService: MediaLibraryService
    public let metadataService: MetadataService
    public let mpv: MPVEngine
    public let ambientRenderer: AmbientMetalRenderer
    public let glassSettings: GlassSettings
    public let ambientSettings: AmbientSettings

    public struct ResumePromptState: Identifiable, Equatable {
        public let id = UUID()
        public let mediaPath: String
        public let resumePosition: Double
        public let duration: Double
        public var secondsRemaining: Int
    }

    @Published public var selectedDestination: SidebarDestination = .home
    @Published public var selectedDetailEntry: LibraryEntry?
    @Published public var favouriteKeys: Set<String> = []
    @Published public var searchQuery: String = ""
    @Published public var sortOption: MediaSortOption = .titleAsc
    @Published public var isPlayerPresented: Bool = false
    @Published public var isPlayerFullscreen: Bool = false
    @Published public var isFloatingMiniPlayer: Bool = false
    @Published public var showOpenURLSheet: Bool = false
    @Published public var pendingResumePrompt: ResumePromptState?
    @Published public var recentStates: [PlaybackStateRecord] = []
    @Published public var playlists: [PlaylistRecord] = []
    @Published public var networkConnections: [NetworkConnectionRecord] = []
    @Published public var currentBookmarks: [BookmarkRecord] = []
    @Published public var activeMediaInfo: MediaInfoReport?
    @Published public var activeQueue: [MediaItem] = []
    @Published public var activeQueueIndex: Int = 0
    @Published public var isShuffleEnabled: Bool = false
    @Published public var defaultPlaybackSpeed: Double = 1.0
    @Published public var showRemainingTime: Bool = true
    @Published public var preferredAudioLanguages: String = ""
    @Published public var preferredSubtitleLanguages: String = "eng,en"

    private var sleepAssertionID: IOPMAssertionID = 0
    private var hasSleepAssertion = false
    private var resumeCountdownTask: Task<Void, Never>?
    private var cancellables = Set<AnyCancellable>()

    public init() {
        let db = try? VyroDatabase()
        self.database = db
        let perms = FolderPermissionManager(store: db)
        self.permissionManager = perms
        self.libraryService = MediaLibraryService(permissionManager: perms)
        self.metadataService = MetadataService(database: db)
        self.mpv = MPVEngine()
        self.ambientRenderer = AmbientMetalRenderer()
        self.glassSettings = GlassSettings()
        self.ambientSettings = AmbientSettings()

        perms.onPermissionsChanged = { [weak self] in
            Task { @MainActor in
                self?.libraryService.rescan()
                self?.reloadPersistenceLists()
            }
        }

        // Automatically queue offline-first background metadata fetches whenever library items update.
        libraryService.$items
            .receive(on: RunLoop.main)
            .sink { [weak self] scanned in
                self?.metadataService.enqueueSync(items: scanned)
            }
            .store(in: &cancellables)

        wireMPVCallbacks()
        wireMediaKeys()
        reloadPersistenceLists()
        libraryService.rescan()
    }

    private func wireMPVCallbacks() {
        mpv.onFileLoaded = { [weak self] path in
            guard let self else { return }
            self.handleFileLoaded(path: path)
        }
        mpv.onProgressCheckpoint = { [weak self] in
            self?.saveCurrentPlaybackState()
        }
        mpv.onEOF = { [weak self] in
            self?.handleEOF()
        }

        mpv.$isPaused
            .sink { [weak self] paused in
                guard let self else { return }
                if paused || self.mpv.isIdle {
                    self.releaseSleepAssertion()
                } else {
                    self.acquireSleepAssertion()
                }
                self.updateNowPlaying()
            }
            .store(in: &cancellables)

        mpv.$mediaTitle
            .sink { [weak self] _ in self?.updateNowPlaying() }
            .store(in: &cancellables)
    }

    private func handleFileLoaded(path: String) {
        let saved = database?.loadPlaybackState(for: path)
        let selection = mpv.trackSelector.selectTracks(
            tracks: mpv.audioTracks + mpv.subtitleTracks,
            path: path,
            title: mpv.mediaTitle,
            filename: URL(fileURLWithPath: path).lastPathComponent,
            preferredAudioLanguages: preferredAudioLanguages.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) },
            preferredSubtitleLanguages: preferredSubtitleLanguages.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) },
            hasSavedState: saved != nil,
            currentAudioID: saved?.aid,
            currentSubtitleID: saved?.sid
        )
        if let aid = selection.audioTrackID, aid > 0 {
            mpv.setAudioTrack(aid)
        }
        if let sid = selection.subtitleTrackID {
            mpv.setSubtitleTrack(sid)
        }
        if let saved {
            if saved.secondarySid > 0 { mpv.setSecondarySubtitleTrack(saved.secondarySid) }
            if abs(saved.audioDelay) > 0.001 { mpv.setPropertyDouble("audio-delay", saved.audioDelay) }
            if abs(saved.subDelay) > 0.001 { mpv.setPropertyDouble("sub-delay", saved.subDelay) }
            mpv.setSpeed(saved.playbackSpeed)
        } else {
            mpv.setSpeed(defaultPlaybackSpeed)
        }

        // Start the 5s Restart/Continue countdown once the video is playing from start in the background.
        startResumeCountdownIfNeeded(for: path)

        currentBookmarks = database?.loadBookmarks(for: path) ?? []
        updateNowPlaying()
    }

    private func handleEOF() {
        cancelResumePrompt()
        saveCurrentPlaybackState(markWatchedIfComplete: true)
        if mpv.repeatMode == .all, !activeQueue.isEmpty {
            playNext()
        }
    }

    private func prepareResumePrompt(for path: String, startFromBeginning: Bool) {
        cancelResumePrompt()
        guard !startFromBeginning,
              !path.contains("://"),
              let saved = database?.loadPlaybackState(for: path),
              !saved.hasBeenWatched,
              saved.lastPosition > 2.0,
              (saved.duration <= 0 || saved.lastPosition < saved.duration - 2.0) else {
            return
        }
        pendingResumePrompt = ResumePromptState(
            mediaPath: path,
            resumePosition: saved.lastPosition,
            duration: saved.duration,
            secondsRemaining: 5
        )
    }

    private func startResumeCountdownIfNeeded(for path: String) {
        guard let prompt = pendingResumePrompt,
              prompt.mediaPath == path,
              resumeCountdownTask == nil else { return }
        let promptID = prompt.id
        resumeCountdownTask = Task { @MainActor [weak self] in
            for remaining in stride(from: 4, through: 0, by: -1) {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                guard !Task.isCancelled,
                      let self,
                      self.pendingResumePrompt?.id == promptID else { return }
                if remaining > 0 {
                    self.pendingResumePrompt?.secondsRemaining = remaining
                } else {
                    // Timeout: dismiss the prompt and let the video keep playing from where it is in the background.
                    self.cancelResumePrompt()
                }
            }
        }
    }

    private func cancelResumePrompt() {
        resumeCountdownTask?.cancel()
        resumeCountdownTask = nil
        pendingResumePrompt = nil
    }

    public func resolveResumePrompt(continuePlayback: Bool) {
        guard let prompt = pendingResumePrompt else { return }
        cancelResumePrompt()
        guard prompt.mediaPath == mpv.currentPath else { return }
        if continuePlayback {
            mpv.seek(to: prompt.resumePosition, exact: true)
        } else {
            mpv.seek(to: 0, exact: true)
        }
        mpv.setPaused(false)
    }

    public func reloadPersistenceLists() {
        let allowedRoots = permissionManager.activeAllowedRoots
        let rawRecents = database?.loadRecentPlaybackStates(limit: 40) ?? []
        // Strictly hide any local recents outside currently allowed folders!
        recentStates = rawRecents.filter { record in
            if record.mediaPath.contains("://") { return true }
            return permissionManager.hasAccess(to: URL(fileURLWithPath: record.mediaPath))
                || PathAccessValidator.isPath(URL(fileURLWithPath: record.mediaPath), insideAllowedRoots: allowedRoots)
        }
        playlists = database?.loadPlaylists() ?? []
        networkConnections = database?.loadNetworkConnections() ?? []
        favouriteKeys = database?.loadFavouriteKeys() ?? []
    }

    public func toggleFavourite(key: String) {
        let nowFav = !favouriteKeys.contains(key)
        if nowFav {
            favouriteKeys.insert(key)
        } else {
            favouriteKeys.remove(key)
        }
        database?.setFavourite(itemKey: key, isFavourite: nowFav)
    }

    public func groupedEntries(category: MediaCategory = .all, sort: MediaSortOption? = nil, query: String? = nil) -> [LibraryEntry] {
        LibraryGrouper.group(
            items: libraryService.items,
            links: metadataService.links,
            metadataByID: metadataService.metadataByID,
            episodesByMetadataID: metadataService.episodesByMetadataID,
            sort: sort ?? sortOption,
            category: category,
            query: query ?? searchQuery
        )
    }

    public func openDetail(_ entry: LibraryEntry) {
        NSApp.keyWindow?.makeFirstResponder(nil)
        withAnimation(glassSettings.animation(.spring(response: 0.36, dampingFraction: 0.88))) {
            selectedDetailEntry = entry
        }
    }

    public func closeDetail() {
        withAnimation(glassSettings.animation(.spring(response: 0.34, dampingFraction: 0.90))) {
            selectedDetailEntry = nil
        }
    }

    public func openMediaItem(_ item: MediaItem, queue: [MediaItem]? = nil, startFromBeginning: Bool = false) {
        guard permissionManager.hasAccess(to: item.url) else {
            permissionManager.requestPermissionPrompt(for: item.url.deletingLastPathComponent())
            return
        }
        if let queue {
            activeQueue = queue
            activeQueueIndex = queue.firstIndex(of: item) ?? 0
        } else {
            activeQueue = [item]
            activeQueueIndex = 0
        }
        prepareResumePrompt(for: item.path, startFromBeginning: startFromBeginning)
        // Always start from 0:00 in the background while the Restart/Continue prompt is shown.
        mpv.load(path: item.path, title: item.title, resumeAt: 0)
        isPlayerPresented = true
        NSDocumentController.shared.noteNewRecentDocumentURL(item.url)
    }

    public func openExternalFile(url: URL, grantSingleFile: Bool = true) {
        if grantSingleFile && !permissionManager.hasAccess(to: url) {
            permissionManager.grantTemporaryFileAccess(to: url)
        }
        let ext = url.pathExtension.lowercased()
        if MediaItem.subtitleExtensions.contains(ext) {
            mpv.loadExternalSubtitle(url: url)
            return
        }
        let title = url.deletingPathExtension().lastPathComponent
        prepareResumePrompt(for: url.path, startFromBeginning: false)
        mpv.load(path: url.path, title: title, resumeAt: 0)
        isPlayerPresented = true
    }

    public func openStreamURL(_ urlString: String) {
        let trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        cancelResumePrompt()
        mpv.load(path: trimmed, title: URL(string: trimmed)?.lastPathComponent ?? trimmed)
        isPlayerPresented = true
    }

    public func toggleShuffle() {
        isShuffleEnabled.toggle()
        mpv.showOSD(isShuffleEnabled ? "Shuffle: On" : "Shuffle: Off")
    }

    public func playNext() {
        guard !activeQueue.isEmpty else {
            mpv.showOSD("No next track")
            return
        }
        if activeQueue.count == 1 {
            mpv.showOSD("No next track")
            return
        }
        if isShuffleEnabled {
            var nextIdx = Int.random(in: 0..<activeQueue.count)
            if nextIdx == activeQueueIndex {
                nextIdx = (nextIdx + 1) % activeQueue.count
            }
            activeQueueIndex = nextIdx
        } else {
            activeQueueIndex = (activeQueueIndex + 1) % activeQueue.count
        }
        let next = activeQueue[activeQueueIndex]
        prepareResumePrompt(for: next.path, startFromBeginning: false)
        mpv.load(path: next.path, title: next.title, resumeAt: 0)
        mpv.showOSD("Next: \(next.title)")
    }

    public func playPrevious() {
        guard !activeQueue.isEmpty else {
            mpv.showOSD("No previous track")
            return
        }
        if activeQueue.count == 1 {
            mpv.showOSD("No previous track")
            return
        }
        if isShuffleEnabled {
            var prevIdx = Int.random(in: 0..<activeQueue.count)
            if prevIdx == activeQueueIndex {
                prevIdx = (prevIdx + activeQueue.count - 1) % activeQueue.count
            }
            activeQueueIndex = prevIdx
        } else {
            activeQueueIndex = (activeQueueIndex - 1 + activeQueue.count) % activeQueue.count
        }
        let prev = activeQueue[activeQueueIndex]
        prepareResumePrompt(for: prev.path, startFromBeginning: false)
        mpv.load(path: prev.path, title: prev.title, resumeAt: 0)
        mpv.showOSD("Previous: \(prev.title)")
    }

    /// Returns the grouped TV series queue for the currently playing file, or `nil` for movies/streams.
    public var activeSeriesQueue: (entry: LibraryEntry, seriesTitle: String, episodes: [GroupedEpisode])? {
        guard !mpv.currentPath.isEmpty, !mpv.currentPath.contains("://") else { return nil }
        let entries = groupedEntries(category: .all, sort: .titleAsc, query: "")
        for entry in entries {
            if case .series(_, _, _, let episodes) = entry,
               episodes.contains(where: { $0.item.path == mpv.currentPath }) {
                return (entry: entry, seriesTitle: entry.displayTitle, episodes: episodes)
            }
        }
        return nil
    }

    public func playSeriesEpisode(_ episode: GroupedEpisode, from episodes: [GroupedEpisode]) {
        saveCurrentPlaybackState()
        activeQueue = episodes.map(\.item)
        activeQueueIndex = episodes.firstIndex(where: { $0.item.path == episode.item.path }) ?? 0
        prepareResumePrompt(for: episode.item.path, startFromBeginning: false)
        mpv.load(path: episode.item.path, title: episode.item.title, resumeAt: 0)
    }

    public func closePlayer() {
        let preserveSavedPosition = pendingResumePrompt?.mediaPath == mpv.currentPath
        cancelResumePrompt()
        if !preserveSavedPosition {
            saveCurrentPlaybackState()
        }
        mpv.stop()
        ambientRenderer.clear()
        releaseSleepAssertion()
        isPlayerPresented = false
        isFloatingMiniPlayer = false
        reloadPersistenceLists()
    }

    public func saveCurrentPlaybackState(markWatchedIfComplete: Bool = false) {
        guard !mpv.currentPath.isEmpty else { return }
        if !markWatchedIfComplete && pendingResumePrompt?.mediaPath == mpv.currentPath {
            return
        }
        let dur = max(0, mpv.duration)
        let pos = max(0, mpv.position)
        let watched = markWatchedIfComplete || (dur > 30 && pos / dur >= 0.92)
        let record = PlaybackStateRecord(
            mediaPath: mpv.currentPath,
            mediaTitle: mpv.mediaTitle.isEmpty ? URL(fileURLWithPath: mpv.currentPath).lastPathComponent : mpv.mediaTitle,
            lastPosition: watched ? 0 : pos,
            duration: dur,
            playbackSpeed: mpv.speed,
            videoZoom: mpv.videoFilters.zoom,
            sid: mpv.selectedSubtitleID,
            secondarySid: mpv.selectedSecondarySubtitleID,
            subDelay: mpv.subtitleDelay,
            subSpeed: 1.0,
            aid: mpv.selectedAudioID,
            audioDelay: mpv.audioDelay,
            externalSubtitles: "",
            hasBeenWatched: watched,
            updatedAt: Date()
        )
        // Perform SQLite write off main thread, and update @Published UI state on main thread only when needed.
        let db = self.database
        let isPlaying = !self.isPlayerPresented
        DispatchQueue.global(qos: .utility).async { [weak self] in
            db?.savePlaybackState(record)
            if isPlaying {
                DispatchQueue.main.async { [weak self] in
                    self?.reloadPersistenceLists()
                }
            }
        }
    }

    public func addBookmark(label: String = "") {
        guard !mpv.currentPath.isEmpty else { return }
        let text = label.isEmpty ? "Bookmark @ \(MPVEngine.formatTime(mpv.position))" : label
        let record = BookmarkRecord(
            mediaPath: mpv.currentPath,
            timestamp: mpv.position,
            label: text
        )
        database?.saveBookmark(record)
        currentBookmarks = database?.loadBookmarks(for: mpv.currentPath) ?? []
        mpv.showOSD("Saved \(text)")
    }

    public func deleteBookmark(id: String) {
        database?.deleteBookmark(id: id)
        currentBookmarks = database?.loadBookmarks(for: mpv.currentPath) ?? []
    }

    public func toggleWatched(path: String, title: String, watched: Bool) {
        var record = database?.loadPlaybackState(for: path) ?? PlaybackStateRecord(mediaPath: path, mediaTitle: title)
        record.hasBeenWatched = watched
        if watched { record.lastPosition = 0 }
        record.updatedAt = Date()
        database?.savePlaybackState(record)
        reloadPersistenceLists()
    }

    public func removeFromRecents(path: String) {
        database?.deletePlaybackState(for: path)
        reloadPersistenceLists()
    }

    public func inspectCurrentMedia() {
        guard !mpv.currentPath.isEmpty else { return }
        let url = URL(fileURLWithPath: mpv.currentPath)
        Task {
            activeMediaInfo = await MediaInfoService.inspect(url: url)
        }
    }

    public func createPlaylist(name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        database?.savePlaylist(PlaylistRecord(name: trimmed))
        reloadPersistenceLists()
    }

    public func deletePlaylist(id: String) {
        database?.deletePlaylist(id: id)
        reloadPersistenceLists()
    }

    public func importM3UPlaylist() {
        let panel = NSOpenPanel()
        panel.title = "Import M3U / M3U8 Playlist"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowedContentTypes = []
        guard panel.runModal() == .OK, let url = panel.url,
              let content = try? String(contentsOf: url, encoding: .utf8) else { return }
        let entries = M3UParser.parse(content)
        let playlist = PlaylistRecord(
            name: url.deletingPathExtension().lastPathComponent,
            m3uSourceURL: url.path,
            isM3U: true
        )
        database?.savePlaylist(playlist)
        for (idx, entry) in entries.enumerated() {
            database?.addPlaylistItem(
                PlaylistItemRecord(
                    playlistId: playlist.id,
                    filePath: entry.location,
                    fileName: entry.title,
                    position: idx
                )
            )
        }
        reloadPersistenceLists()
    }

    // MARK: - Keychain helper for Network Passwords

    public func saveNetworkConnection(_ conn: NetworkConnectionRecord, password: String) {
        database?.saveNetworkConnection(conn)
        if !password.isEmpty {
            KeychainHelper.save(password: password, account: conn.id)
        }
        reloadPersistenceLists()
    }

    public func deleteNetworkConnection(id: String) {
        database?.deleteNetworkConnection(id: id)
        KeychainHelper.delete(account: id)
        reloadPersistenceLists()
    }

    public func openNetworkConnection(_ conn: NetworkConnectionRecord) {
        let password = KeychainHelper.read(account: conn.id) ?? ""
        let creds: String
        if conn.isAnonymous || conn.username.isEmpty {
            creds = ""
        } else {
            let u = conn.username.addingPercentEncoding(withAllowedCharacters: .urlUserAllowed) ?? conn.username
            let p = password.addingPercentEncoding(withAllowedCharacters: .urlPasswordAllowed) ?? password
            creds = password.isEmpty ? "\(u)@" : "\(u):\(p)@"
        }
        let scheme: String
        switch conn.protocolType {
        case .smb: scheme = "smb"
        case .ftp: scheme = "ftp"
        case .sftp: scheme = "sftp"
        case .webdav: scheme = conn.useHTTPS ? "https" : "http"
        }
        let cleanPath = conn.path.hasPrefix("/") ? conn.path : "/\(conn.path)"
        openStreamURL("\(scheme)://\(creds)\(conn.host):\(conn.port)\(cleanPath)")
    }

    // MARK: - Sleep Guard & Now Playing

    private func acquireSleepAssertion() {
        guard !hasSleepAssertion else { return }
        let reason = "Vyro video playback" as CFString
        if IOPMAssertionCreateWithName(
            kIOPMAssertionTypePreventUserIdleDisplaySleep as CFString,
            IOPMAssertionLevel(kIOPMAssertionLevelOn),
            reason,
            &sleepAssertionID
        ) == kIOReturnSuccess {
            hasSleepAssertion = true
        }
    }

    private func releaseSleepAssertion() {
        guard hasSleepAssertion else { return }
        IOPMAssertionRelease(sleepAssertionID)
        hasSleepAssertion = false
    }

    private func wireMediaKeys() {
        let center = MPRemoteCommandCenter.shared()
        center.playCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.mpv.setPaused(false) }
            return .success
        }
        center.pauseCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.mpv.setPaused(true) }
            return .success
        }
        center.togglePlayPauseCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.mpv.togglePlayPause() }
            return .success
        }
        center.nextTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.playNext() }
            return .success
        }
        center.previousTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.playPrevious() }
            return .success
        }
        center.changePlaybackPositionCommand.addTarget { [weak self] event in
            guard let posEvent = event as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
            Task { @MainActor in self?.mpv.seek(to: posEvent.positionTime) }
            return .success
        }
    }

    private func updateNowPlaying() {
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: mpv.mediaTitle.isEmpty ? "Vyro" : mpv.mediaTitle,
            MPMediaItemPropertyPlaybackDuration: mpv.duration,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: mpv.position,
            MPNowPlayingInfoPropertyPlaybackRate: mpv.isPaused ? 0.0 : mpv.speed
        ]
        if mpv.isIdle { info = [:] }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }
}

private enum KeychainHelper {
    private static let service = "com.vyro.player.network"

    static func save(password: String, account: String) {
        let data = Data(password.utf8)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        SecItemDelete(query as CFDictionary)
        var add = query
        add[kSecValueData as String] = data
        SecItemAdd(add as CFDictionary, nil)
    }

    static func read(account: String) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func delete(account: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        SecItemDelete(query as CFDictionary)
    }
}
