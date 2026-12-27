import AppKit
import VyroAmbientRenderer
import VyroDesignSystem
import VyroMPVCore
import SwiftUI

struct PlayerWindowView: View {
    @EnvironmentObject private var appState: AppState
    @EnvironmentObject private var mpv: MPVEngine
    @EnvironmentObject private var glassSettings: GlassSettings
    @EnvironmentObject private var ambientSettings: AmbientSettings

    @State private var showControls = true
    @State private var showInspector = false
    @State private var hideWorkItem: DispatchWorkItem?
    @State private var isFullscreen = false
    @State private var savedWindowedFrame: NSRect?
    @State private var keyMonitor: Any?
    @State private var mouseMonitor: Any?
    @State private var lastRevealTime: TimeInterval = 0
    @State private var oscOffset: CGSize = .zero
    @State private var didFitCurrentVideo = false
    @GestureState private var oscDragDelta: CGSize = .zero

    var body: some View {
        ZStack {
            // 3. Top header bar (back button, title, ambient quick indicator)
            if showControls {
                VStack {
                    HStack(spacing: 12) {
                        Button {
                            appState.closePlayer()
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: "chevron.left")
                                Text("Home")
                            }
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 7)
                            .contentShape(Rectangle())
                            .vyroGlass(glassSettings, cornerRadius: 16, tintOpacity: 0.35)
                        }
                        .buttonStyle(.plain)

                        Text(mpv.mediaTitle)
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                            .shadow(color: .black.opacity(0.65), radius: 6)

                        Spacer()

                        // Quick Ambient Mode pill switcher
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
                            HStack(spacing: 6) {
                                Image(systemName: "sparkles")
                                Text(ambientSettings.mode.rawValue)
                            }
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(ambientSettings.mode == .off ? .white.opacity(0.75) : VyroTheme.accent)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 7)
                            .contentShape(Rectangle())
                            .vyroGlass(glassSettings, cornerRadius: 16, tintOpacity: 0.35)
                        }
                        .menuStyle(.borderlessButton)
                        .fixedSize()
                    }
                    .padding(.horizontal, 24)
                    .padding(.top, 20)

                    Spacer()
                }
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
                        Spacer()
                        PlayerInspectorPopover()
                            .padding(.trailing, 28)
                            .padding(.bottom, 126)
                    }
                }
                .transition(.opacity.combined(with: .scale(scale: 0.96, anchor: .bottomTrailing)))
                .zIndex(20)
            }

            // 7. Bottom Floating DRAGGABLE Liquid Glass Pill OSC matching reference screenshot
            if showControls {
                VStack {
                    Spacer()
                    FloatingOSCView(
                        showInspector: $showInspector,
                        isFullscreen: isFullscreen,
                        onToggleFullscreen: toggleFullscreen,
                        onToggleMiniPlayer: toggleMiniPlayer
                    )
                    .offset(
                        x: oscOffset.width + oscDragDelta.width,
                        y: oscOffset.height + oscDragDelta.height
                    )
                    .simultaneousGesture(
                        DragGesture(minimumDistance: 10)
                            .updating($oscDragDelta) { value, state, _ in
                                state = value.translation
                            }
                            .onEnded { value in
                                oscOffset.width += value.translation.width
                                oscOffset.height += value.translation.height
                            }
                    )
                    .padding(.horizontal, 28)
                    .padding(.bottom, 26)
                }
                .zIndex(25)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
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
            .ignoresSafeArea()
        }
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
            // Fit window ONCE per video load when windowed — never lock contentAspectRatio.
            if newHeight > 0 && !isFullscreen && !didFitCurrentVideo {
                didFitCurrentVideo = true
                DispatchQueue.main.async {
                    fitWindowToVideoAspectOnce()
                }
            }
        }
        .onChange(of: mpv.currentPath) { _, _ in
            didFitCurrentVideo = false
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
            hideWorkItem?.cancel()
            NSCursor.unhide()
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
                } else if isFullscreen || (playerWindow()?.styleMask.contains(.fullScreen) == true) {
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
        let now = Date.timeIntervalSinceReferenceDate
        if showControls && (now - lastRevealTime) < 0.15 {
            return
        }
        lastRevealTime = now
        if !showControls {
            showControls = true
        }
        NSCursor.unhide()
        hideWorkItem?.cancel()
        guard !showInspector else { return }
        let work = DispatchWorkItem {
            if !mpv.isPaused && !showInspector {
                showControls = false
                NSCursor.setHiddenUntilMouseMoves(true)
            }
        }
        hideWorkItem = work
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

    private func toggleFullscreen() {
        let w = playerWindow()
        let inNativeFS = w?.styleMask.contains(.fullScreen) ?? false
        NSLog("Vyro/FS: toggleFullscreen isFullscreen=%d inNativeFS=%d window=%@",
              isFullscreen ? 1 : 0,
              inNativeFS ? 1 : 0,
              w.map { NSStringFromRect($0.frame) } ?? "nil")

        if let w, inNativeFS {
            // Safety escape hatch if window somehow entered native macOS fullscreen.
            w.toggleFullScreen(nil)
            return
        }

        if isFullscreen {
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
        if window.frame.width < screen.frame.width - 10 || window.frame.height < screen.frame.height - 10 {
            savedWindowedFrame = window.frame
        }
        window.collectionBehavior.remove(.fullScreenPrimary)
        window.collectionBehavior.insert(.fullScreenNone)
        setTrafficLights(hidden: true, on: window)
        NSApp.presentationOptions = [.autoHideMenuBar, .autoHideDock]

        let targetFrame = screen.frame
        window.setFrame(targetFrame, display: true, animate: false)
        window.makeKeyAndOrderFront(nil)

        isFullscreen = true
        appState.isPlayerFullscreen = true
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

        NSApp.presentationOptions = []
        setTrafficLights(hidden: false, on: window)
        isFullscreen = false
        appState.isPlayerFullscreen = false

        if restoreWindowFrame {
            restoreWindowedFrameOrFit()
        }
        window.makeKeyAndOrderFront(nil)
        NSLog("Vyro/FS: exited instant fullscreen frame=%@", NSStringFromRect(window.frame))
        revealControls()
    }

    private func restoreWindowedFrameOrFit() {
        guard !isFullscreen, let window = playerWindow(),
              let screen = window.screen ?? NSScreen.main else { return }

        if let saved = savedWindowedFrame,
           saved.width > 300,
           saved.height > 200,
           (saved.width < screen.frame.width - 10 || saved.height < screen.frame.height - 10) {
            let targetAspect = CGFloat(mpv.videoAspect > 0.2 ? mpv.videoAspect : (mpv.videoHeight > 0 ? Double(mpv.videoWidth) / Double(mpv.videoHeight) : 0))
            let contentSize = window.contentRect(forFrameRect: saved).size
            let savedAspect = contentSize.height > 0 ? contentSize.width / contentSize.height : 0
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
            if mpv.videoHeight > 0 && !isFullscreen && !didFitCurrentVideo {
                didFitCurrentVideo = true
                fitWindowToVideoAspectOnce()
            }
        }
    }

    /// One-shot resize of the windowed player to match the video's exact aspect ratio.
    /// Intentionally does NOT lock `window.contentAspectRatio`, avoiding SwiftUI fullscreen-exit deadlocks.
    private func fitWindowToVideoAspectOnce() {
        guard !isFullscreen,
              let window = NSApp.windows.first(where: { $0.canBecomeMain }) ?? NSApp.keyWindow,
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
        let maxH = visible.height * 0.86

        var targetW: CGFloat = mpv.videoWidth > 0 ? max(CGFloat(mpv.videoWidth), 820) : 1024
        var targetH: CGFloat = targetW / aspect

        if targetW > maxW {
            targetW = maxW
            targetH = targetW / aspect
        }
        if targetH > maxH {
            targetH = maxH
            targetW = targetH * aspect
        }

        let contentRect = NSRect(x: 0, y: 0, width: targetW.rounded(), height: targetH.rounded())
        let frameSize = window.frameRect(forContentRect: contentRect).size
        let newOrigin = NSPoint(
            x: visible.midX - frameSize.width / 2,
            y: visible.midY - frameSize.height / 2
        )

        window.setFrame(NSRect(origin: newOrigin, size: frameSize), display: true, animate: false)
    }
}
