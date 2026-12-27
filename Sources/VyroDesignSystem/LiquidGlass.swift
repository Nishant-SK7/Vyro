import AppKit
import SwiftUI

/// AppKit NSVisualEffectView wrapper for macOS 14–15 glass fallback.
public struct VisualEffectBackdrop: NSViewRepresentable {
    public var material: NSVisualEffectView.Material
    public var blendingMode: NSVisualEffectView.BlendingMode
    public var state: NSVisualEffectView.State

    public init(
        material: NSVisualEffectView.Material = .hudWindow,
        blendingMode: NSVisualEffectView.BlendingMode = .withinWindow,
        state: NSVisualEffectView.State = .active
    ) {
        self.material = material
        self.blendingMode = blendingMode
        self.state = state
    }

    public func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = material
        view.blendingMode = blendingMode
        view.state = state
        view.appearance = NSAppearance(named: .darkAqua)
        return view
    }

    public func updateNSView(_ nsView: NSVisualEffectView, context: Context) {
        nsView.material = material
        nsView.blendingMode = blendingMode
        nsView.state = state
    }
}

public struct VyroGlassModifier: ViewModifier {
    @ObservedObject var settings: GlassSettings
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    let cornerRadius: CGFloat?
    let tintOverride: Double?
    let material: NSVisualEffectView.Material

    public func body(content: Content) -> some View {
        let radius = cornerRadius ?? CGFloat(settings.cornerRadius)
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        let effectiveGlass = settings.isEnabled && !reduceTransparency
        let tint = tintOverride ?? settings.tintOpacity

        if effectiveGlass {
            content
                .background {
                    if #available(macOS 26.0, *) {
                        shape
                            .fill(Color.black.opacity(tint * 0.65))
                            .glassEffect(nativeGlassStyle(tintOpacity: tint), in: shape)
                    } else {
                        VisualEffectBackdrop(material: fallbackMaterial(), blendingMode: .withinWindow)
                            .overlay(Color.black.opacity(tint * 0.55))
                            .clipShape(shape)
                    }
                }
                .overlay {
                    shape.strokeBorder(
                        LinearGradient(
                            colors: [
                                Color.white.opacity(settings.borderOpacity * 1.15),
                                Color.white.opacity(settings.borderOpacity * 0.25),
                                Color.white.opacity(settings.borderOpacity * 0.55)
                            ],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ),
                        lineWidth: 1
                    )
                }
                .shadow(color: Color.black.opacity(0.36), radius: 18, x: 0, y: 8)
                .animation(settings.animation(VyroTheme.snappySpring), value: settings.isEnabled)
        } else {
            content
                .background(
                    shape.fill(Color(red: 0.11, green: 0.11, blue: 0.125).opacity(0.95))
                )
                .overlay(
                    shape.strokeBorder(Color.white.opacity(0.10), lineWidth: 1)
                )
                .shadow(color: Color.black.opacity(0.40), radius: 12, x: 0, y: 6)
                .animation(settings.animation(VyroTheme.snappySpring), value: settings.isEnabled)
        }
    }

    @available(macOS 26.0, *)
    private func nativeGlassStyle(tintOpacity: Double) -> Glass {
        switch settings.style {
        case .regular:
            return .regular.tint(Color.black.opacity(tintOpacity * 0.45))
        case .clear:
            return .clear.tint(Color.black.opacity(tintOpacity * 0.25))
        case .ultraThin:
            return .regular.tint(Color.white.opacity(0.04))
        }
    }

    private func fallbackMaterial() -> NSVisualEffectView.Material {
        switch settings.style {
        case .regular: return material
        case .clear: return .menu
        case .ultraThin: return .popover
        }
    }
}

public extension View {
    func vyroGlass(
        _ settings: GlassSettings,
        cornerRadius: CGFloat? = nil,
        tintOpacity: Double? = nil,
        material: NSVisualEffectView.Material = .hudWindow
    ) -> some View {
        modifier(
            VyroGlassModifier(
                settings: settings,
                cornerRadius: cornerRadius,
                tintOverride: tintOpacity,
                material: material
            )
        )
    }
}
