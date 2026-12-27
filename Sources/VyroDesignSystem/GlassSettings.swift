import Foundation
import SwiftUI

public enum GlassStyle: String, CaseIterable, Identifiable, Codable {
    case regular = "Regular"
    case clear = "Clear"
    case ultraThin = "Ultra Thin"

    public var id: String { rawValue }
}

@MainActor
public final class GlassSettings: ObservableObject {
    private let defaults = UserDefaults.standard

    private enum Keys {
        static let isEnabled = "vyro.glass.enabled"
        static let style = "vyro.glass.style"
        static let tintOpacity = "vyro.glass.tintOpacity"
        static let borderOpacity = "vyro.glass.borderOpacity"
        static let cornerRadius = "vyro.glass.cornerRadius"
        static let autoHideDelay = "vyro.glass.autoHideDelay"
        static let smoothAnimations = "vyro.glass.smoothAnimations"
    }

    @Published public var isEnabled: Bool {
        didSet { defaults.set(isEnabled, forKey: Keys.isEnabled) }
    }

    @Published public var style: GlassStyle {
        didSet { defaults.set(style.rawValue, forKey: Keys.style) }
    }

    @Published public var tintOpacity: Double {
        didSet { defaults.set(tintOpacity, forKey: Keys.tintOpacity) }
    }

    @Published public var borderOpacity: Double {
        didSet { defaults.set(borderOpacity, forKey: Keys.borderOpacity) }
    }

    @Published public var cornerRadius: Double {
        didSet { defaults.set(cornerRadius, forKey: Keys.cornerRadius) }
    }

    @Published public var autoHideDelay: Double {
        didSet { defaults.set(autoHideDelay, forKey: Keys.autoHideDelay) }
    }

    @Published public var smoothAnimations: Bool {
        didSet { defaults.set(smoothAnimations, forKey: Keys.smoothAnimations) }
    }

    public init() {
        defaults.register(defaults: [
            Keys.isEnabled: true,
            Keys.style: GlassStyle.regular.rawValue,
            Keys.tintOpacity: 0.42,
            Keys.borderOpacity: 0.24,
            Keys.cornerRadius: 24.0,
            Keys.autoHideDelay: 3.0,
            Keys.smoothAnimations: true
        ])

        self.isEnabled = defaults.bool(forKey: Keys.isEnabled)
        self.style = GlassStyle(rawValue: defaults.string(forKey: Keys.style) ?? "") ?? .regular
        self.tintOpacity = defaults.double(forKey: Keys.tintOpacity)
        self.borderOpacity = defaults.double(forKey: Keys.borderOpacity)
        self.cornerRadius = defaults.double(forKey: Keys.cornerRadius)
        self.autoHideDelay = defaults.double(forKey: Keys.autoHideDelay)
        self.smoothAnimations = defaults.bool(forKey: Keys.smoothAnimations)
    }

    public func resetDefaults() {
        isEnabled = true
        style = .regular
        tintOpacity = 0.42
        borderOpacity = 0.24
        cornerRadius = 24.0
        autoHideDelay = 3.0
        smoothAnimations = true
    }

    public func animation(_ base: Animation = VyroTheme.standardSpring) -> Animation? {
        smoothAnimations ? base : nil
    }
}
