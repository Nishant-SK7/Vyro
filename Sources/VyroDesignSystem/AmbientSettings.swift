import Foundation
import SwiftUI

public enum AmbientMode: String, CaseIterable, Identifiable, Codable {
    case off = "Off"
    case subtle = "Subtle"
    case balanced = "Balanced"
    case vivid = "Vivid"
    case max = "Max"

    public var id: String { rawValue }

    public var presetParameters: AmbientParameters {
        switch self {
        case .off:
            return AmbientParameters(blurSigma: 0, saturation: 1.0, opacity: 0.0, smoothing: 1.0)
        case .subtle:
            return AmbientParameters(blurSigma: 28, saturation: 1.05, opacity: 0.40, smoothing: 0.50)
        case .balanced:
            return AmbientParameters(blurSigma: 20, saturation: 1.25, opacity: 0.65, smoothing: 0.72)
        case .vivid:
            return AmbientParameters(blurSigma: 15, saturation: 1.48, opacity: 0.84, smoothing: 0.88)
        case .max:
            return AmbientParameters(blurSigma: 11, saturation: 1.68, opacity: 1.00, smoothing: 1.00)
        }
    }
}

public enum AmbientScope: String, CaseIterable, Identifiable, Codable {
    case fullscreenOnly = "Fullscreen Only"
    case always = "Always"

    public var id: String { rawValue }
}

public struct AmbientParameters: Equatable {
    public var blurSigma: Double
    public var saturation: Double
    public var opacity: Double
    /// Temporal EMA blending factor (0..1): higher responds faster to scene cuts.
    public var smoothing: Double

    public init(blurSigma: Double, saturation: Double, opacity: Double, smoothing: Double) {
        self.blurSigma = blurSigma
        self.saturation = saturation
        self.opacity = opacity
        self.smoothing = smoothing
    }
}

@MainActor
public final class AmbientSettings: ObservableObject {
    private let defaults = UserDefaults.standard

    private enum Keys {
        static let mode = "vyro.ambient.mode"
        static let scope = "vyro.ambient.scope"
        static let useCustom = "vyro.ambient.useCustom"
        static let blurSigma = "vyro.ambient.blurSigma"
        static let saturation = "vyro.ambient.saturation"
        static let opacity = "vyro.ambient.opacity"
        static let smoothing = "vyro.ambient.smoothing"
        static let cropDetect = "vyro.ambient.cropDetect"
    }

    @Published public var mode: AmbientMode {
        didSet {
            defaults.set(mode.rawValue, forKey: Keys.mode)
            if !useCustom {
                let p = mode.presetParameters
                blurSigma = p.blurSigma
                saturation = p.saturation
                opacity = p.opacity
                smoothing = p.smoothing
            }
        }
    }

    @Published public var scope: AmbientScope {
        didSet { defaults.set(scope.rawValue, forKey: Keys.scope) }
    }

    @Published public var useCustom: Bool {
        didSet { defaults.set(useCustom, forKey: Keys.useCustom) }
    }

    @Published public var blurSigma: Double {
        didSet { defaults.set(blurSigma, forKey: Keys.blurSigma) }
    }

    @Published public var saturation: Double {
        didSet { defaults.set(saturation, forKey: Keys.saturation) }
    }

    @Published public var opacity: Double {
        didSet { defaults.set(opacity, forKey: Keys.opacity) }
    }

    @Published public var smoothing: Double {
        didSet { defaults.set(smoothing, forKey: Keys.smoothing) }
    }

    @Published public var cropDetectEnabled: Bool {
        didSet { defaults.set(cropDetectEnabled, forKey: Keys.cropDetect) }
    }

    public var effectiveParameters: AmbientParameters {
        guard mode != .off else {
            return AmbientMode.off.presetParameters
        }
        if useCustom {
            return AmbientParameters(
                blurSigma: blurSigma,
                saturation: saturation,
                opacity: opacity,
                smoothing: smoothing
            )
        }
        return mode.presetParameters
    }

    public func isActive(isFullscreen: Bool) -> Bool {
        guard mode != .off else { return false }
        switch scope {
        case .fullscreenOnly: return isFullscreen
        case .always: return true
        }
    }

    public init() {
        defaults.register(defaults: [
            Keys.mode: AmbientMode.balanced.rawValue,
            Keys.scope: AmbientScope.fullscreenOnly.rawValue,
            Keys.useCustom: false,
            Keys.blurSigma: 20.0,
            Keys.saturation: 1.25,
            Keys.opacity: 0.65,
            Keys.smoothing: 0.72,
            Keys.cropDetect: false
        ])

        self.mode = AmbientMode(rawValue: defaults.string(forKey: Keys.mode) ?? "") ?? .balanced
        self.scope = AmbientScope(rawValue: defaults.string(forKey: Keys.scope) ?? "") ?? .fullscreenOnly
        self.useCustom = defaults.bool(forKey: Keys.useCustom)
        self.blurSigma = defaults.double(forKey: Keys.blurSigma)
        self.saturation = defaults.double(forKey: Keys.saturation)
        self.opacity = defaults.double(forKey: Keys.opacity)
        self.smoothing = defaults.double(forKey: Keys.smoothing)
        self.cropDetectEnabled = defaults.bool(forKey: Keys.cropDetect)
    }
}
