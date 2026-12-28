import AppKit
import SwiftUI

/// Sleek, trackless floating pill overlay scroller for dark Liquid Glass UI.
/// Eliminates macOS's rectangular legacy scrollbar gutter even when a mouse is attached
/// or "Show scroll bars: Always" is enabled in System Settings.
final class PillOverlayScroller: NSScroller {
    override class var isCompatibleWithOverlayScrollers: Bool { true }

    override class func scrollerWidth(
        for controlSize: NSControl.ControlSize,
        scrollerStyle: NSScroller.Style
    ) -> CGFloat {
        12
    }

    override func drawKnobSlot(in slotRect: NSRect, highlight flag: Bool) {
        // Intentionally empty: never paint a rectangular scrollbar track/container.
    }

    override func drawKnob() {
        let knobRect = rect(for: .knob)
        guard knobRect.height > 4, knobRect.width > 0 else { return }

        let pillWidth: CGFloat = 5.5
        let insetY: CGFloat = min(2, knobRect.height * 0.1)
        let pillRect = NSRect(
            x: knobRect.midX - pillWidth / 2,
            y: knobRect.origin.y + insetY,
            width: pillWidth,
            height: max(pillWidth, knobRect.height - insetY * 2)
        )
        let radius = pillWidth / 2
        let path = NSBezierPath(roundedRect: pillRect, xRadius: radius, yRadius: radius)
        NSColor.white.withAlphaComponent(0.38).setFill()
        path.fill()
    }
}

/// Attaches `PillOverlayScroller` in `.overlay` style to the enclosing SwiftUI `NSScrollView`.
struct PillScrollerAttachment: NSViewRepresentable {
    var insets: NSEdgeInsets = NSEdgeInsets(top: 12, left: 0, bottom: 12, right: 3)

    func makeNSView(context: Context) -> ScrollerHostView {
        let view = ScrollerHostView()
        view.insets = insets
        return view
    }

    func updateNSView(_ nsView: ScrollerHostView, context: Context) {
        nsView.insets = insets
        nsView.applyIfNeeded()
    }

    final class ScrollerHostView: NSView {
        var insets = NSEdgeInsets(top: 12, left: 0, bottom: 12, right: 3)
        private weak var configuredScrollView: NSScrollView?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            applyIfNeeded()
            DispatchQueue.main.async { [weak self] in
                self?.applyIfNeeded()
            }
        }

        override func layout() {
            super.layout()
            applyIfNeeded()
        }

        func applyIfNeeded() {
            guard let sv = enclosingScrollView else { return }

            if sv.scrollerStyle != .overlay {
                sv.scrollerStyle = .overlay
            }
            if sv.drawsBackground {
                sv.drawsBackground = false
            }
            if !sv.autohidesScrollers {
                sv.autohidesScrollers = true
            }
            if sv.scrollerInsets.top != insets.top ||
               sv.scrollerInsets.bottom != insets.bottom ||
               sv.scrollerInsets.left != insets.left ||
               sv.scrollerInsets.right != insets.right {
                sv.scrollerInsets = insets
            }

            if configuredScrollView !== sv || !(sv.verticalScroller is PillOverlayScroller) {
                configuredScrollView = sv
                let previous = sv.verticalScroller
                let pill = PillOverlayScroller(frame: previous?.frame ?? .zero)
                pill.controlSize = .small
                pill.scrollerStyle = .overlay
                pill.knobStyle = .light
                if let previous {
                    pill.target = previous.target
                    pill.action = previous.action
                    pill.doubleValue = previous.doubleValue
                    pill.knobProportion = previous.knobProportion
                    pill.isEnabled = previous.isEnabled
                }
                sv.verticalScroller = pill
                sv.reflectScrolledClipView(sv.contentView)
            }
        }
    }
}
