import AppKit
import VyroAmbientRenderer
import VyroDesignSystem
import VyroMediaLibrary
import VyroMPVCore
import SwiftUI

private final class RevealController {
    var hideWorkItem: DispatchWorkItem?
    var lastRevealTime: TimeInterval = 0
}

private final class SpaceHoldController {
    var isDown = false
    var didBoost = false
    var wasPausedBeforeHold = false
    var holdWorkItem: DispatchWorkItem?
}

/// Intercepts the macOS titlebar green button while the player is active so clicking it uses
/// Vyro's instant fullscreen instead of native Space fullscreen (which deadlocks WindowGroup +
/// CAOpenGLLayer on exit in macOS 27). Restores original target/action when returning Home.
@MainActor
private final class ZoomButtonInterceptor: NSObject {
    private weak var button: NSButton?
    private weak var originalTarget: AnyObject?
    private var originalAction: Selector?
    private var onClick: (() -> Void)?

    func attach(to window: NSWindow, onClick: @escaping () -> Void) {
        self.onClick = onClick
        guard let zoom = window.standardWindowButton(.zoomButton) else { return }
        if button !== zoom {
            detach()
            button = zoom
            originalTarget = zoom.target
            originalAction = zoom.action
        }
        zoom.target = self
        zoom.action = #selector(handleClick(_:))
    }

    func detach() {
        if let button {
            button.target = originalTarget
            button.action = originalAction
        }
        button = nil
        originalTarget = nil
        originalAction = nil
        onClick = nil
    }

    @objc private func handleClick(_ sender: Any?) {
        onClick?()
    }
}

struct PlayerWindowView: View {
    @EnvironmentObject private var appState: AppState
    @EnvironmentObject private var mpv: MPVEngine
    @EnvironmentObject private var glassSettings: GlassSettings
    @EnvironmentObject private var ambientSettings: AmbientSettings

    @State private var showControls = true
    @State private var showInspector = false
    @State private var showQueue = false
    @State private var oscGearMidX: CGFloat = 0
    @State private var oscPillTopY: CGFloat = 0
    @State private var revealController = RevealController()
    @State private var spaceHold = SpaceHoldController()
    @State private var zoomInterceptor = ZoomButtonInterceptor()
    @State private var frameAnimator = WindowFrameAnimator()
    @State private var ambientRefreshToken: Int = 0
    @State private var isFullscreen = false
    @State private var isAnimatingFullscreen = false
    @State private var savedWindowedFrame: NSRect?
    @State private var preFillFrame: NSRect?
    @State private var keyMonitor: Any?
    @State private var keyUpMonitor: Any?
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
        .animation(glassSettings.animation(VyroTheme.snappySpring), value: showInspector)
        .animation(glassSettings.animation(VyroTheme.snappySpring), value: showQueue)
        .animation(glassSettings.animation(VyroTheme.gentleFade), value: mpv.osdMessage)
        .animation(glassSettings.animation(VyroTheme.snappySpring), value: appState.pendingResumePrompt?.id)
        .onAppear {
            configureWindowForInstantFullscreen()
            syncFullscreenState()
            revealControls()
            installKeyboardMonitor()
            installMouseMonitor()
            if !mpv.currentPath.isEmpty && !mpv.currentPath.contains("://") {
                TimelinePreviewService.shared.prepareStoryboard(for: mpv.currentPath)
            }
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
        // NOTE: Do NOT mutate NSApp.presentationOptions inside didResignActive/didBecomeActive.
        // macOS automatically switches presentation options per active app; changing it during
        // deactivation fights focus transfer on multi-display setups and bounces focus back to Vyro.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in
            releaseSpaceHoldIfNeeded()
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
        .onChange(of: mpv.currentPath) { _, newPath in
            didFitCurrentVideo = false
            savedWindowedFrame = nil
            showInspector = false
            showQueue = false
            if !newPath.isEmpty && !newPath.contains("://") {
                TimelinePreviewService.shared.prepareStoryboard(for: newPath)
            }
        }
        .onChange(of: showInspector) { _, isOpen in
            if !isOpen { revealControls() }
        }
        .onChange(of: showQueue) { _, isOpen in
            if !isOpen { revealControls() }
        }
        .onDisappear {
            frameAnimator.cancel()
            isAnimatingFullscreen = false
            appState.ambientRenderer.isAnimatingResize = false
            if isFullscreen {
                exitInstantFullscreen(restoreWindowFrame: true, animated: false)
            }
            zoomInterceptor.detach()
            if let window = playerWindow() {
                window.collectionBehavior.remove(.fullScreenNone)
                setTrafficLights(hidden: false, on: window)
                VyroWindowChrome.applyTransparentTitlebar(to: window, isFullscreen: false)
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

            Spacer(minLength: 0)
        }
        .padding(.leading, 78)
        .padding(.trailing, 14)
        .frame(height: Self.titleBarHeight)
        .frame(maxWidth: .infinity)
        .background {
            ZStack {
                Color(red: 0.16, green: 0.16, blue: 0.17)
                TitleBarDragArea(onDoubleClick: toggleWindowedFill)
            }
        }
        .overlay(alignment: .bottom) {
            Rectangle().fill(Color.white.opacity(0.08)).frame(height: 1)
        }
    }

    private var fullscreenNotchInset: CGFloat {
        isFullscreen ? (playerWindow()?.screen?.safeAreaInsets.top ?? 0) : 0
    }

    private var videoPlayerArea: some View {
        GeometryReader { geo in
            let isCompact = geo.size.width < 620
            let notchInset = fullscreenNotchInset
            ZStack {
                // Keep the MacBook notch strip pure black in fullscreen (like Infuse) so ambient
                // glow never wraps around the notch while the menu bar still auto-hides until hover.
                if notchInset > 0 {
                    VStack(spacing: 0) {
                        Color.black
                            .frame(height: notchInset)
                        Spacer(minLength: 0)
                    }
                    .ignoresSafeArea(.container, edges: .top)
                    .allowsHitTesting(false)
                    .zIndex(40)
                }

                // Floating top overlay controls on the video (kept mounted with compositingGroup so
                // every button and the glass pill fade/slide together in one single smooth pass)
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

                        if isFullscreen {
                            Text(displayFilename)
                                .font(.system(size: isCompact ? 12.5 : 14, weight: .semibold))
                                .foregroundStyle(.white)
                                .lineLimit(1)
                                .truncationMode(.middle)
                                .layoutPriority(-1)
                                .shadow(color: .black.opacity(0.65), radius: 6)
                        }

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
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(ambientSettings.mode == .off ? .white.opacity(0.8) : VyroTheme.accent)
                        }
                        .menuStyle(.borderlessButton)
                        .menuIndicator(.visible)
                        .fixedSize()
                        .padding(.horizontal, isCompact ? 10 : 12)
                        .padding(.vertical, 7)
                        .contentShape(Rectangle())
                        .vyroGlass(glassSettings, cornerRadius: 16, tintOpacity: 0.35)
                    }
                    .padding(.horizontal, isCompact ? 12 : 24)
                    .padding(.top, isFullscreen ? max(20, notchInset + 8) : 14)

                    Spacer()
                }
                .frame(width: geo.size.width)
                .compositingGroup()
                .opacity(showControls ? 1 : 0)
                .offset(y: showControls ? 0 : -10)
                .allowsHitTesting(showControls)
                .zIndex(10)

            // 4. Center OSD toast (Speed, Delay, Snapshot, Bookmark, Loop)
            if let message = mpv.osdMessage {
                VStack {
                    Spacer().frame(height: appState.pendingResumePrompt != nil ? 128 : 82)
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

            // 4b. Compact Restart / Continue prompt (video plays from start in background; timeout dismisses without seeking)
            if let prompt = appState.pendingResumePrompt, prompt.mediaPath == mpv.currentPath {
                VStack {
                    Spacer().frame(height: isFullscreen ? max(68, notchInset + 56) : 64)
                    HStack(spacing: isCompact ? 10 : 14) {
                        HStack(spacing: 7) {
                            Image(systemName: "clock.arrow.circlepath")
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(VyroTheme.accent)
                            Text("Resume from \(MPVEngine.formatTime(prompt.resumePosition))?")
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(.white)
                                .lineLimit(1)
                        }

                        HStack(spacing: 8) {
                            Button {
                                appState.resolveResumePrompt(continuePlayback: false)
                            } label: {
                                HStack(spacing: 5) {
                                    Image(systemName: "arrow.counterclockwise")
                                        .font(.system(size: 11, weight: .semibold))
                                    Text("Restart (\(prompt.secondsRemaining)s)")
                                        .font(.system(size: 12.5, weight: .semibold).monospacedDigit())
                                }
                                .foregroundStyle(.white)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 6)
                                .background(Capsule().fill(Color.white.opacity(0.14)))
                                .contentShape(Capsule())
                            }
                            .buttonStyle(.plain)
                            .fixedSize()

                            Button {
                                appState.resolveResumePrompt(continuePlayback: true)
                            } label: {
                                HStack(spacing: 5) {
                                    Image(systemName: "play.fill")
                                        .font(.system(size: 10.5, weight: .bold))
                                    Text("Continue")
                                        .font(.system(size: 12.5, weight: .semibold))
                                }
                                .foregroundStyle(.white)
                                .padding(.horizontal, 13)
                                .padding(.vertical, 6)
                                .background(Capsule().fill(VyroTheme.accent))
                                .contentShape(Capsule())
                            }
                            .buttonStyle(.plain)
                            .fixedSize()
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 9)
                    .vyroGlass(glassSettings, cornerRadius: 20, tintOpacity: 0.62)
                    Spacer()
                }
                .transition(.move(edge: .top).combined(with: .opacity))
                .zIndex(30)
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

            // 6. Click-outside dismiss scrim + Floating Inspector Popover (anchored directly above the gear icon)
            if showInspector {
                let popoverWidth: CGFloat = 400
                let fallbackGearX = min(geo.size.width - 60, (geo.size.width + min(790, geo.size.width - 56)) * 0.5 - 125)
                let anchorX = oscGearMidX > 0 ? oscGearMidX : fallbackGearX
                let clampedLeading = min(
                    max(12, anchorX - popoverWidth * 0.5),
                    max(12, geo.size.width - popoverWidth - 12)
                )
                let bottomGap: CGFloat = oscPillTopY > 0
                    ? max(16, geo.size.height - oscPillTopY + 14)
                    : (isCompact ? 162 : 138)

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
                    HStack(spacing: 0) {
                        if isCompact {
                            Spacer(minLength: 0)
                        }
                        DraggableInspectorHost(
                            glassSettings: glassSettings,
                            resetKey: mpv.currentPath,
                            maxScrollHeight: max(180, min(330, geo.size.height - bottomGap - 140))
                        )
                        .padding(.leading, isCompact ? 0 : clampedLeading)
                        .padding(.bottom, bottomGap)
                        Spacer(minLength: 0)
                    }
                }
                .transition(.opacity.combined(with: .scale(scale: 0.96, anchor: .bottom)))
                .zIndex(20)
            }

            // 6b. Series-only Episode Queue Popover (hidden completely for movies)
            if showQueue, let seriesQueue = appState.activeSeriesQueue {
                Color.black.opacity(0.001)
                    .ignoresSafeArea()
                    .contentShape(Rectangle())
                    .onTapGesture {
                        withAnimation(glassSettings.animation(VyroTheme.snappySpring)) {
                            showQueue = false
                        }
                    }

                VStack {
                    Spacer()
                    HStack {
                        if !isCompact {
                            Spacer()
                        }
                        SeriesQueuePopover(
                            entry: seriesQueue.entry,
                            seriesTitle: seriesQueue.seriesTitle,
                            episodes: seriesQueue.episodes,
                            maxHeight: max(180, min(360, geo.size.height - (isCompact ? 290 : 250))),
                            onSelectEpisode: { ep in
                                showQueue = false
                                appState.playSeriesEpisode(ep, from: seriesQueue.episodes)
                            },
                            onOpenSeriesDetails: {
                                showQueue = false
                                let entryToOpen = seriesQueue.entry
                                appState.closePlayer()
                                appState.openDetail(entryToOpen)
                            }
                        )
                        .padding(.horizontal, isCompact ? 10 : 0)
                        .padding(.trailing, isCompact ? 0 : 28)
                        .padding(.bottom, isCompact ? 162 : 138)
                    }
                }
                .transition(.opacity.combined(with: .scale(scale: 0.96, anchor: .bottomTrailing)))
                .zIndex(21)
            }

            // 7. Bottom Floating DRAGGABLE Liquid Glass Pill OSC (kept mounted + compositingGroup
            // so Play/Pause, Fullscreen, and every control fade/slide in exact lockstep)
            VStack {
                Spacer()
                DraggableOSCHost(
                    showInspector: $showInspector,
                    showQueue: $showQueue,
                    isFullscreen: isFullscreen,
                    availableWidth: geo.size.width,
                    hasSeriesQueue: appState.activeSeriesQueue != nil,
                    resetKey: mpv.currentPath,
                    onToggleFullscreen: toggleFullscreen,
                    onToggleMiniPlayer: toggleMiniPlayer
                )
                .padding(.horizontal, isCompact ? 10 : 28)
                .padding(.bottom, isCompact ? 14 : 26)
            }
            .frame(width: geo.size.width)
            .compositingGroup()
            .opacity(showControls ? 1 : 0)
            .offset(y: showControls ? 0 : 12)
            .allowsHitTesting(showControls)
            .zIndex(25)
            }
            .coordinateSpace(name: "vyro.player.area")
            .onPreferenceChange(OSCGearMidXKey.self) { value in
                if value > 0 && abs(value - oscGearMidX) > 0.5 {
                    oscGearMidX = value
                }
            }
            .onPreferenceChange(OSCPillTopYKey.self) { value in
                if value > 0 && abs(value - oscPillTopY) > 0.5 {
                    oscPillTopY = value
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
        }
        .background {
            // Place GPU video & Ambient Metal backdrop strictly behind all SwiftUI controls
            // so CAOpenGLLayer never intercepts clicks in windowed or fullscreen mode.
            ZStack {
                Color.black

                Group {
                    AmbientBackdropView(
                        renderer: appState.ambientRenderer,
                        parameters: ambientSettings.effectiveParameters,
                        isEnabled: ambientSettings.isActive(isFullscreen: isFullscreen),
                        isAnimatingResize: isAnimatingFullscreen
                    )
                    .allowsHitTesting(false)

                    MPVVideoLayerView(
                        engine: mpv,
                        ambientRenderer: appState.ambientRenderer,
                        isTransitioningFullScreen: false,
                        isAnimatingFrame: isAnimatingFullscreen,
                        isAmbientEnabled: ambientSettings.isActive(isFullscreen: isFullscreen),
                        refreshToken: ambientRefreshToken,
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
                .padding(.top, fullscreenNotchInset)
            }
            .ignoresSafeArea(.container, edges: isFullscreen ? .all : [.bottom, .horizontal])
        }
    }

    private func releaseSpaceHoldIfNeeded() {
        spaceHold.holdWorkItem?.cancel()
        spaceHold.holdWorkItem = nil
        let wasBoost = spaceHold.didBoost
        let restorePause = spaceHold.wasPausedBeforeHold
        spaceHold.isDown = false
        spaceHold.didBoost = false
        spaceHold.wasPausedBeforeHold = false
        if wasBoost {
            mpv.endTemporarySpeedBoost()
            if restorePause {
                mpv.setPaused(true)
            }
        }
    }

    private func installKeyboardMonitor() {
        removeKeyboardMonitor()
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            // Never hijack shortcuts while Settings or a sheet is focused (prevents F from
            // hiding traffic lights or fullscreening the Settings window!).
            if let win = event.window,
               win.isSheet || win.identifier?.rawValue == "com_apple_SwiftUI_Settings_window" {
                return event
            }
            // Ignore when user is typing inside a text field or editor.
            if let responder = NSApp.keyWindow?.firstResponder,
               responder is NSTextView || responder is NSTextField {
                return event
            }

            let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])

            // Space bar: tap = Play/Pause, hold (>= 0.22s) = temporary 2x speed boost.
            if event.keyCode == 49 && flags.isEmpty {
                if event.isARepeat {
                    if spaceHold.isDown && !spaceHold.didBoost {
                        spaceHold.holdWorkItem?.cancel()
                        spaceHold.holdWorkItem = nil
                        spaceHold.didBoost = true
                        if spaceHold.wasPausedBeforeHold {
                            mpv.setPaused(false)
                        }
                        mpv.beginTemporarySpeedBoost(boostSpeed: 2.0)
                        revealControls()
                    }
                    return nil
                }
                if !spaceHold.isDown {
                    spaceHold.isDown = true
                    spaceHold.didBoost = false
                    spaceHold.wasPausedBeforeHold = mpv.isPaused
                    let work = DispatchWorkItem {
                        if spaceHold.isDown && !spaceHold.didBoost {
                            spaceHold.didBoost = true
                            if spaceHold.wasPausedBeforeHold {
                                mpv.setPaused(false)
                            }
                            mpv.beginTemporarySpeedBoost(boostSpeed: 2.0)
                            revealControls()
                        }
                    }
                    spaceHold.holdWorkItem = work
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.22, execute: work)
                }
                return nil
            }

            // Fullscreen: Command + F or Control + Command + F
            if (flags == [.command] || flags == [.command, .control]) && event.keyCode == 3 {
                toggleFullscreen()
                return nil
            }

            // Settings / Inspector popover: Command + S (Option + Command + S stays Snapshot)
            if flags == [.command] && event.keyCode == 1 {
                withAnimation(glassSettings.animation(VyroTheme.snappySpring)) {
                    showQueue = false
                    showInspector.toggle()
                }
                revealControls()
                return nil
            }

            // Shuffle / Random: Command + Z
            if flags == [.command] && event.keyCode == 6 {
                appState.toggleShuffle()
                revealControls()
                return nil
            }

            // Arrow keys (handles VLC jumps & next/previous track with Command/Control/Option/Shift)
            if event.keyCode == 123 || event.keyCode == 124 {
                let isRight = event.keyCode == 124
                let dir: Double = isRight ? 1 : -1

                if flags == [.command] {
                    if isRight {
                        appState.playNext()
                    } else {
                        appState.playPrevious()
                    }
                    revealControls()
                    return nil
                } else if flags == [.command, .option, .shift] {
                    // Long jump (5m)
                    mpv.seek(by: dir * 300, exact: false)
                    revealControls()
                    return nil
                } else if flags == [.command, .shift] {
                    // Medium jump (1m)
                    mpv.seek(by: dir * 60, exact: false)
                    revealControls()
                    return nil
                } else if flags == [.command, .control] {
                    // Very short jump (3s)
                    mpv.seek(by: dir * 3, exact: false)
                    revealControls()
                    return nil
                } else if flags == [.option] {
                    // Secondary seek (30s)
                    mpv.seek(by: dir * 30, exact: false)
                    revealControls()
                    return nil
                } else if flags == [.shift] {
                    // Fine exact seek (1s)
                    mpv.seek(by: dir * 1, exact: true)
                    revealControls()
                    return nil
                } else if flags.isEmpty {
                    // VLC short jump (10s)
                    mpv.seek(by: dir * 10, exact: false)
                    revealControls()
                    return nil
                }
            }

            // Let other Cmd-modified shortcuts flow to the menu bar (Cmd+O, Cmd+U, Cmd+B, Cmd+Opt+S, Cmd+Shift+R, etc.).
            if flags.contains(.command) {
                return event
            }

            // Control-modified VLC shortcuts (keyCode-based so ASCII control chars like Ctrl+M -> '\r' never miss).
            if flags == [.control] {
                switch event.keyCode {
                case 46: // Ctrl + M — Open disc menu
                    mpv.showOSD("Disc menu not supported")
                    return nil
                case 2: // Ctrl + D — Next chapter
                    mpv.nextChapter()
                    revealControls()
                    return nil
                case 32: // Ctrl + U — Previous chapter
                    mpv.previousChapter()
                    revealControls()
                    return nil
                case 45: // Ctrl + N — Next title
                    appState.playNext()
                    revealControls()
                    return nil
                case 35: // Ctrl + P — Previous title
                    appState.playPrevious()
                    revealControls()
                    return nil
                default:
                    return event
                }
            }

            // Volume & Escape
            switch event.keyCode {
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
                if showQueue {
                    withAnimation(glassSettings.animation(VyroTheme.snappySpring)) {
                        showQueue = false
                    }
                    return nil
                } else if showInspector {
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
                } else {
                    appState.closePlayer()
                    return nil
                }
            case 69: // Numpad +
                mpv.setSpeed(mpv.speed + 0.1)
                revealControls()
                return nil
            case 78: // Numpad -
                mpv.setSpeed(mpv.speed - 0.1)
                revealControls()
                return nil
            case 81: // Numpad =
                mpv.setSpeed(1.0)
                revealControls()
                return nil
            default:
                break
            }

            // Shift-modified single-key VLC shortcuts.
            if flags == [.shift] {
                if event.keyCode == 24 { // Shift + '=' => '+' (Faster)
                    mpv.setSpeed(mpv.speed + 0.1)
                    revealControls()
                    return nil
                }
                switch event.keyCode {
                case 1: // Shift + S — Toggle subtitles on/off
                    mpv.toggleSubtitles()
                    revealControls()
                    return nil
                case 37: // Shift + L — Loop / Repeat
                    mpv.cycleRepeatMode()
                    revealControls()
                    return nil
                default:
                    break
                }
            }

            // Unmodified single-key shortcuts.
            guard flags.isEmpty else { return event }
            switch event.keyCode {
            case 46: // M — Mute / Unmute
                mpv.toggleMute()
                revealControls()
                return nil
            case 3: // F — Toggle fullscreen (kept alongside Cmd+F)
                toggleFullscreen()
                return nil
            case 14: // E — Next frame
                mpv.frameStepForward()
                return nil
            case 34: // I — Show time / position
                mpv.showPositionOSD()
                revealControls()
                return nil
            case 37: // L — Cycle audio track
                mpv.cycleAudioTrack()
                revealControls()
                return nil
            case 1: // S — Cycle subtitle track
                mpv.cycleSubtitleTrack()
                revealControls()
                return nil
            case 38: // J — Subtitle delay up (+50 ms)
                mpv.adjustSubtitleDelay(by: 0.05)
                return nil
            case 4: // H — Subtitle delay down (-50 ms)
                mpv.adjustSubtitleDelay(by: -0.05)
                return nil
            case 0: // A — Cycle aspect ratio
                mpv.cycleAspectRatio()
                revealControls()
                return nil
            case 8: // C — Cycle cropping ratio
                mpv.cycleCropRatio()
                revealControls()
                return nil
            case 2: // D — Toggle deinterlacing
                mpv.toggleDeinterlace()
                revealControls()
                return nil
            case 6: // Z — Change zoom mode
                mpv.cycleZoomMode()
                revealControls()
                return nil
            case 24: // '=' — Reset playback speed (1.0x)
                mpv.setSpeed(1.0)
                revealControls()
                return nil
            case 27: // '-' — Slow down (-0.1x)
                mpv.setSpeed(mpv.speed - 0.1)
                revealControls()
                return nil
            default:
                break
            }

            guard let chars = event.charactersIgnoringModifiers?.lowercased() else { return event }
            switch chars {
            case "[":
                mpv.setSpeed(mpv.speed - 0.1)
                revealControls()
                return nil
            case "]":
                mpv.setSpeed(mpv.speed + 0.1)
                revealControls()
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

        keyUpMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyUp) { event in
            guard event.keyCode == 49, spaceHold.isDown else { return event }
            spaceHold.holdWorkItem?.cancel()
            spaceHold.holdWorkItem = nil
            let wasBoost = spaceHold.didBoost
            let restorePause = spaceHold.wasPausedBeforeHold
            spaceHold.isDown = false
            spaceHold.didBoost = false
            spaceHold.wasPausedBeforeHold = false

            if wasBoost {
                mpv.endTemporarySpeedBoost()
                if restorePause {
                    mpv.setPaused(true)
                }
            } else {
                mpv.togglePlayPause()
                revealControls()
            }
            return nil
        }
    }

    private func removeKeyboardMonitor() {
        releaseSpaceHoldIfNeeded()
        if let monitor = keyMonitor {
            NSEvent.removeMonitor(monitor)
            keyMonitor = nil
        }
        if let monitor = keyUpMonitor {
            NSEvent.removeMonitor(monitor)
            keyUpMonitor = nil
        }
    }

    private func installMouseMonitor() {
        removeMouseMonitor()
        mouseMonitor = NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged, .leftMouseDown]) { event in
            if event.type == .leftMouseDown {
                if event.clickCount == 2,
                   !isFullscreen,
                   let window = event.window,
                   window === playerWindow() {
                    let p = event.locationInWindow
                    if p.y >= window.frame.height - Self.titleBarHeight && p.x >= 76 {
                        DispatchQueue.main.async {
                            toggleWindowedFill()
                        }
                        return nil
                    }
                }
                return event
            }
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
        // Never mutate SwiftUI state or recreate timers while dragging/interacting with Settings or Queue.
        if showControls && (showInspector || showQueue) {
            return
        }
        let now = Date.timeIntervalSinceReferenceDate
        if showControls && (now - revealController.lastRevealTime) < 0.15 {
            return
        }
        revealController.lastRevealTime = now
        if !showControls {
            withAnimation(glassSettings.animation(.easeOut(duration: 0.22))) {
                showControls = true
            }
        }
        NSCursor.unhide()
        revealController.hideWorkItem?.cancel()
        guard !showInspector && !showQueue else { return }
        let work = DispatchWorkItem {
            if !showInspector && !showQueue {
                withAnimation(glassSettings.animation(.easeInOut(duration: 0.45))) {
                    showControls = false
                }
                if NSApp.isActive {
                    NSCursor.setHiddenUntilMouseMoves(true)
                }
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
            VyroWindowChrome.applyTransparentTitlebar(to: window, isFullscreen: self.isFullscreen)
            window.collectionBehavior.remove(.fullScreenPrimary)
            window.collectionBehavior.insert(.fullScreenNone)
            self.zoomInterceptor.attach(to: window) {
                self.toggleFullscreen()
            }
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
        if let main = (NSApp.delegate as? VyroAppDelegate)?.mainWindow {
            return main
        }
        return NSApp.windows.first(where: {
            $0.canBecomeMain && $0.identifier?.rawValue != "com_apple_SwiftUI_Settings_window"
        })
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
        // Only treat full screen.frame coverage as fullscreen (not visibleFrame Fill mode).
        return fw >= sw - 8 && fh >= sh - 4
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

        window.collectionBehavior.remove(.fullScreenPrimary)
        window.collectionBehavior.insert(.fullScreenNone)
        setTrafficLights(hidden: true, on: window)
        // Allow fullscreen frame to extend over the menu bar / notch strip without
        // mutating styleMask (removing .titled breaks key/OSC state on macOS 27).
        (window as? VyroWindow)?.allowUnconstrainedFrame = true
        VyroWindowChrome.applyTransparentTitlebar(to: window, isFullscreen: true)
        DispatchQueue.main.async {
            if self.isFullscreen {
                VyroWindowChrome.applyTransparentTitlebar(to: window, isFullscreen: true)
            }
        }

        // Pause redundant Ambient Metal & GL PBO readbacks while morphing so every vsync is pure glide.
        isAnimatingFullscreen = true
        appState.ambientRenderer.isAnimatingResize = true

        // Commit state cleanly without SwiftUI animating layout constraints mid-window-resize.
        isFullscreen = true
        appState.isPlayerFullscreen = true
        NSApp.presentationOptions = [.autoHideMenuBar, .autoHideDock]

        frameAnimator.animate(window: window, to: targetFrame, duration: 0.30) {
            self.isAnimatingFullscreen = false
            self.appState.ambientRenderer.isAnimatingResize = false
            window.setFrame(targetFrame, display: true, animate: false)
            if NSApp.isActive && (!window.isVisible || !window.isKeyWindow) {
                window.makeKeyAndOrderFront(nil)
            }
            VyroWindowChrome.applyTransparentTitlebar(to: window, isFullscreen: true)
            self.ambientRefreshToken &+= 1
            self.revealControls()
            NSLog("Vyro/FS: entered animated fullscreen frame=%@ (saved=%@)",
                  NSStringFromRect(window.frame),
                  self.savedWindowedFrame.map { NSStringFromRect($0) } ?? "nil")
        }
    }

    private func exitInstantFullscreen(restoreWindowFrame: Bool, animated: Bool = true) {
        guard let window = playerWindow() else {
            frameAnimator.cancel()
            isAnimatingFullscreen = false
            appState.ambientRenderer.isAnimatingResize = false
            isFullscreen = false
            appState.isPlayerFullscreen = false
            NSApp.presentationOptions = []
            return
        }

        isAnimatingFullscreen = animated
        appState.ambientRenderer.isAnimatingResize = animated
        isFullscreen = false
        appState.isPlayerFullscreen = false

        let finish = {
            self.isAnimatingFullscreen = false
            self.appState.ambientRenderer.isAnimatingResize = false
            NSApp.presentationOptions = []
            (window as? VyroWindow)?.allowUnconstrainedFrame = false
            self.setTrafficLights(hidden: false, on: window)
            VyroWindowChrome.applyTransparentTitlebar(to: window, isFullscreen: false)
            if NSApp.isActive && (!window.isVisible || !window.isKeyWindow) {
                window.makeKeyAndOrderFront(nil)
            }
            self.ambientRefreshToken &+= 1
            self.revealControls()
            NSLog("Vyro/FS: exited animated fullscreen frame=%@", NSStringFromRect(window.frame))
        }

        if restoreWindowFrame, let target = preferredWindowedFrame(for: window) {
            if animated {
                frameAnimator.animate(window: window, to: target, duration: 0.28, onComplete: finish)
            } else {
                frameAnimator.cancel()
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                window.setFrame(target, display: true, animate: false)
                CATransaction.commit()
                finish()
            }
        } else {
            frameAnimator.cancel()
            finish()
        }
    }

    private func preferredWindowedFrame(for window: NSWindow) -> NSRect? {
        guard let screen = window.screen ?? NSScreen.main else { return nil }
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
                return saved
            }
        }
        return computeVideoAspectWindowFrame(for: window)
    }

    private func restoreWindowedFrameOrFit() {
        guard !isFullscreen, let window = playerWindow(),
              let target = preferredWindowedFrame(for: window) else { return }
        window.setFrame(target, display: true, animate: false)
    }

    private func toggleWindowedFill() {
        guard !isFullscreen,
              let window = playerWindow(),
              let screen = window.screen ?? NSScreen.main else { return }
        let visible = screen.visibleFrame
        let isFilled = window.frame.width >= visible.width - 8 &&
                       window.frame.height >= visible.height - 8
        let target: NSRect
        if isFilled, let saved = preFillFrame,
           NSScreen.screens.contains(where: { $0.frame.intersects(saved) }) {
            preFillFrame = nil
            target = saved
        } else {
            if !isFilled {
                preFillFrame = window.frame
            }
            target = visible
        }
        isAnimatingFullscreen = true
        appState.ambientRenderer.isAnimatingResize = true
        frameAnimator.animate(window: window, to: target, duration: 0.28, label: "Fill") {
            self.isAnimatingFullscreen = false
            self.appState.ambientRenderer.isAnimatingResize = false
            self.ambientRefreshToken &+= 1
        }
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

    private func computeVideoAspectWindowFrame(for window: NSWindow) -> NSRect? {
        guard mpv.videoWidth > 0,
              mpv.videoHeight > 0,
              let screen = window.screen ?? NSScreen.main else { return nil }

        let aspect: CGFloat
        if mpv.videoAspect > 0.2 {
            aspect = CGFloat(mpv.videoAspect)
        } else if mpv.videoWidth > 0 && mpv.videoHeight > 0 {
            aspect = CGFloat(mpv.videoWidth) / CGFloat(mpv.videoHeight)
        } else {
            return nil
        }

        let visible = screen.visibleFrame
        let maxW = (visible.width * 0.94).rounded()
        let maxH = max(240, (visible.height * 0.92 - Self.titleBarHeight).rounded())

        // Always open as large as possible within the visible screen while matching
        // the video's exact aspect ratio so no ambient/black bars appear initially.
        var targetW: CGFloat
        var targetH: CGFloat
        if aspect < 0.85 {
            targetH = maxH
            targetW = targetH * aspect
            if targetW > maxW {
                targetW = maxW
                targetH = targetW / aspect
            }
        } else {
            targetW = maxW
            targetH = targetW / aspect
            if targetH > maxH {
                targetH = maxH
                targetW = targetH * aspect
            }
        }

        let contentRect = NSRect(x: 0, y: 0, width: targetW.rounded(), height: (targetH + Self.titleBarHeight).rounded())
        let frameSize = window.frameRect(forContentRect: contentRect).size
        let newOrigin = NSPoint(
            x: visible.midX - frameSize.width / 2,
            y: visible.midY - frameSize.height / 2
        )

        return NSRect(origin: newOrigin, size: frameSize)
    }

    /// One-shot resize of the windowed player to match the video's exact aspect ratio.
    /// Intentionally does NOT lock `window.contentAspectRatio`, avoiding SwiftUI fullscreen-exit deadlocks.
    private func fitWindowToVideoAspectOnce() {
        guard !isFullscreen,
              let window = playerWindow(),
              !window.styleMask.contains(.fullScreen),
              let frame = computeVideoAspectWindowFrame(for: window) else { return }
        window.setFrame(frame, display: true, animate: false)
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
    @Binding var showQueue: Bool
    let isFullscreen: Bool
    let availableWidth: CGFloat
    let hasSeriesQueue: Bool
    let resetKey: String
    let onToggleFullscreen: () -> Void
    let onToggleMiniPlayer: () -> Void

    @State private var offset: CGSize = .zero
    @State private var dragLock = OSCDragLock()
    @GestureState private var dragDelta: CGSize = .zero

    var body: some View {
        let dragging = dragDelta != .zero
        FloatingOSCView(
            showInspector: $showInspector,
            showQueue: $showQueue,
            isFullscreen: isFullscreen,
            availableWidth: availableWidth,
            hasSeriesQueue: hasSeriesQueue,
            dragLock: dragLock,
            onToggleFullscreen: onToggleFullscreen,
            onToggleMiniPlayer: onToggleMiniPlayer
        )
        .simultaneousGesture(
            DragGesture(minimumDistance: 4, coordinateSpace: .global)
                .updating($dragDelta) { value, state, _ in
                    // If this drag began on the timeline or volume slider, keep the pill locked in place.
                    if dragLock.blockedCurrentDrag {
                        return
                    }
                    if dragLock.isSliderActive && !dragLock.didBeginOSCDrag {
                        dragLock.blockedCurrentDrag = true
                        return
                    }
                    dragLock.didBeginOSCDrag = true
                    state = value.translation
                }
                .onEnded { value in
                    if dragLock.didBeginOSCDrag && !dragLock.blockedCurrentDrag {
                        offset.width += value.translation.width
                        offset.height += value.translation.height
                    }
                    dragLock.didBeginOSCDrag = false
                    dragLock.blockedCurrentDrag = false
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

/// Handles double-click Fill on the player titlebar while letting AppKit's native
/// `NSTitlebarContainerView` own window dragging across mixed-DPI monitors.
private final class TitleBarDragNSView: NSView {
    var onDoubleClick: (() -> Void)?
    override var mouseDownCanMoveWindow: Bool { false }

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 {
            DispatchQueue.main.async { [weak self] in
                self?.onDoubleClick?()
            }
            return
        }
        super.mouseDown(with: event)
    }
}

private struct TitleBarDragArea: NSViewRepresentable {
    var onDoubleClick: () -> Void

    func makeNSView(context: Context) -> TitleBarDragNSView {
        let view = TitleBarDragNSView()
        view.onDoubleClick = onDoubleClick
        return view
    }

    func updateNSView(_ nsView: TitleBarDragNSView, context: Context) {
        nsView.onDoubleClick = onDoubleClick
    }
}
