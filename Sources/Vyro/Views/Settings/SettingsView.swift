import VyroDesignSystem
import VyroMediaLibrary
import VyroMPVCore
import VyroPermissions
import SwiftUI

struct SettingsView: View {
    @EnvironmentObject private var appState: AppState
    @EnvironmentObject private var glassSettings: GlassSettings
    @EnvironmentObject private var ambientSettings: AmbientSettings
    @EnvironmentObject private var permissionManager: FolderPermissionManager
    @EnvironmentObject private var metadataService: MetadataService

    @State private var selectedSection: SettingsSection = .folders
    @State private var isSidebarCollapsed = false
    @State private var searchText = ""
    @State private var mpvConfText = ""
    @State private var tmdbKeyInput = ""
    @State private var omdbKeyInput = ""
    @State private var savedKeysNotice = false

    enum SettingsSection: String, CaseIterable, Identifiable {
        case folders = "Folders & Permissions"
        case metadata = "Metadata & Artwork"
        case glass = "Liquid Glass UI"
        case ambient = "Ambient Mode"
        case playback = "Playback & Speed"
        case tracks = "Tracks & Subtitles"
        case shortcuts = "Shortcuts"
        case advanced = "Advanced (mpv.conf)"

        var id: String { rawValue }
        var icon: String {
            switch self {
            case .folders: return "lock.shield.fill"
            case .metadata: return "sparkles.rectangle.stack.fill"
            case .glass: return "square.on.square.dashed"
            case .ambient: return "sparkles"
            case .playback: return "speedometer"
            case .tracks: return "captions.bubble.fill"
            case .shortcuts: return "keyboard"
            case .advanced: return "terminal.fill"
            }
        }
    }

    private var visibleSections: [SettingsSection] {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return SettingsSection.allCases }
        return SettingsSection.allCases.filter { $0.rawValue.localizedCaseInsensitiveContains(q) }
    }

    var body: some View {
        HStack(spacing: 0) {
            settingsSidebar

            Rectangle()
                .fill(Color.white.opacity(0.08))
                .frame(width: 1)

            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    Text(selectedSection.rawValue)
                        .font(.title2.weight(.bold))

                    switch selectedSection {
                    case .folders: foldersSection
                    case .metadata: metadataSection
                    case .glass: glassSection
                    case .ambient: ambientSection
                    case .playback: playbackSection
                    case .tracks: tracksSection
                    case .shortcuts: shortcutsSection
                    case .advanced: advancedSection
                    }
                }
                .padding(24)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(PillScrollerAttachment(insets: NSEdgeInsets(top: 8, left: 0, bottom: 8, right: 2)))
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(red: 0.12, green: 0.12, blue: 0.13))
        }
        .onAppear {
            loadMPVConf()
            tmdbKeyInput = MetadataKeychain.read(account: MetadataKeychain.tmdbKeyAccount)
            omdbKeyInput = MetadataKeychain.read(account: MetadataKeychain.omdbKeyAccount)
        }
    }

    private var settingsSidebar: some View {
        VStack(alignment: isSidebarCollapsed ? .center : .leading, spacing: 8) {
            HStack {
                if isSidebarCollapsed {
                    Spacer(minLength: 0)
                }
                Button {
                    withAnimation(.spring(response: 0.26, dampingFraction: 0.88)) {
                        isSidebarCollapsed.toggle()
                    }
                } label: {
                    Image(systemName: "sidebar.left")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(.secondary)
                        .frame(width: 28, height: 26)
                        .background(RoundedRectangle(cornerRadius: 6).fill(Color.white.opacity(0.001)))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(isSidebarCollapsed ? "Expand Sidebar" : "Collapse Sidebar to Icons")
                Spacer(minLength: 0)
            }
            .padding(.top, 8)
            .padding(.leading, isSidebarCollapsed ? 0 : 14)
            .padding(.trailing, isSidebarCollapsed ? 0 : 8)

            if !isSidebarCollapsed {
                TextField("Search settings…", text: $searchText)
                    .textFieldStyle(.roundedBorder)
                    .padding(.horizontal, 10)
                    .transition(.opacity)
            }

            ScrollView(.vertical, showsIndicators: false) {
                VStack(spacing: 4) {
                    ForEach(visibleSections) { section in
                        let selected = (selectedSection == section)
                        Button {
                            selectedSection = section
                        } label: {
                            HStack(spacing: isSidebarCollapsed ? 0 : 9) {
                                Image(systemName: section.icon)
                                    .font(.system(size: 14, weight: .medium))
                                    .foregroundStyle(selected ? .white : Color.accentColor)
                                    .frame(width: 20, alignment: .center)

                                if !isSidebarCollapsed {
                                    Text(section.rawValue)
                                        .font(.system(size: 13, weight: selected ? .semibold : .medium))
                                        .foregroundStyle(.primary)
                                        .lineLimit(1)
                                    Spacer(minLength: 0)
                                }
                            }
                            .padding(.horizontal, isSidebarCollapsed ? 0 : 10)
                            .frame(maxWidth: isSidebarCollapsed ? 38 : .infinity, minHeight: 32)
                            .background(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .fill(selected ? Color.accentColor.opacity(isSidebarCollapsed ? 0.90 : 0.85) : Color.clear)
                            )
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .help(isSidebarCollapsed ? section.rawValue : "")
                    }
                }
                .padding(.horizontal, isSidebarCollapsed ? 0 : 8)
                .padding(.top, 4)
            }
        }
        .padding(.bottom, 10)
        .frame(width: isSidebarCollapsed ? 58 : 224)
        .frame(maxHeight: .infinity)
        .background(Color(red: 0.16, green: 0.16, blue: 0.17))
        .clipped()
    }

    private var metadataSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Vyro automatically finds titles, posters, banners, ratings, episode names, and cast when you're online, saves everything locally (SQLite + MetadataCache), and works 100% offline afterward. When offline, no internet popups are shown.")
                .font(.callout)
                .foregroundStyle(.secondary)

            HStack(spacing: 12) {
                Circle()
                    .fill(metadataService.isOnline ? Color.green : Color.orange)
                    .frame(width: 9, height: 9)
                Text(metadataService.isOnline
                     ? (metadataService.isSyncing ? "Online — Fetching info in background…" : "Online")
                     : "Offline — Waiting silently (videos play normally)")
                    .font(.callout.weight(.medium))
                Spacer()
                Text("\(metadataService.cachedCount) cached")
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
            }
            .padding(12)
            .background(RoundedRectangle(cornerRadius: 10).fill(Color.white.opacity(0.06)))

            Form {
                Toggle("Auto-fetch metadata & artwork when online", isOn: $metadataService.autoFetchEnabled)

                Section("Built-in Free Providers (Zero Setup)") {
                    LabeledContent("TV Shows & Anime", value: "TVMaze (banners, posters, episodes, cast)")
                    LabeledContent("Movies", value: "iTunes Search (posters, synopsis, runtime, MPAA)")
                }

                Section("Optional Upgrade Keys (Stored in macOS Keychain)") {
                    SecureField("TMDB API Key or Read Access Token (free)", text: $tmdbKeyInput)
                    Text("Unlocks full Infuse-grade movie & TV backdrops, transparent title logos, TMDB ratings, certifications, and full cast portraits (themoviedb.org).")
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    SecureField("OMDb API Key (optional)", text: $omdbKeyInput)
                    Text("Adds IMDb, Rotten Tomatoes, and Metascore rating badges alongside TMDB.")
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    HStack {
                        Button("Save Keys") {
                            MetadataKeychain.save(tmdbKeyInput, account: MetadataKeychain.tmdbKeyAccount)
                            MetadataKeychain.save(omdbKeyInput, account: MetadataKeychain.omdbKeyAccount)
                            metadataService.refreshAPIKeyStatus()
                            savedKeysNotice = true
                            DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) {
                                savedKeysNotice = false
                            }
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(VyroTheme.accent)

                        if savedKeysNotice {
                            Text("Saved to Keychain")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.green)
                        }
                    }
                }
            }
            .formStyle(.grouped)

            HStack(spacing: 12) {
                Button("Fetch Missing Info Now") {
                    metadataService.refreshAll(items: appState.libraryService.items)
                }
                .buttonStyle(.borderedProminent)
                .tint(VyroTheme.accent)
                .disabled(!metadataService.isOnline)

                Button("Clear Cached Metadata", role: .destructive) {
                    metadataService.clearCache()
                }
                .buttonStyle(.bordered)
            }
        }
    }

    private var foldersSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Vyro only scans, thumbnails, and displays videos from folders listed below. Access is strictly read-only via macOS Security-Scoped Bookmarks.")
                .font(.callout)
                .foregroundStyle(.secondary)

            Button {
                _ = permissionManager.promptAndGrantFolder()
            } label: {
                Label("Add Allowed Folder…", systemImage: "folder.badge.plus")
            }
            .buttonStyle(.borderedProminent)
            .tint(VyroTheme.accent)

            if permissionManager.allowedFolders.isEmpty {
                Text("No folders granted yet.")
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 12)
            } else {
                ForEach(permissionManager.allowedFolders) { folder in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(folder.displayName).font(.headline)
                            Text(folder.canonicalPath)
                                .font(.system(.caption, design: .monospaced))
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Text(folder.isAvailable ? "Read-Only" : "Unavailable")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(folder.isAvailable ? VyroTheme.accent : .yellow)
                        Button("Revoke", role: .destructive) {
                            permissionManager.revokeFolder(id: folder.id)
                        }
                    }
                    .padding(12)
                    .background(RoundedRectangle(cornerRadius: 10).fill(Color.white.opacity(0.06)))
                }
            }
        }
    }

    private var glassSection: some View {
        Form {
            Toggle("Enable Liquid Glass UI", isOn: $glassSettings.isEnabled)
            Toggle("Smooth Animations (120Hz)", isOn: $glassSettings.smoothAnimations)
            Picker("Glass Material Style", selection: $glassSettings.style) {
                ForEach(GlassStyle.allCases) { s in Text(s.rawValue).tag(s) }
            }
            .disabled(!glassSettings.isEnabled)
            Slider(value: $glassSettings.tintOpacity, in: 0.05...0.9) {
                Text("Tint Opacity (\(Int(glassSettings.tintOpacity * 100))%)")
            }
            .disabled(!glassSettings.isEnabled)
            Slider(value: $glassSettings.borderOpacity, in: 0...0.6) {
                Text("Specular Border (\(Int(glassSettings.borderOpacity * 100))%)")
            }
            .disabled(!glassSettings.isEnabled)
            Slider(value: $glassSettings.cornerRadius, in: 8...32) {
                Text("Corner Radius (\(Int(glassSettings.cornerRadius)) pt)")
            }
            Slider(value: $glassSettings.autoHideDelay, in: 1...10) {
                Text("Control Auto-Hide (\(String(format: "%.1fs", glassSettings.autoHideDelay)))")
            }
            Button("Reset Glass Settings") { glassSettings.resetDefaults() }
        }
        .formStyle(.grouped)
    }

    private var ambientSection: some View {
        Form {
            Picker("Intensity Preset", selection: $ambientSettings.mode) {
                ForEach(AmbientMode.allCases) { m in Text(m.rawValue).tag(m) }
            }
            Picker("Active Scope", selection: $ambientSettings.scope) {
                ForEach(AmbientScope.allCases) { s in Text(s.rawValue).tag(s) }
            }
            Toggle("Use Custom Fine-Tuning", isOn: $ambientSettings.useCustom)
            if ambientSettings.useCustom {
                Slider(value: $ambientSettings.blurSigma, in: 4...40) { Text("Blur Sigma") }
                Slider(value: $ambientSettings.saturation, in: 0.5...2.2) { Text("Saturation Boost") }
                Slider(value: $ambientSettings.opacity, in: 0.05...1.0) { Text("Glow Opacity") }
                Slider(value: $ambientSettings.smoothing, in: 0.03...0.45) { Text("Scene Smoothing") }
            }
            Toggle("Auto-detect baked-in black bars (cropdetect)", isOn: $ambientSettings.cropDetectEnabled)
        }
        .formStyle(.grouped)
    }

    private var playbackSection: some View {
        Form {
            Slider(value: $appState.defaultPlaybackSpeed, in: 0.25...4.0, step: 0.05) {
                Text("Default Speed (\(PlaybackSpeedPresets.label(for: appState.defaultPlaybackSpeed)))")
            }
            Toggle("Pitch correction when changing speed", isOn: Binding(
                get: { appState.mpv.pitchCorrection },
                set: { appState.mpv.setPitchCorrection($0) }
            ))
            Toggle("Show remaining time on right of seekbar", isOn: $appState.showRemainingTime)
        }
        .formStyle(.grouped)
    }

    private var tracksSection: some View {
        Form {
            TextField("Preferred Audio Languages (e.g. jpn,eng)", text: $appState.preferredAudioLanguages)
            TextField("Preferred Subtitle Languages (e.g. eng,en)", text: $appState.preferredSubtitleLanguages)
            Text("Vyro's Smart Track Selector mirrors mpvEx's multi-pass Anime / Live-Action engine and always respects saved manual choices (including Subtitles Off).")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .formStyle(.grouped)
    }

    private var shortcutsSection: some View {
        VStack(alignment: .leading, spacing: 20) {
            shortcutGroup("Playback & Navigation", items: [
                ("Space", "Play / Pause (tap)"),
                ("Hold Space", "Temporary 2× speed boost (release to return)"),
                ("⌘F / ⌃⌘F / F", "Toggle fullscreen"),
                ("Esc", "Close popover, exit fullscreen, or return Home"),
                ("Double-click bar", "Toggle window Fill (Home & Player)"),
                ("← / →", "Short jump (-10s / +10s)"),
                ("⇧ ← / ⇧ →", "Fine exact jump (-1s / +1s)"),
                ("⌃⌘ ← / ⌃⌘ →", "Very short jump (-3s / +3s)"),
                ("⌥ ← / ⌥ →", "Seek -30s / +30s"),
                ("⌘⇧ ← / ⌘⇧ →", "Medium jump (-1m / +1m)"),
                ("⌘⌥⇧ ← / →", "Long jump (-5m / +5m)"),
                ("E / .", "Next frame (step forward)"),
                (",", "Previous frame (step backward)"),
                ("I", "Show elapsed time / position OSD"),
                ("+ / - / =", "Speed +0.1× / -0.1× / Reset 1.0× (numpad too)"),
                ("[ / ]", "Speed -0.1× / +0.1×")
            ])

            shortcutGroup("Audio & Subtitles", items: [
                ("↑ / ↓", "Volume +5% / -5%"),
                ("M", "Mute / Unmute"),
                ("L", "Cycle audio track"),
                ("S", "Cycle subtitle track"),
                ("⇧S", "Toggle subtitles on / off"),
                ("J / H", "Subtitle delay +50ms / -50ms")
            ])

            shortcutGroup("Video Adjustments", items: [
                ("A", "Cycle aspect ratio"),
                ("C", "Cycle cropping ratio"),
                ("D", "Toggle deinterlacing"),
                ("Z", "Cycle zoom mode (100%–200%)"),
                ("⌘⌥S", "Save snapshot to Desktop"),
                ("⌘⇧R", "Start / stop recording playback")
            ])

            shortcutGroup("Chapters, Queue & Playlist", items: [
                ("⌘→ / ⌘←", "Next / previous track in queue"),
                ("⌃N / ⌃P", "Next / previous title in queue"),
                ("⌃D / ⌃U", "Next / previous chapter"),
                ("⌘Z", "Toggle shuffle / random"),
                ("⇧L", "Cycle repeat mode (Off → All → One)"),
                ("⌃M", "Open disc menu (shows unsupported notice)")
            ])

            shortcutGroup("App, Controls & Files", items: [
                ("⌘S", "Toggle player Settings popover"),
                ("⌘O", "Open single file (temp grant)"),
                ("⇧⌘O", "Add allowed folder (read-only)"),
                ("⌘U", "Open stream URL"),
                ("⌘B", "Save bookmark at current timestamp")
            ])

            Text("A-B Loop is also available in the Playback menu bar and the player Inspector.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.top, 2)
        }
    }

    private func shortcutGroup(_ title: String, items: [(String, String)]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.secondary)
                .padding(.bottom, 2)
            VStack(alignment: .leading, spacing: 2) {
                ForEach(Array(items.enumerated()), id: \.offset) { idx, item in
                    shortcutRow(item.0, item.1)
                    if idx < items.count - 1 {
                        Divider().opacity(0.18)
                    }
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(Color.white.opacity(0.05))
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(Color.white.opacity(0.08), lineWidth: 1)
                    )
            )
        }
    }

    private func shortcutRow(_ keys: String, _ desc: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(keys)
                .font(.system(size: 12.5, weight: .semibold, design: .monospaced))
                .foregroundStyle(VyroTheme.accent)
                .frame(width: 148, alignment: .leading)
            Text(desc)
                .font(.system(size: 13))
                .foregroundStyle(.primary)
            Spacer()
        }
        .padding(.vertical, 5)
    }

    private var advancedSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Custom libmpv configuration (`~/Library/Application Support/Vyro/mpv.conf`). Restart playback to apply.")
                .font(.callout)
                .foregroundStyle(.secondary)
            TextEditor(text: $mpvConfText)
                .font(.system(.body, design: .monospaced))
                .frame(height: 260)
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.white.opacity(0.15)))
            HStack {
                Spacer()
                Button("Save mpv.conf") {
                    saveMPVConf()
                }
                .buttonStyle(.borderedProminent)
                .tint(VyroTheme.accent)
            }
        }
    }

    private func mpvConfURL() -> URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            .appendingPathComponent("Vyro", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("mpv.conf")
    }

    private func loadMPVConf() {
        mpvConfText = (try? String(contentsOf: mpvConfURL(), encoding: .utf8)) ?? ""
    }

    private func saveMPVConf() {
        try? mpvConfText.write(to: mpvConfURL(), atomically: true, encoding: .utf8)
        appState.mpv.showOSD("Saved mpv.conf")
    }
}
