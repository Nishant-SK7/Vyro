import AppKit
import VyroDesignSystem
import VyroPermissions
import SwiftUI

/// Shared public-API window chrome helper for our native AppKit `NSWindow`.
/// Keeps `titlebarAppearsTransparent = false` so AppKit's `NSTitlebarView` continues to
/// receive hit-tests and own cross-monitor dragging natively (setting it to `true` makes
/// the titlebar click-through to `contentView`, triggering macOS 27's drag jump & warning),
/// while setting `NSTitlebarBackgroundView` and `_NSTitlebarDecorationView` to `alphaValue = 0`
/// so the titlebar stays 100% visually transparent edge-to-edge and hidden in fullscreen.
@MainActor
enum VyroWindowChrome {
    static func applyTransparentTitlebar(to window: NSWindow, isFullscreen: Bool = false) {
        window.styleMask.insert([.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView])
        window.title = ""
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = false
        window.titlebarSeparatorStyle = .none
        window.toolbar = nil
        window.isMovable = true
        window.isMovableByWindowBackground = false
        window.resizeIncrements = NSSize(width: 1, height: 1)

        if let titlebarContainer = window.standardWindowButton(.closeButton)?.superview?.superview {
            titlebarContainer.isHidden = isFullscreen
            if !isFullscreen {
                hideBackgroundSubviews(in: titlebarContainer)
            }
        }
    }

    static func refreshTitlebarAlpha(on window: NSWindow) {
        guard let titlebarContainer = window.standardWindowButton(.closeButton)?.superview?.superview,
              !titlebarContainer.isHidden else { return }
        hideBackgroundSubviews(in: titlebarContainer)
    }

    private static func hideBackgroundSubviews(in titlebarContainer: NSView) {
        for subview in titlebarContainer.subviews {
            let name = String(describing: type(of: subview))
            if name.contains("Background") || name.contains("Decoration") {
                subview.alphaValue = 0
            }
        }
    }
}

@MainActor
final class VyroAppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate, NSMenuDelegate {
    let appState = AppState()
    var mainWindow: NSWindow?
    private var settingsWindow: NSWindow?

    private weak var playPauseMenuItem: NSMenuItem?
    private weak var recordMenuItem: NSMenuItem?
    private weak var ambientMenu: NSMenu?
    private weak var liquidGlassMenuItem: NSMenuItem?
    private weak var smoothAnimMenuItem: NSMenuItem?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        if let iconURL = Bundle.main.url(forResource: "AppIcon", withExtension: "icns"),
           let icon = NSImage(contentsOf: iconURL) {
            NSApp.applicationIconImage = icon
        }
        NSApp.mainMenu = buildMainMenu()
        createAndShowMainWindow()
        NSApp.activate(ignoringOtherApps: true)
    }

    func createAndShowMainWindow() {
        if let existing = mainWindow {
            existing.makeKeyAndOrderFront(nil)
            return
        }
        let screen = NSScreen.main ?? NSScreen.screens.first
        let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let w = min(1140, (visible.width * 0.88).rounded())
        let h = min(720, (visible.height * 0.88).rounded())
        let initialRect = NSRect(
            x: (visible.midX - w / 2).rounded(),
            y: (visible.midY - h / 2).rounded(),
            width: w,
            height: h
        )

        let window = NSWindow(
            contentRect: initialRect,
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.delegate = self
        window.isReleasedWhenClosed = false
        window.backgroundColor = .black
        window.minSize = NSSize(width: 360, height: 220)
        window.collectionBehavior = [.managed, .participatesInCycle, .fullScreenNone]
        window.acceptsMouseMovedEvents = true
        VyroWindowChrome.applyTransparentTitlebar(to: window, isFullscreen: false)

        let rootView = RootView()
            .environmentObject(appState)
            .environmentObject(appState.glassSettings)
            .environmentObject(appState.ambientSettings)
            .environmentObject(appState.permissionManager)
            .environmentObject(appState.libraryService)
            .environmentObject(appState.metadataService)
            .environmentObject(appState.mpv)
            .preferredColorScheme(.dark)
            .frame(minWidth: 360, minHeight: 220)

        window.contentView = NSHostingView(rootView: rootView)
        window.makeKeyAndOrderFront(nil)
        VyroWindowChrome.refreshTitlebarAlpha(on: window)
        self.mainWindow = window
    }

    @objc func openSettingsWindow(_ sender: Any? = nil) {
        if let settingsWindow {
            settingsWindow.makeKeyAndOrderFront(nil)
            return
        }
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 780, height: 560),
            styleMask: [.titled, .closable, .miniaturizable],
            backing: .buffered,
            defer: false
        )
        window.title = "Vyro Settings"
        window.identifier = NSUserInterfaceItemIdentifier("com_apple_SwiftUI_Settings_window")
        window.isReleasedWhenClosed = false
        window.backgroundColor = .black
        let content = SettingsView()
            .environmentObject(appState)
            .environmentObject(appState.glassSettings)
            .environmentObject(appState.ambientSettings)
            .environmentObject(appState.permissionManager)
            .environmentObject(appState.metadataService)
            .preferredColorScheme(.dark)
            .frame(width: 780, height: 560)
        window.contentView = NSHostingView(rootView: content)
        window.center()
        window.makeKeyAndOrderFront(nil)
        self.settingsWindow = window
    }

    @objc func showSettingsWindow(_ sender: Any?) {
        openSettingsWindow(sender)
    }

    // MARK: - NSWindowDelegate

    func windowDidBecomeKey(_ notification: Notification) {
        guard let window = notification.object as? NSWindow, window === mainWindow else { return }
        VyroWindowChrome.refreshTitlebarAlpha(on: window)
    }

    func windowDidResignKey(_ notification: Notification) {
        guard let window = notification.object as? NSWindow, window === mainWindow else { return }
        VyroWindowChrome.refreshTitlebarAlpha(on: window)
    }

    func windowDidChangeScreen(_ notification: Notification) {
        guard let window = notification.object as? NSWindow, window === mainWindow else { return }
        VyroWindowChrome.refreshTitlebarAlpha(on: window)
        NSLog("Vyro/Win: didChangeScreen frame=%@ screen=%@",
              NSStringFromRect(window.frame),
              NSStringFromRect(window.screen?.frame ?? .zero))
    }

    func windowWillMove(_ notification: Notification) {
        guard let window = notification.object as? NSWindow, window === mainWindow else { return }
        NSLog("Vyro/Win: willMove frame=%@ mouse=%@",
              NSStringFromRect(window.frame),
              NSStringFromPoint(NSEvent.mouseLocation))
    }

    // MARK: - Native Menu Bar

    private func buildMainMenu() -> NSMenu {
        let mainMenu = NSMenu()

        // App menu
        let appMenuItem = NSMenuItem()
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "About Vyro", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        appMenu.addItem(.separator())
        let settingsItem = NSMenuItem(title: "Settings…", action: #selector(openSettingsWindow(_:)), keyEquivalent: ",")
        settingsItem.target = self
        appMenu.addItem(settingsItem)
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Hide Vyro", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        let hideOthers = NSMenuItem(title: "Hide Others", action: #selector(NSApplication.hideOtherApplications(_:)), keyEquivalent: "h")
        hideOthers.keyEquivalentModifierMask = [.command, .option]
        appMenu.addItem(hideOthers)
        appMenu.addItem(withTitle: "Show All", action: #selector(NSApplication.unhideAllApplications(_:)), keyEquivalent: "")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Quit Vyro", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appMenuItem.submenu = appMenu
        mainMenu.addItem(appMenuItem)

        // File menu
        let fileMenuItem = NSMenuItem()
        let fileMenu = NSMenu(title: "File")
        let addFolder = NSMenuItem(title: "Add Allowed Folder…", action: #selector(menuAddAllowedFolder), keyEquivalent: "o")
        addFolder.keyEquivalentModifierMask = [.command, .shift]
        addFolder.target = self
        fileMenu.addItem(addFolder)
        let openFile = NSMenuItem(title: "Open File…", action: #selector(menuOpenFile), keyEquivalent: "o")
        openFile.target = self
        fileMenu.addItem(openFile)
        let openURL = NSMenuItem(title: "Open Stream URL…", action: #selector(menuOpenStreamURL), keyEquivalent: "u")
        openURL.target = self
        fileMenu.addItem(openURL)
        fileMenuItem.submenu = fileMenu
        mainMenu.addItem(fileMenuItem)

        // Edit menu (enables Cut/Copy/Paste/Select All in Search, URL, and mpv.conf fields)
        let editMenuItem = NSMenuItem()
        let editMenu = NSMenu(title: "Edit")
        editMenu.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        let redo = NSMenuItem(title: "Redo", action: Selector(("redo:")), keyEquivalent: "z")
        redo.keyEquivalentModifierMask = [.command, .shift]
        editMenu.addItem(redo)
        editMenu.addItem(.separator())
        editMenu.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editMenuItem.submenu = editMenu
        mainMenu.addItem(editMenuItem)

        // Playback menu
        let playbackMenuItem = NSMenuItem()
        let playbackMenu = NSMenu(title: "Playback")
        playbackMenu.delegate = self
        let ppItem = NSMenuItem(title: "Play", action: #selector(menuTogglePlayPause), keyEquivalent: "")
        ppItem.target = self
        playbackMenu.addItem(ppItem)
        playPauseMenuItem = ppItem
        playbackMenu.addItem(.separator())
        playbackMenu.addItem(targetItem("Speed Up (+0.1×)", #selector(menuSpeedUp)))
        playbackMenu.addItem(targetItem("Slow Down (-0.1×)", #selector(menuSpeedDown)))
        playbackMenu.addItem(targetItem("Reset Speed (1.0×)", #selector(menuResetSpeed)))
        playbackMenu.addItem(.separator())
        playbackMenu.addItem(targetItem("Subtitle Earlier (-50ms)", #selector(menuSubEarlier)))
        playbackMenu.addItem(targetItem("Subtitle Later (+50ms)", #selector(menuSubLater)))
        playbackMenu.addItem(.separator())
        playbackMenu.addItem(targetItem("Add Bookmark", #selector(menuAddBookmark), key: "b", mods: [.command]))
        playbackMenu.addItem(targetItem("Take Snapshot", #selector(menuTakeSnapshot), key: "s", mods: [.command, .option]))
        let recItem = targetItem("Record Playback", #selector(menuToggleRecording), key: "r", mods: [.command, .shift])
        playbackMenu.addItem(recItem)
        recordMenuItem = recItem
        playbackMenu.addItem(targetItem("Toggle A-B Loop", #selector(menuToggleABLoop)))
        playbackMenuItem.submenu = playbackMenu
        mainMenu.addItem(playbackMenuItem)

        // Ambient Mode menu
        let ambientMenuItem = NSMenuItem()
        let ambMenu = NSMenu(title: "Ambient Mode")
        ambMenu.delegate = self
        for mode in AmbientMode.allCases {
            let item = NSMenuItem(title: mode.rawValue, action: #selector(menuSelectAmbientMode(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = mode.rawValue
            ambMenu.addItem(item)
        }
        ambientMenuItem.submenu = ambMenu
        ambientMenu = ambMenu
        mainMenu.addItem(ambientMenuItem)

        // Appearance menu
        let appearanceMenuItem = NSMenuItem()
        let appearanceMenu = NSMenu(title: "Appearance")
        appearanceMenu.delegate = self
        let glassItem = targetItem("Enable Liquid Glass", #selector(menuToggleGlass))
        appearanceMenu.addItem(glassItem)
        liquidGlassMenuItem = glassItem
        let animItem = targetItem("Smooth Animations", #selector(menuToggleSmoothAnimations))
        appearanceMenu.addItem(animItem)
        smoothAnimMenuItem = animItem
        appearanceMenuItem.submenu = appearanceMenu
        mainMenu.addItem(appearanceMenuItem)

        // Window menu
        let windowMenuItem = NSMenuItem()
        let windowMenu = NSMenu(title: "Window")
        windowMenu.addItem(withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        windowMenu.addItem(withTitle: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        windowMenuItem.submenu = windowMenu
        mainMenu.addItem(windowMenuItem)

        return mainMenu
    }

    private func targetItem(_ title: String, _ action: Selector, key: String = "", mods: NSEvent.ModifierFlags = []) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        if !key.isEmpty { item.keyEquivalentModifierMask = mods }
        item.target = self
        return item
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        playPauseMenuItem?.title = appState.mpv.isPaused ? "Play" : "Pause"
        recordMenuItem?.title = appState.mpv.isRecording ? "Stop Recording" : "Record Playback"
        liquidGlassMenuItem?.state = appState.glassSettings.isEnabled ? .on : .off
        smoothAnimMenuItem?.state = appState.glassSettings.smoothAnimations ? .on : .off
        if menu === ambientMenu {
            let current = appState.ambientSettings.mode.rawValue
            for item in menu.items {
                item.state = (item.representedObject as? String) == current ? .on : .off
            }
        }
    }

    @objc private func menuAddAllowedFolder() { _ = appState.permissionManager.promptAndGrantFolder() }
    @objc private func menuOpenFile() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.prompt = "Open"
        if panel.runModal() == .OK, let url = panel.url {
            appState.openExternalFile(url: url, grantSingleFile: true)
        }
    }
    @objc private func menuOpenStreamURL() { appState.showOpenURLSheet = true }
    @objc private func menuTogglePlayPause() { appState.mpv.togglePlayPause() }
    @objc private func menuSpeedUp() { appState.mpv.setSpeed(appState.mpv.speed + 0.1) }
    @objc private func menuSpeedDown() { appState.mpv.setSpeed(appState.mpv.speed - 0.1) }
    @objc private func menuResetSpeed() { appState.mpv.setSpeed(1.0) }
    @objc private func menuSubEarlier() { appState.mpv.adjustSubtitleDelay(by: -0.05) }
    @objc private func menuSubLater() { appState.mpv.adjustSubtitleDelay(by: 0.05) }
    @objc private func menuAddBookmark() { appState.addBookmark() }
    @objc private func menuTakeSnapshot() { appState.mpv.takeSnapshot() }
    @objc private func menuToggleRecording() { appState.mpv.toggleRecording() }
    @objc private func menuToggleABLoop() { appState.mpv.toggleABLoop() }
    @objc private func menuSelectAmbientMode(_ sender: NSMenuItem) {
        if let raw = sender.representedObject as? String, let mode = AmbientMode(rawValue: raw) {
            appState.ambientSettings.mode = mode
        }
    }
    @objc private func menuToggleGlass() { appState.glassSettings.isEnabled.toggle() }
    @objc private func menuToggleSmoothAnimations() { appState.glassSettings.smoothAnimations.toggle() }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag {
            createAndShowMainWindow()
        }
        return true
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        guard let url = urls.first else { return }
        Task { @MainActor in
            appState.openExternalFile(url: url, grantSingleFile: true)
            mainWindow?.makeKeyAndOrderFront(nil)
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }
}

@main
enum VyroMain {
    @MainActor
    static func main() {
        let app = NSApplication.shared
        let delegate = VyroAppDelegate()
        app.delegate = delegate
        withExtendedLifetime(delegate) {
            app.run()
        }
    }
}

struct RootView: View {
    @EnvironmentObject private var appState: AppState
    @EnvironmentObject private var permissionManager: FolderPermissionManager

    var body: some View {
        ZStack {
            if !appState.isPlayerPresented {
                MainShellView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .transition(.opacity)
            } else {
                PlayerWindowView()
                    .transition(.opacity.combined(with: .scale(scale: 0.99)))
            }
        }
        .ignoresSafeArea(.container, edges: .top)
        .animation(appState.glassSettings.animation(VyroTheme.standardSpring), value: appState.isPlayerPresented)
        .sheet(isPresented: $appState.showOpenURLSheet) {
            OpenURLSheet()
                .environmentObject(appState)
        }
        .sheet(item: $permissionManager.pendingPermissionRequest) { request in
            PermissionGateSheet(request: request)
                .environmentObject(permissionManager)
        }
    }
}

struct OpenURLSheet: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.dismiss) private var dismiss
    @State private var urlText = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Open Stream URL")
                .font(.title3.weight(.semibold))
            Text("Supports HTTP/HTTPS, HLS, RTSP, RTMP, SMB, FTP, SFTP, and WebDAV URLs (plus yt-dlp links when installed).")
                .font(.callout)
                .foregroundStyle(.secondary)
            TextField("https://example.com/video.m3u8", text: $urlText)
                .textFieldStyle(.roundedBorder)
                .onSubmit {
                    appState.openStreamURL(urlText)
                    dismiss()
                }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                Button("Play") {
                    appState.openStreamURL(urlText)
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
                .tint(VyroTheme.accent)
                .disabled(urlText.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(22)
        .frame(width: 460)
    }
}

struct PermissionGateSheet: View {
    let request: FolderPermissionManager.PermissionRequest
    @EnvironmentObject private var permissionManager: FolderPermissionManager
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Image(systemName: "lock.shield.fill")
                    .font(.title2)
                    .foregroundStyle(VyroTheme.accent)
                Text("Folder Permission Required")
                    .font(.title3.weight(.semibold))
            }
            Text(request.reason)
                .font(.callout)
                .foregroundStyle(.secondary)
            Text(request.targetURL.path)
                .font(.system(.caption, design: .monospaced))
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 8).fill(Color.white.opacity(0.06)))
            HStack {
                Spacer()
                Button("Not Now") {
                    permissionManager.pendingPermissionRequest = nil
                    dismiss()
                }
                Button("Grant Read-Only Access…") {
                    let target = request.targetURL
                    permissionManager.pendingPermissionRequest = nil
                    dismiss()
                    _ = permissionManager.promptAndGrantFolder(startingAt: target)
                }
                .buttonStyle(.borderedProminent)
                .tint(VyroTheme.accent)
            }
        }
        .padding(22)
        .frame(width: 460)
    }
}
