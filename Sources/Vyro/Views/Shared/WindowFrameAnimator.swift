import AppKit
import QuartzCore

/// Crash-proof, vsync-locked window frame animator shared by fullscreen and Fill transitions.
/// Avoids AppKit's nested NSMoveHelper runloop (which collides with DisplayLink/CAOpenGLLayer
/// on macOS 27). Uses CADisplayLink directly on RunLoop.main with quintic smootherstep easing
/// and `display: false` intermediate commits.
@MainActor
final class WindowFrameAnimator: NSObject {
    private var displayLink: CADisplayLink?
    private weak var window: NSWindow?
    private var startFrame: NSRect = .zero
    private var targetFrame: NSRect = .zero
    private var startTime: CFTimeInterval = 0
    private var duration: CFTimeInterval = 0.28
    private var onComplete: (() -> Void)?
    private var frameCount: Int = 0
    private var lastTickTime: CFTimeInterval = 0
    private var maxDeltaMs: Double = 0
    private var label: String = "FS"

    func animate(
        window: NSWindow,
        to target: NSRect,
        duration: CFTimeInterval = 0.28,
        label: String = "FS",
        onComplete: (() -> Void)? = nil
    ) {
        cancel()
        let current = window.frame
        self.window = window
        self.startFrame = current
        self.targetFrame = target
        self.duration = max(0.08, duration)
        self.label = label
        self.startTime = CACurrentMediaTime()
        self.lastTickTime = self.startTime
        self.frameCount = 0
        self.maxDeltaMs = 0
        self.onComplete = onComplete

        if abs(current.origin.x - target.origin.x) < 1 &&
           abs(current.origin.y - target.origin.y) < 1 &&
           abs(current.width - target.width) < 1 &&
           abs(current.height - target.height) < 1 {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            window.setFrame(target, display: true, animate: false)
            CATransaction.commit()
            let done = self.onComplete
            self.onComplete = nil
            done?()
            return
        }

        let link = window.displayLink(target: self, selector: #selector(handleDisplayLink(_:)))
        self.displayLink = link
        link.add(to: .main, forMode: .common)
    }

    @objc private func handleDisplayLink(_ link: CADisplayLink) {
        step(now: CACurrentMediaTime())
    }

    private func step(now: CFTimeInterval) {
        guard let window else {
            cancel()
            return
        }

        let dtMs = (now - lastTickTime) * 1000.0
        if frameCount > 0 && dtMs > maxDeltaMs {
            maxDeltaMs = dtMs
        }
        lastTickTime = now
        frameCount += 1

        let raw = (now - startTime) / duration
        if raw >= 1.0 {
            let totalMs = (now - startTime) * 1000.0
            let frames = frameCount
            let maxMs = maxDeltaMs
            let tag = self.label
            let done = self.onComplete
            let finalTarget = self.targetFrame
            cancel()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            window.setFrame(finalTarget, display: true, animate: false)
            CATransaction.commit()
            NSLog("Vyro/%@: anim done frames=%d total=%.0fms avg=%.1fms max=%.1fms vsync=CADisplayLink",
                  tag,
                  frames,
                  totalMs,
                  frames > 0 ? totalMs / Double(frames) : 0,
                  maxMs)
            done?()
            return
        }

        // Quintic smootherstep: zero velocity/accel at start & end, silky liquid glide across.
        let t = max(0.0, min(1.0, raw))
        let eased = t * t * t * (t * (t * 6.0 - 15.0) + 10.0)
        let scale = max(1.0, window.backingScaleFactor)
        @inline(__always) func snap(_ v: CGFloat) -> CGFloat { (v * scale).rounded() / scale }

        let cur = NSRect(
            x: snap(startFrame.origin.x + (targetFrame.origin.x - startFrame.origin.x) * eased),
            y: snap(startFrame.origin.y + (targetFrame.origin.y - startFrame.origin.y) * eased),
            width: snap(startFrame.width + (targetFrame.width - startFrame.width) * eased),
            height: snap(startFrame.height + (targetFrame.height - startFrame.height) * eased)
        )

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        window.setFrame(cur, display: false, animate: false)
        CATransaction.commit()
    }

    func cancel() {
        displayLink?.invalidate()
        displayLink = nil
        onComplete = nil
    }
}
