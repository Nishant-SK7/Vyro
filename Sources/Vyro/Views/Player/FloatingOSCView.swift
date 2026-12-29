import VyroDesignSystem
import VyroMediaLibrary
import VyroMPVCore
import SwiftUI

/// Shared synchronous flag preventing `DraggableOSCHost` from moving the floating pill
/// while the user is dragging the timeline seekbar or volume slider.
final class OSCDragLock {
    var isSliderActive = false
    var didBeginOSCDrag = false
    var blockedCurrentDrag = false
}

/// Reports the gear icon's horizontal center in `"vyro.player.area"` coordinates.
struct OSCGearMidXKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        let next = nextValue()
        if next > 0 { value = next }
    }
}

/// Reports the floating OSC pill's top edge (`minY`) in `"vyro.player.area"` coordinates.
struct OSCPillTopYKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        let next = nextValue()
        if next > 0 { value = next }
    }
}

/// Liquid Glass floating pill On-Screen Controller matching the user's reference screenshot:
/// Top row: Volume icon + capsule slider | Prev, Rewind, Play/Pause, Forward, Next | Gear, PiP, Fullscreen
/// Bottom row: Elapsed timestamp | Full-width seekbar with chapter ticks | Remaining/Total timestamp
struct FloatingOSCView: View {
    @EnvironmentObject private var appState: AppState
    @EnvironmentObject private var mpv: MPVEngine
    @EnvironmentObject private var glassSettings: GlassSettings

    @Binding var showInspector: Bool
    @Binding var showQueue: Bool
    let isFullscreen: Bool
    var availableWidth: CGFloat = 900
    var hasSeriesQueue: Bool = false
    var dragLock: OSCDragLock? = nil
    let onToggleFullscreen: () -> Void
    let onToggleMiniPlayer: () -> Void

    @State private var isScrubbing = false
    @State private var scrubPosition: Double = 0
    @State private var lastDragSeekTime: TimeInterval = 0

    private var isCompact: Bool {
        availableWidth < 620
    }

    var body: some View {
        VStack(spacing: isCompact ? 10 : 12) {
            // Top transport & utility row(s) — adapts cleanly for narrow vertical videos
            if isCompact {
                VStack(spacing: 8) {
                    // Row 1: Transport centered
                    HStack(spacing: 8) {
                        Spacer(minLength: 0)
                        OSCIconButton(symbol: "backward.end.fill", size: 16, width: 34, height: 34) {
                            appState.playPrevious()
                        }
                        OSCIconButton(symbol: "gobackward.10", size: 17, width: 36, height: 34) {
                            mpv.seek(by: -10)
                        }
                        OSCIconButton(
                            symbol: mpv.isPaused ? "play.fill" : "pause.fill",
                            size: 22,
                            width: 44,
                            height: 38
                        ) {
                            mpv.togglePlayPause()
                        }
                        OSCIconButton(symbol: "goforward.10", size: 17, width: 36, height: 34) {
                            mpv.seek(by: 10)
                        }
                        OSCIconButton(symbol: "forward.end.fill", size: 16, width: 34, height: 34) {
                            appState.playNext()
                        }
                        Spacer(minLength: 0)
                    }

                    // Row 2: Volume + Inspector / Mini-Player / Fullscreen
                    HStack(spacing: 6) {
                        OSCIconButton(symbol: volumeIconName, size: 15, width: 32, height: 32) {
                            mpv.toggleMute()
                        }

                        VyroPillSlider(
                            value: Binding(
                                get: { mpv.isMuted ? 0 : mpv.volume },
                                set: { mpv.setVolume($0) }
                            ),
                            range: 0...150,
                            dragLock: dragLock
                        )
                        .frame(minWidth: 64, maxWidth: 120)

                        Spacer(minLength: 4)

                        if abs(mpv.speed - 1.0) > 0.01 {
                            Text(PlaybackSpeedPresets.label(for: mpv.speed))
                                .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                                .foregroundStyle(VyroTheme.accent)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Capsule().fill(VyroTheme.accent.opacity(0.18)))
                        }

                        OSCIconButton(
                            symbol: "gearshape.fill",
                            size: 15,
                            width: 32,
                            height: 32,
                            tint: showInspector ? VyroTheme.accent : .white.opacity(0.92),
                            helpText: "Playback, Speed, Ambient, Audio, Subtitles, Video & Glass (⌘S)"
                        ) {
                            withAnimation(glassSettings.animation(VyroTheme.snappySpring)) {
                                showQueue = false
                                showInspector.toggle()
                            }
                        }
                        .background(
                            GeometryReader { g in
                                Color.clear.preference(
                                    key: OSCGearMidXKey.self,
                                    value: g.frame(in: .named("vyro.player.area")).midX
                                )
                            }
                        )

                        OSCIconButton(
                            symbol: appState.isFloatingMiniPlayer ? "pip.exit" : "pip.enter",
                            size: 15,
                            width: 32,
                            height: 32,
                            tint: appState.isFloatingMiniPlayer ? VyroTheme.accent : .white.opacity(0.92),
                            helpText: "Floating Mini-Player (Always on Top)"
                        ) {
                            onToggleMiniPlayer()
                        }

                        OSCIconButton(
                            symbol: isFullscreen ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right",
                            size: 14,
                            width: 32,
                            height: 32,
                            helpText: "Toggle Fullscreen",
                            animateSymbolChange: false
                        ) {
                            onToggleFullscreen()
                        }

                        if hasSeriesQueue {
                            OSCIconButton(
                                symbol: "list.and.film",
                                size: 15,
                                width: 32,
                                height: 32,
                                tint: showQueue ? VyroTheme.accent : .white.opacity(0.92),
                                helpText: "Episode Queue"
                            ) {
                                withAnimation(glassSettings.animation(VyroTheme.snappySpring)) {
                                    showInspector = false
                                    showQueue.toggle()
                                }
                            }
                        }
                    }
                }
            } else {
                HStack(spacing: 12) {
                    // Left: Volume icon + capsule slider
                    HStack(spacing: 8) {
                        OSCIconButton(
                            symbol: volumeIconName,
                            size: 16,
                            width: 36,
                            height: 36
                        ) {
                            mpv.toggleMute()
                        }

                        VyroPillSlider(
                            value: Binding(
                                get: { mpv.isMuted ? 0 : mpv.volume },
                                set: { mpv.setVolume($0) }
                            ),
                            range: 0...150,
                            dragLock: dragLock
                        )
                        .frame(width: 144)
                    }

                    Spacer(minLength: 10)

                    // Center: Transport buttons with generous click targets
                    HStack(spacing: 6) {
                        OSCIconButton(symbol: "backward.end.fill", size: 17, width: 38, height: 38) {
                            appState.playPrevious()
                        }
                        OSCIconButton(symbol: "gobackward.10", size: 19, width: 40, height: 38) {
                            mpv.seek(by: -10)
                        }
                        OSCIconButton(
                            symbol: mpv.isPaused ? "play.fill" : "pause.fill",
                            size: 24,
                            width: 48,
                            height: 42
                        ) {
                            mpv.togglePlayPause()
                        }
                        OSCIconButton(symbol: "goforward.10", size: 19, width: 40, height: 38) {
                            mpv.seek(by: 10)
                        }
                        OSCIconButton(symbol: "forward.end.fill", size: 17, width: 38, height: 38) {
                            appState.playNext()
                        }
                    }

                    Spacer(minLength: 10)

                    // Right: Speed badge, Gear (Inspector), PiP / Mini-Player, Fullscreen
                    HStack(spacing: 4) {
                        if abs(mpv.speed - 1.0) > 0.01 {
                            Text(PlaybackSpeedPresets.label(for: mpv.speed))
                                .font(.system(size: 11, weight: .bold, design: .monospaced))
                                .foregroundStyle(VyroTheme.accent)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 3)
                                .background(Capsule().fill(VyroTheme.accent.opacity(0.18)))
                        }

                        OSCIconButton(
                            symbol: "gearshape.fill",
                            size: 16,
                            width: 36,
                            height: 36,
                            tint: showInspector ? VyroTheme.accent : .white.opacity(0.92),
                            helpText: "Playback, Speed, Ambient, Audio, Subtitles, Video & Glass (⌘S)"
                        ) {
                            withAnimation(glassSettings.animation(VyroTheme.snappySpring)) {
                                showQueue = false
                                showInspector.toggle()
                            }
                        }
                        .background(
                            GeometryReader { g in
                                Color.clear.preference(
                                    key: OSCGearMidXKey.self,
                                    value: g.frame(in: .named("vyro.player.area")).midX
                                )
                            }
                        )

                        OSCIconButton(
                            symbol: appState.isFloatingMiniPlayer ? "pip.exit" : "pip.enter",
                            size: 16,
                            width: 36,
                            height: 36,
                            tint: appState.isFloatingMiniPlayer ? VyroTheme.accent : .white.opacity(0.92),
                            helpText: "Floating Mini-Player (Always on Top)"
                        ) {
                            onToggleMiniPlayer()
                        }

                        OSCIconButton(
                            symbol: isFullscreen ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right",
                            size: 15,
                            width: 36,
                            height: 36,
                            helpText: "Toggle Fullscreen",
                            animateSymbolChange: false
                        ) {
                            onToggleFullscreen()
                        }

                        if hasSeriesQueue {
                            OSCIconButton(
                                symbol: "list.and.film",
                                size: 16,
                                width: 36,
                                height: 36,
                                tint: showQueue ? VyroTheme.accent : .white.opacity(0.92),
                                helpText: "Episode Queue"
                            ) {
                                withAnimation(glassSettings.animation(VyroTheme.snappySpring)) {
                                    showInspector = false
                                    showQueue.toggle()
                                }
                            }
                        }
                    }
                }
            }

            // Bottom timeline seekbar row (isolated observer of `mpv.clock` so ticks never redraw the whole OSC)
            TimelineBarView(
                clock: mpv.clock,
                mpv: mpv,
                appState: appState,
                isCompact: isCompact,
                dragLock: dragLock,
                isScrubbing: $isScrubbing,
                scrubPosition: $scrubPosition,
                lastDragSeekTime: $lastDragSeekTime
            )
        }
        .padding(.horizontal, isCompact ? 12 : 20)
        .padding(.vertical, isCompact ? 10 : 13)
        .frame(maxWidth: min(790, max(280, availableWidth - (isCompact ? 20 : 56))))
        .vyroGlass(glassSettings)
        .background(
            GeometryReader { g in
                Color.clear.preference(
                    key: OSCPillTopYKey.self,
                    value: g.frame(in: .named("vyro.player.area")).minY
                )
            }
        )
    }

    private var volumeIconName: String {
        if mpv.isMuted || mpv.volume <= 0.5 { return "speaker.slash.fill" }
        if mpv.volume < 35 { return "speaker.wave.1.fill" }
        if mpv.volume < 75 { return "speaker.wave.2.fill" }
        return "speaker.wave.3.fill"
    }
}

/// Generous, hover-responsive icon button so clicks never need pixel-precision.
private struct OSCIconButton: View {
    let symbol: String
    let size: CGFloat
    var width: CGFloat = 38
    var height: CGFloat = 38
    var tint: Color = .white.opacity(0.92)
    var helpText: String? = nil
    var animateSymbolChange: Bool = true
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        let btn = Button(action: action) {
            Group {
                if animateSymbolChange {
                    Image(systemName: symbol)
                        .font(.system(size: size, weight: .semibold))
                        .foregroundStyle(tint)
                        .contentTransition(.symbolEffect(.replace))
                } else {
                    Image(systemName: symbol)
                        .font(.system(size: size, weight: .semibold))
                        .foregroundStyle(tint)
                        .contentTransition(.identity)
                        .transaction { txn in
                            txn.animation = nil
                        }
                }
            }
            .frame(width: width, height: height)
            .background(
                Circle()
                    .fill(Color.white.opacity(isHovered ? 0.14 : 0.0))
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .animation(.easeOut(duration: 0.12), value: isHovered)

        if let helpText {
            btn.help(helpText)
        } else {
            btn
        }
    }
}

/// Custom pill slider with circular white thumb, chapter tick marks, and hover Peek-to-Frame preview.
struct VyroPillSlider: View {
    @Binding var value: Double
    let range: ClosedRange<Double>
    var chapterPositions: [Double] = []
    var previewMediaPath: String? = nil
    var duration: Double = 0
    var previewVerticalOffset: CGFloat = 102
    var dragLock: OSCDragLock? = nil
    var onEditingChanged: ((Bool) -> Void)?

    @State private var isDragging = false
    @State private var isHovering = false
    @State private var hoverFraction: Double = 0
    @State private var hoverTime: Double = 0
    @State private var previewImage: NSImage?
    @State private var lastPreviewBucket: Int = -1
    @State private var previewTask: Task<Void, Never>?

    var body: some View {
        GeometryReader { geo in
            let span = max(range.upperBound - range.lowerBound, 0.0001)
            let fraction = min(max((value - range.lowerBound) / span, 0), 1)
            let trackWidth = max(geo.size.width, 1)
            let thumbDiameter: CGFloat = isDragging ? 18 : 15
            let thumbX = fraction * max(trackWidth - thumbDiameter, 0)

            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Color.white.opacity(0.24))
                    .frame(height: 5.5)

                Capsule()
                    .fill(Color.white)
                    .frame(width: max(fraction * trackWidth, 0), height: 5.5)

                // Chapter markers
                ForEach(chapterPositions, id: \.self) { t in
                    let cf = min(max((t - range.lowerBound) / span, 0), 1)
                    Rectangle()
                        .fill(Color.black.opacity(0.55))
                        .frame(width: 2, height: 6)
                        .offset(x: cf * trackWidth)
                }

                Circle()
                    .fill(Color.white)
                    .frame(width: thumbDiameter, height: thumbDiameter)
                    .shadow(color: .black.opacity(0.35), radius: 4, x: 0, y: 1)
                    .offset(x: thumbX)

                // Hover Peek-to-Frame Preview popup matching reference screenshot #3
                if (isHovering || isDragging), previewMediaPath != nil, duration > 0 {
                    let previewW: CGFloat = 196
                    let previewH: CGFloat = 110
                    let rawX = hoverFraction * trackWidth - previewW / 2
                    let clampedX = min(max(rawX, -18), trackWidth - previewW + 18)

                    VStack(spacing: 5) {
                        Text(MPVEngine.formatTime(hoverTime))
                            .font(.system(size: 11.5, weight: .bold, design: .monospaced))
                            .foregroundStyle(.white)
                            .shadow(color: .black.opacity(0.8), radius: 4)

                        ZStack {
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .fill(Color.black.opacity(0.82))
                            if let previewImage {
                                Image(nsImage: previewImage)
                                    .resizable()
                                    .aspectRatio(contentMode: .fill)
                                    .frame(width: previewW, height: previewH)
                                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                            } else {
                                ProgressView()
                                    .scaleEffect(0.7)
                                    .tint(.white.opacity(0.7))
                            }
                        }
                        .frame(width: previewW, height: previewH)
                        .overlay(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .strokeBorder(Color.white.opacity(0.28), lineWidth: 1)
                        )
                        .shadow(color: .black.opacity(0.5), radius: 14, x: 0, y: 6)
                    }
                    .frame(width: previewW)
                    .offset(x: clampedX, y: -(previewH / 2) - previewVerticalOffset)
                    .allowsHitTesting(false)
                    .transition(.opacity.combined(with: .scale(scale: 0.94, anchor: .bottom)))
                }
            }
            .frame(height: 28)
            .contentShape(Rectangle())
            .onContinuousHover { phase in
                switch phase {
                case .active(let loc):
                    let pct = min(max(loc.x / trackWidth, 0), 1)
                    isHovering = true
                    hoverFraction = pct
                    hoverTime = range.lowerBound + pct * span
                    schedulePreviewFetch(time: hoverTime)
                case .ended:
                    isHovering = false
                    lastPreviewBucket = -1
                    previewTask?.cancel()
                }
            }
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { drag in
                        dragLock?.isSliderActive = true
                        if !isDragging {
                            isDragging = true
                            onEditingChanged?(true)
                        }
                        let pct = min(max(drag.location.x / trackWidth, 0), 1)
                        value = range.lowerBound + pct * span
                        hoverFraction = pct
                        hoverTime = value
                        schedulePreviewFetch(time: value)
                    }
                    .onEnded { drag in
                        let pct = min(max(drag.location.x / trackWidth, 0), 1)
                        value = range.lowerBound + pct * span
                        isDragging = false
                        dragLock?.isSliderActive = false
                        onEditingChanged?(false)
                    }
            )
            .animation(.easeOut(duration: 0.12), value: isDragging)
            .animation(.easeOut(duration: 0.14), value: isHovering)
        }
        .frame(height: 28)
        .onDisappear {
            previewTask?.cancel()
            previewTask = nil
            lastPreviewBucket = -1
            if isDragging {
                dragLock?.isSliderActive = false
            }
        }
        .onChange(of: previewMediaPath) { _, newPath in
            // Reset preview state immediately when switching between episodes or movies.
            previewTask?.cancel()
            previewTask = nil
            previewImage = nil
            lastPreviewBucket = -1
            if let newPath, !newPath.isEmpty, !newPath.contains("://") {
                TimelinePreviewService.shared.prepareStoryboard(for: newPath)
            }
        }
        .onAppear {
            if let path = previewMediaPath, !path.isEmpty, !path.contains("://") {
                TimelinePreviewService.shared.prepareStoryboard(for: path)
            }
        }
    }

    private func schedulePreviewFetch(time: Double) {
        guard let path = previewMediaPath, !path.isEmpty, !path.contains("://") else { return }
        let bucket = TimelinePreviewService.bucket(for: time)

        // 1. Instant 0ms hit from storyboard or RAM cache — updates on every single frame!
        if let cached = TimelinePreviewService.shared.cachedFrame(for: path, at: time) {
            if previewImage !== cached {
                previewImage = cached
            }
            lastPreviewBucket = bucket
            return
        }

        // 2. While storyboard is still building, never cancel an active seek for the same 2s bucket.
        if bucket == lastPreviewBucket && previewTask != nil {
            return
        }
        lastPreviewBucket = bucket
        previewTask?.cancel()
        previewTask = Task {
            let img = await TimelinePreviewService.shared.previewFrame(for: path, at: time)
            await MainActor.run {
                if self.lastPreviewBucket == bucket {
                    self.previewTask = nil
                }
                guard !Task.isCancelled, let img, self.lastPreviewBucket == bucket else { return }
                self.previewImage = img
            }
        }
    }
}

/// Isolated timeline row observing `MPVPlaybackClock` directly so playback time updates
/// never trigger re-renders of `PlayerWindowView`, `PlayerInspectorPopover`, or the OSC controls.
private struct TimelineBarView: View {
    @ObservedObject var clock: MPVPlaybackClock
    let mpv: MPVEngine
    @ObservedObject var appState: AppState
    let isCompact: Bool
    var dragLock: OSCDragLock? = nil
    @Binding var isScrubbing: Bool
    @Binding var scrubPosition: Double
    @Binding var lastDragSeekTime: TimeInterval

    var body: some View {
        HStack(spacing: isCompact ? 8 : 14) {
            Text(MPVEngine.formatTime(isScrubbing ? scrubPosition : clock.position))
                .font(.system(size: isCompact ? 11 : 12.5, weight: .semibold, design: .monospaced))
                .foregroundStyle(.white.opacity(0.92))
                .frame(minWidth: isCompact ? 38 : 52, alignment: .leading)

            VyroPillSlider(
                value: Binding(
                    get: { isScrubbing ? scrubPosition : clock.position },
                    set: { newValue in
                        scrubPosition = newValue
                        if isScrubbing {
                            let now = Date.timeIntervalSinceReferenceDate
                            if now - lastDragSeekTime >= 0.05 {
                                lastDragSeekTime = now
                                mpv.seek(to: newValue, exact: false)
                            }
                        }
                    }
                ),
                range: 0...max(mpv.duration, 1),
                chapterPositions: mpv.chapters.map { $0.time },
                previewMediaPath: mpv.currentPath,
                duration: mpv.duration,
                previewVerticalOffset: isCompact ? 134 : 102,
                dragLock: dragLock,
                onEditingChanged: { editing in
                    if editing {
                        scrubPosition = clock.position
                        isScrubbing = true
                    } else {
                        mpv.seek(to: scrubPosition, exact: false)
                        isScrubbing = false
                    }
                }
            )

            Button {
                appState.showRemainingTime.toggle()
            } label: {
                let current = isScrubbing ? scrubPosition : clock.position
                let rightText = appState.showRemainingTime
                    ? "-\(MPVEngine.formatTime(max(0, mpv.duration - current)))"
                    : MPVEngine.formatTime(mpv.duration)
                Text(rightText)
                    .font(.system(size: isCompact ? 11 : 12.5, weight: .semibold, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.92))
                    .frame(minWidth: isCompact ? 48 : 66, minHeight: 28, alignment: .trailing)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Toggle remaining / total duration")
        }
    }
}
