import AppKit
import VyroAmbientRenderer
import VyroDesignSystem
import VyroMPVCore
import SwiftUI

private final class RevealController {
    var hideWorkItem: DispatchWorkItem?
    var lastRevealTime: TimeInterval = 0
}

struct PlayerWindowView: View {
    @EnvironmentObject private var appState: AppState
    @EnvironmentObject private var mpv: MPVEngine
    @EnvironmentObject private var glassSettings: GlassSettings
    @EnvironmentObject private var ambientSettings: AmbientSettings

    @State private var showControls = true
    @State private var showInspector = false
    @State private var revealController = RevealController()
    @State private var isFullscreen = false
    @State private var savedWindowedFrame: NSRect?
    @State private var keyMonitor: Any?
    @State private var mouseMonitor: Any?
    @State private var didFitCurrentVideo = false

    private static let titleBarHeight: CGFloat = 36

    private var displayFilename: String {
        if !mpv.currentPath.isEmpty && !mpv.currentPath.contains("://") {
            return URL(fileURLWithPath: mpv.currentPath).lastPathComponent
        }
        return mpv.mediaTitle.isEmpty ? "Vyro" : mpv.mediaTitle
    }

    var body: some View {
        VStack(spacing: 0) {
            if !isFullscreen {
                windowedTitleBar
            }

            videoPlayerArea
        }
        .background(Color.black)
        .ignoresSafeArea(.container, edges: .top)
        .animation(glassSettings.animation(VyroTheme.standardSpring), value: showControls)
        .animation(glassSettings.animation(VyroTheme.snappySpring), value: showInspector)
        .animation(glassSettings.animation(VyroTheme.gentleFade), value: mpv.osdMessage)
        .onAppear {
            configureWindowForInstantFullscreen()
            syncFullscreenState()
            revealControls()
            installKeyboardMonitor()
            installMouseMonitor()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didEnterFullScreenNotification)) { note in
            if let w = note.object as? NSWindow {
                NSLog("Vyro/FS: detected native macOS didEnterFullScreen frame=%@", NSStringFromRect(w.frame))
            }
            isFullscreen = true
            appState.isPlayerFullscreen = true
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didExitFullScreenNotification)) { note in
            if let w = note.object as? NSWindow {
                NSLog("Vyro/FS: detected native macOS didExitFullScreen frame=%@", NSStringFromRect(w.frame))
            }
            isFullscreen = false
            appState.isPlayerFullscreen = false
            revealControls()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in
            if isFullscreen {
                NSApp.presentationOptions = []
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            if isFullscreen {
                NSApp.presentationOptions = [.autoHideMenuBar, .autoHideDock]
            }
        }
        .onChange(of: mpv.videoHeight) { _, newHeight in
            if newHeight > 0 && mpv.videoWidth > 0 && !isFullscreen && !didFitCurrentVideo {
                didFitCurrentVideo = true
                DispatchQueue.main.async {
                    fitWindowToVideoAspectOnce()
                }
            }
        }
        .onChange(of: mpv.videoWidth) { _, newWidth in
            if newWidth > 0 && mpv.videoHeight > 0 && !isFullscreen && !didFitCurrentVideo {
                didFitCurrentVideo = true
                DispatchQueue.main.async {
                    fitWindowToVideoAspectOnce()
                }
            }
        }
        .onChange(of: mpv.currentPath) { _, _ in
            didFitCurrentVideo = false
            savedWindowedFrame = nil
            showInspector = false
        }
        .onDisappear {
            if isFullscreen {
                exitInstantFullscreen(restoreWindowFrame: true)
            }
            if let window = playerWindow() {
                window.collectionBehavior.remove(.fullScreenNone)
                setTrafficLights(hidden: false, on: window)
            }
            NSApp.presentationOptions = []
            removeKeyboardMonitor()
            removeMouseMonitor()
            revealController.hideWorkItem?.cancel()
            NSCursor.unhide()
        }
    }



    private var windowedTitleBar: some View {
        HStack(spacing: 10) {
            Text(displayFilename)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Color.white.opacity(0.88))
                .lineLimit(1)
                .truncationMode(.middle)
                .layoutPriority(-1)

            Spacer(minLength: 6)

            Button {
                appState.closePlayer()
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "chevron.left")
                    Text("Home")
                }
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(.white.opacity(0.85))
                .padding(.horizontal, 8)
                .padding(.vertical, 3.5)
                .background(Capsule().fill(Color.white.opacity(0.08)))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .fixedSize()

            Menu {
                ForEach(AmbientMode.allCases) { mode in
                    Button {
                        ambientSettings.useCustom = false
                        ambientSettings.mode = mode
                    } label: {
                        HStack {
                            Text(mode.rawValue)
                            if ambientSettings.mode == mode {
                                Image(systemName: "checkmark")
                            }
                        }
                    }
                }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "sparkles")
                }
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(ambientSettings.mode == .off ? .white.opacity(0.65) : VyroTheme.accent)
                .padding(.horizontal, 7)
                .padding(.vertical, 3.5)
                .background(Capsule().fill(Color.white.opacity(0.08)))
                .contentShape(Rectangle())
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .help("Ambient Mode: \(ambientSettings.mode.rawValue)")
        }
        .padding(.leading, 78)
        .padding(.trailing, 12)
        .frame(height: Self.titleBarHeight)
        .frame(maxWidth: .infinity)
        .background {
            ZStack {
                Color(red: 0.16, green: 0.16, blue: 0.17)
                TitleBarDragArea()
            }
        }
        .overlay(alignment: .bottom) {
            Rectangle().fill(Color.white.opacity(0.08)).frame(height: 1)
        }
    }

    private var videoPlayerArea: some View {
        GeometryReader { geo in
            let isCompact = geo.size.width < 620
            let notchInset: CGFloat = isFullscreen ? (playerWindow()?.screen?.safeAreaInsets.top ?? 0) : 0
            ZStack {
                // Fullscreen-only floating top header bar
                if isFullscreen && showControls {
                    VStack {
                        HStack(spacing: isCompact ? 8 : 12) {
                            Button {
                                appState.closePlayer()
                            } label: {
                                HStack(spacing: 5) {
                                    Image(systemName: "chevron.left")
                                    if !isCompact {
                                        Text("Home")
                                    }
                                }
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, isCompact ? 10 : 12)
                                .padding(.vertical, 7)
                                .contentShape(Rectangle())
                                .vyroGlass(glassSettings, cornerRadius: 16, tintOpacity: 0.35)
                            }
                            .buttonStyle(.plain)
                            .fixedSize()

                            Text(displayFilename)
                                .font(.system(size: isCompact ? 12.5 : 14, weight: .semibold))
                                .foregroundStyle(.white)
                                .lineLimit(1)
                                .truncationMode(.middle)
                                .layoutPriority(-1)
                                .shadow(color: .black.opacity(0.65), radius: 6)

                            Spacer(minLength: 4)

                            Menu {
                                ForEach(AmbientMode.allCases) { mode in
                                    Button {
                                        ambientSettings.useCustom = false
                                        ambientSettings.mode = mode
                                    } label: {
                                        HStack {
                                            Text(mode.rawValue)
                                            if ambientSettings.mode == mode {
                                                Image(systemName: "checkmark")
                                            }
                                        }
                                    }
                                }
                            } label: {
                                HStack(spacing: 5) {
                                    Image(systemName: "sparkles")
                                    if !isCompact {
                                        Text(ambientSettings.mode.rawValue)
                                    }
                                }
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(ambientSettings.mode == .off ? .white.opacity(0.75) : VyroTheme.accent)
                                .padding(.horizontal, isCompact ? 10 : 12)
                                .padding(.vertical, 7)
                                .contentShape(Rectangle())
                                .vyroGlass(glassSettings, cornerRadius: 16, tintOpacity: 0.35)
                            }
                            .menuStyle(.borderlessButton)
                            .fixedSize()
                        }
                        .padding(.horizontal, isCompact ? 12 : 24)
                        .padding(.top, max(20, notchInset + 8))

                        Spacer()
                    }
                    .frame(width: geo.size.width)
                    .transition(.move(edge: .top).combined(with: .opacity))
                    .zIndex(10)
                }

            // 4. Center OSD toast (Speed, Delay, Snapshot, Bookmark, Loop)
            if let message = mpv.osdMessage {
                VStack {
                    Spacer().frame(height: 82)
                    Text(message)
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 8)
                        .vyroGlass(glassSettings, cornerRadius: 16, tintOpacity: 0.45)
                    Spacer()
                }
                .transition(.opacity.combined(with: .scale(scale: 0.94)))
                .allowsHitTesting(false)
            }

            // 5. Buffering spinner or playback error banner
            if let error = mpv.playbackError {
                VStack(spacing: 10) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.title)
                        .foregroundStyle(.yellow)
                    Text(error)
                        .font(.callout.weight(.medium))
                        .foregroundStyle(.white)
                    Button("Back to Home") {
                        appState.closePlayer()
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(VyroTheme.accent)
                }
                .padding(22)
                .vyroGlass(glassSettings, cornerRadius: 18, tintOpacity: 0.65)
            } else if mpv.isBuffering {
                ProgressView()
                    .scaleEffect(1.3)
                    .tint(.white)
            }

            // 6. Click-outside dismiss scrim + Floating Inspector Popover
            if showInspector {
                Color.black.opacity(0.001)
                    .ignoresSafeArea()
                    .contentShape(Rectangle())
                    .onTapGesture {
                        withAnimation(glassSettings.animation(VyroTheme.snappySpring)) {
                            showInspector = false
                        }
                    }

                VStack {
                    Spacer()
                    HStack {
                        if !isCompact {
                            Spacer()
                        }
                        DraggableInspectorHost(
                            glassSettings: glassSettings,
                            resetKey: mpv.currentPath,
                            maxScrollHeight: max(180, min(330, geo.size.height - (isCompact ? 310 : 285)))
                        )
                        .padding(.horizontal, isCompact ? 10 : 0)
                        .padding(.trailing, isCompact ? 0 : 28)
                        .padding(.bottom, isCompact ? 162 : 138)
                    }
                }
                .transition(.opacity.combined(with: .scale(scale: 0.96, anchor: .bottomTrailing)))
                .zIndex(20)
            }

            // 7. Bottom Floating DRAGGABLE Liquid Glass Pill OSC matching reference screenshot
            if showControls {
                VStack {
                    Spacer()
                    DraggableOSCHost(
                        showInspector: $showInspector,
                        isFullscreen: isFullscreen,
                        availableWidth: geo.size.width,
                        resetKey: mpv.currentPath,
                        onToggleFullscreen: toggleFullscreen,
                        onToggleMiniPlayer: toggleMiniPlayer
                    )
                    .padding(.horizontal, isCompact ? 10 : 28)
                    .padding(.bottom, isCompact ? 14 : 26)
                }
                .frame(width: geo.size.width)
                .zIndex(25)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
            }
            .frame(width: geo.size.width, height: geo.size.height)
        }
        .background {
            // Place GPU video & Ambient Metal backdrop strictly behind all SwiftUI controls
            // so CAOpenGLLayer never intercepts clicks in windowed or fullscreen mode.
            ZStack {
                Color.black

                AmbientBackdropView(
                    renderer: appState.ambientRenderer,
                    parameters: ambientSettings.effectiveParameters,
                    isEnabled: ambientSettings.isActive(isFullscreen: isFullscreen)
                )
                .allowsHitTesting(false)

                MPVVideoLayerView(
                    engine: mpv,
                    ambientRenderer: appState.ambientRenderer,
                    isTransitioningFullScreen: false,
                    isAmbientEnabled: ambientSettings.isActive(isFullscreen: isFullscreen),
                    onDropURL: { url in
                        appState.openExternalFile(url: url, grantSingleFile: true)
                    },
                    onMouseMoved: {
                        revealControls()
                    },
                    onDoubleClick: {
                        toggleFullscreen()
                    }
                )
            }
            .ignoresSafeArea(.container, edges: isFullscreen ? .all : [.bottom, .horizontal])
        }
    }

    private func installKeyboardMonitor() {
        removeKeyboardMonitor()
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            // Ignore when user is typing inside a text field or editor.
            if let responder = NSApp.keyWindow?.firstResponder,
               responder is NSTextView || responder is NSTextField {
                return event
            }
            // Let Cmd-modified shortcuts flow to menu commands (except Cmd+Left/Right seek).
            let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
            if flags.contains(.command) && event.keyCode != 123 && event.keyCode != 124 {
                return event
            }

            switch event.keyCode {
            case 49: // Space
                mpv.togglePlayPause()
                revealControls()
                return nil
            case 123: // Left arrow
                let delta: Double = flags.contains(.shift) ? -1 : (flags.contains(.option) || flags.contains(.command) ? -30 : -5)
                mpv.seek(by: delta, exact: flags.contains(.shift))
                revealControls()
                return nil
            case 124: // Right arrow
                let delta: Double = flags.contains(.shift) ? 1 : (flags.contains(.option) || flags.contains(.command) ? 30 : 5)
                mpv.seek(by: delta, exact: flags.contains(.shift))
                revealControls()
                return nil
            case 126: // Up arrow
                mpv.setVolume(mpv.volume + 5)
                mpv.showOSD("Volume \(Int(mpv.volume.rounded()))%")
                revealControls()
                return nil
            case 125: // Down arrow
                mpv.setVolume(mpv.volume - 5)
                mpv.showOSD("Volume \(Int(mpv.volume.rounded()))%")
                revealControls()
                return nil
            case 53: // Escape
                if showInspector {
                    withAnimation(glassSettings.animation(VyroTheme.snappySpring)) {
                        showInspector = false
                    }
                    return nil
                } else if isFullscreen || {
                    guard let w = playerWindow() else { return false }
                    return w.styleMask.contains(.fullScreen) || isWindowFillingScreen(w)
                }() {
                    toggleFullscreen()
                    return nil
                }
                return event
            default:
                break
            }

            guard let chars = event.charactersIgnoringModifiers?.lowercased() else { return event }
            switch chars {
            case "m":
                mpv.toggleMute()
                revealControls()
                return nil
            case "f":
                toggleFullscreen()
                return nil
            case "[":
                mpv.setSpeed(mpv.speed - 0.1)
                revealControls()
                return nil
            case "]":
                mpv.setSpeed(mpv.speed + 0.1)
                revealControls()
                return nil
            case "=":
                mpv.setSpeed(1.0)
                revealControls()
                return nil
            case "g":
                mpv.adjustSubtitleDelay(by: -0.05)
                return nil
            case "h":
                mpv.adjustSubtitleDelay(by: 0.05)
                return nil
            case "l":
                mpv.toggleABLoop()
                return nil
            case ".":
                mpv.frameStepForward()
                return nil
            case ",":
                mpv.frameStepBackward()
                return nil
            default:
                return event
            }
        }
    }

    private func removeKeyboardMonitor() {
        if let monitor = keyMonitor {
            NSEvent.removeMonitor(monitor)
            keyMonitor = nil
        }
    }

    private func installMouseMonitor() {
        removeMouseMonitor()
        mouseMonitor = NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged]) { event in
            if event.window != nil {
                revealControls()
            }
            return event
        }
    }

    private func removeMouseMonitor() {
        if let monitor = mouseMonitor {
            NSEvent.removeMonitor(monitor)
            mouseMonitor = nil
        }
    }

    private func revealControls() {
        // Never mutate SwiftUI state or recreate timers while dragging/interacting with Settings.
        if showControls && showInspector {
            return
        }
        let now = Date.timeIntervalSinceReferenceDate
        if showControls && (now - revealController.lastRevealTime) < 0.15 {
            return
        }
        revealController.lastRevealTime = now
        if !showControls {
            showControls = true
        }
        NSCursor.unhide()
        revealController.hideWorkItem?.cancel()
        guard !showInspector else { return }
        let work = DispatchWorkItem {
            if !mpv.isPaused && !showInspector {
                showControls = false
                NSCursor.setHiddenUntilMouseMoves(true)
            }
        }
        revealController.hideWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + glassSettings.autoHideDelay, execute: work)
    }

    private func configureWindowForInstantFullscreen() {
        let apply = {
            guard let window = self.playerWindow() else {
                NSLog("Vyro/FS: configureWindowForInstantFullscreen found no window yet")
                return
            }
            window.acceptsMouseMovedEvents = true
            window.collectionBehavior.remove(.fullScreenPrimary)
            window.collectionBehavior.insert(.fullScreenNone)
            window.makeFirstResponder(nil)
            NSLog("Vyro/FS: configured window behavior=%lu style=%lu",
                  window.collectionBehavior.rawValue,
                  window.styleMask.rawValue)
        }
        apply()
        // Re-apply after SwiftUI finishes scene window configuration.
        DispatchQueue.main.async(execute: apply)
    }

    private func playerWindow() -> NSWindow? {
        NSApp.keyWindow ?? NSApp.mainWindow ?? NSApp.windows.first(where: { $0.canBecomeMain && $0.isVisible }) ?? NSApp.windows.first(where: { $0.canBecomeMain })
    }

    private func setTrafficLights(hidden: Bool, on window: NSWindow) {
        window.standardWindowButton(.closeButton)?.isHidden = hidden
        window.standardWindowButton(.miniaturizeButton)?.isHidden = hidden
        window.standardWindowButton(.zoomButton)?.isHidden = hidden
    }

    private func isWindowFillingScreen(_ window: NSWindow) -> Bool {
        guard let screen = window.screen ?? NSScreen.main else { return false }
        let fw = window.frame.width
        let fh = window.frame.height
        let sw = screen.frame.width
        let sh = screen.frame.height
        let vsh = screen.visibleFrame.height
        return fw >= sw - 8 && (fh >= sh - 8 || fh >= vsh - 8)
    }

    private func toggleFullscreen() {
        let w = playerWindow()
        let inNativeFS = w?.styleMask.contains(.fullScreen) ?? false
        let fillsScreen = w.map { isWindowFillingScreen($0) } ?? false
        let effectivelyFS = isFullscreen || appState.isPlayerFullscreen || inNativeFS || fillsScreen
        NSLog("Vyro/FS: toggleFullscreen isFullscreen=%d appFS=%d inNativeFS=%d fills=%d window=%@ screen=%@",
              isFullscreen ? 1 : 0,
              appState.isPlayerFullscreen ? 1 : 0,
              inNativeFS ? 1 : 0,
              fillsScreen ? 1 : 0,
              w.map { NSStringFromRect($0.frame) } ?? "nil",
              w?.screen.map { NSStringFromRect($0.frame) } ?? "nil")

        if let w, inNativeFS {
            // Safety escape hatch if window somehow entered native macOS fullscreen.
            w.toggleFullScreen(nil)
            return
        }

        if effectivelyFS {
            exitInstantFullscreen(restoreWindowFrame: true)
        } else {
            enterInstantFullscreen()
        }
    }

    private func enterInstantFullscreen() {
        guard let window = playerWindow(),
              let screen = window.screen ?? NSScreen.main else {
            NSLog("Vyro/FS: enterInstantFullscreen aborted (window or screen nil)")
            return
        }

        // Only save a genuinely windowed frame (never overwrite with fullscreen size).
        if !isWindowFillingScreen(window) {
            savedWindowedFrame = window.frame
        }
        let targetFrame = screen.frame
        NSLog("Vyro/FS: enter step 1 target=%@ saved=%@",
              NSStringFromRect(targetFrame),
              savedWindowedFrame.map { NSStringFromRect($0) } ?? "nil")

        window.collectionBehavior.remove(.fullScreenPrimary)
        window.collectionBehavior.insert(.fullScreenNone)
        setTrafficLights(hidden: true, on: window)

        // Commit state BEFORE AppKit frame/presentation calls so dual-monitor/re-layout never loses it.
        isFullscreen = true
        appState.isPlayerFullscreen = true

        NSApp.presentationOptions = [.autoHideMenuBar, .autoHideDock]
        NSLog("Vyro/FS: enter step 2 presentationOptions set")

        window.setFrame(targetFrame, display: true, animate: false)
        NSLog("Vyro/FS: enter step 3 frame=%@", NSStringFromRect(window.frame))

        if !window.isVisible || !window.isKeyWindow {
            window.makeKeyAndOrderFront(nil)
        }
        NSLog("Vyro/FS: entered instant fullscreen frame=%@ (saved=%@)",
              NSStringFromRect(window.frame),
              savedWindowedFrame.map { NSStringFromRect($0) } ?? "nil")
        revealControls()
    }

    private func exitInstantFullscreen(restoreWindowFrame: Bool) {
        NSLog("Vyro/FS: exitInstantFullscreen restore=%d", restoreWindowFrame ? 1 : 0)
        guard let window = playerWindow() else {
            isFullscreen = false
            appState.isPlayerFullscreen = false
            NSApp.presentationOptions = []
            return
        }

        isFullscreen = false
        appState.isPlayerFullscreen = false
        NSApp.presentationOptions = []
        setTrafficLights(hidden: false, on: window)

        if restoreWindowFrame {
            restoreWindowedFrameOrFit()
        }
        if !window.isVisible || !window.isKeyWindow {
            window.makeKeyAndOrderFront(nil)
        }
        NSLog("Vyro/FS: exited instant fullscreen frame=%@", NSStringFromRect(window.frame))
        revealControls()
    }

    private func restoreWindowedFrameOrFit() {
        guard !isFullscreen, let window = playerWindow(),
              let screen = window.screen ?? NSScreen.main else { return }

        if let saved = savedWindowedFrame,
           saved.width > 300,
           saved.height > 200,
           (saved.width < screen.frame.width - 10 || saved.height < screen.frame.height - 10),
           NSScreen.screens.contains(where: { $0.frame.intersects(saved) }) {
            let targetAspect = CGFloat(mpv.videoAspect > 0.2 ? mpv.videoAspect : (mpv.videoHeight > 0 ? Double(mpv.videoWidth) / Double(mpv.videoHeight) : 0))
            let contentSize = window.contentRect(forFrameRect: saved).size
            let videoH = max(1, contentSize.height - Self.titleBarHeight)
            let savedAspect = contentSize.width / videoH
            if targetAspect <= 0 || abs(savedAspect - targetAspect) / targetAspect < 0.04 {
                window.setFrame(saved, display: true, animate: false)
                return
            }
        }
        fitWindowToVideoAspectOnce()
    }

    private func toggleMiniPlayer() {
        guard let window = playerWindow() else { return }
        appState.isFloatingMiniPlayer.toggle()
        window.level = appState.isFloatingMiniPlayer ? .floating : .normal
        mpv.showOSD(appState.isFloatingMiniPlayer ? "Float on Top: On" : "Float on Top: Off")
    }

    private func syncFullscreenState() {
        if let window = playerWindow() {
            if window.styleMask.contains(.fullScreen) {
                window.toggleFullScreen(nil)
            }
            if mpv.videoHeight > 0 && mpv.videoWidth > 0 && !isFullscreen && !didFitCurrentVideo {
                didFitCurrentVideo = true
                fitWindowToVideoAspectOnce()
            }
        }
    }

    /// One-shot resize of the windowed player to match the video's exact aspect ratio.
    /// Intentionally does NOT lock `window.contentAspectRatio`, avoiding SwiftUI fullscreen-exit deadlocks.
    private func fitWindowToVideoAspectOnce() {
        guard !isFullscreen,
              mpv.videoWidth > 0,
              mpv.videoHeight > 0,
              let window = playerWindow(),
              !window.styleMask.contains(.fullScreen),
              let screen = window.screen ?? NSScreen.main else { return }

        let aspect: CGFloat
        if mpv.videoAspect > 0.2 {
            aspect = CGFloat(mpv.videoAspect)
        } else if mpv.videoWidth > 0 && mpv.videoHeight > 0 {
            aspect = CGFloat(mpv.videoWidth) / CGFloat(mpv.videoHeight)
        } else {
            return
        }

        let visible = screen.visibleFrame
        let maxW = visible.width * 0.86
        let maxH = max(240, visible.height * 0.86 - Self.titleBarHeight)

        var targetW: CGFloat
        var targetH: CGFloat
        if aspect < 0.85 {
            // Vertical video (e.g. 9:16): size by height first so it stays crisp and tall with no side bars.
            targetH = min(maxH, mpv.videoHeight > 0 ? max(CGFloat(mpv.videoHeight), 640) : 760)
            targetW = targetH * aspect
            if targetW < 360 {
                targetW = 360
                targetH = targetW / aspect
            }
        } else {
            targetW = mpv.videoWidth > 0 ? max(CGFloat(mpv.videoWidth), 820) : 1024
            targetH = targetW / aspect
        }

        if targetW > maxW {
            targetW = maxW
            targetH = targetW / aspect
        }
        if targetH > maxH {
            targetH = maxH
            targetW = targetH * aspect
        }

        let contentRect = NSRect(x: 0, y: 0, width: targetW.rounded(), height: (targetH + Self.titleBarHeight).rounded())
        let frameSize = window.frameRect(forContentRect: contentRect).size
        let newOrigin = NSPoint(
            x: visible.midX - frameSize.width / 2,
            y: visible.midY - frameSize.height / 2
        )

        window.setFrame(NSRect(origin: newOrigin, size: frameSize), display: true, animate: false)
    }
}

/// Isolates Inspector drag state using a fixed global coordinate space (prevents .local frame feedback stutter).
private struct DraggableInspectorHost: View {
    let glassSettings: GlassSettings
    let resetKey: String
    let maxScrollHeight: CGFloat

    @State private var offset: CGSize = .zero
    @GestureState private var dragDelta: CGSize = .zero

    var body: some View {
        let dragging = dragDelta != .zero
        PlayerInspectorPopover(
            maxScrollHeight: maxScrollHeight,
            onResetPosition: {
                withAnimation(glassSettings.animation(VyroTheme.standardSpring)) {
                    offset = .zero
                }
            }
        )
        .gesture(
            DragGesture(minimumDistance: 2, coordinateSpace: .global)
                .updating($dragDelta) { value, state, _ in
                    state = value.translation
                }
                .onEnded { value in
                    offset.width += value.translation.width
                    offset.height += value.translation.height
                }
        )
        .offset(
            x: offset.width + dragDelta.width,
            y: offset.height + dragDelta.height
        )
        .transaction { txn in
            if dragging {
                txn.animation = nil
            }
        }
        .onChange(of: resetKey) { _, _ in
            offset = .zero
        }
    }
}

/// Isolates OSC drag state using a fixed global coordinate space (prevents .local frame feedback stutter).
private struct DraggableOSCHost: View {
    @Binding var showInspector: Bool
    let isFullscreen: Bool
    let availableWidth: CGFloat
    let resetKey: String
    let onToggleFullscreen: () -> Void
    let onToggleMiniPlayer: () -> Void

    @State private var offset: CGSize = .zero
    @GestureState private var dragDelta: CGSize = .zero

    var body: some View {
        let dragging = dragDelta != .zero
        FloatingOSCView(
            showInspector: $showInspector,
            isFullscreen: isFullscreen,
            availableWidth: availableWidth,
            onToggleFullscreen: onToggleFullscreen,
            onToggleMiniPlayer: onToggleMiniPlayer
        )
        .simultaneousGesture(
            DragGesture(minimumDistance: 4, coordinateSpace: .global)
                .updating($dragDelta) { value, state, _ in
                    state = value.translation
                }
                .onEnded { value in
                    offset.width += value.translation.width
                    offset.height += value.translation.height
                }
        )
        .offset(
            x: offset.width + dragDelta.width,
            y: offset.height + dragDelta.height
        )
        .transaction { txn in
            if dragging {
                txn.animation = nil
            }
        }
        .onChange(of: resetKey) { _, _ in
            offset = .zero
        }
    }
}

/// Native titlebar drag strip so dragging anywhere on the top bar moves the window smoothly
/// and double-clicking zooms (standard macOS titlebar behavior).
private final class TitleBarDragNSView: NSView {
    private var preZoomFrame: NSRect?
    override var mouseDownCanMoveWindow: Bool { true }

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 {
            // Avoid calling animated performZoom() synchronously inside mouseDown (nested NSMoveHelper
            // runloop collides with DisplayLink/CAOpenGLLayer on macOS 27).
            guard let window else { return }
            let capturedWindow = window
            DispatchQueue.main.async { [weak self] in
                guard let self, let screen = capturedWindow.screen ?? NSScreen.main else { return }
                let visible = screen.visibleFrame
                let isZoomed = capturedWindow.frame.width >= visible.width - 8 &&
                               capturedWindow.frame.height >= visible.height - 8
                if isZoomed, let saved = self.preZoomFrame {
                    self.preZoomFrame = nil
                    capturedWindow.setFrame(saved, display: true, animate: false)
                } else {
                    if !isZoomed {
                        self.preZoomFrame = capturedWindow.frame
                    }
                    capturedWindow.setFrame(visible, display: true, animate: false)
                }
            }
            return
        }
        window?.performDrag(with: event)
    }
}

private struct TitleBarDragArea: NSViewRepresentable {
    func makeNSView(context: Context) -> TitleBarDragNSView {
        TitleBarDragNSView()
    }

    func updateNSView(_ nsView: TitleBarDragNSView, context: Context) {}
}
