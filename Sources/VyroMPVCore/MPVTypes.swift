import Foundation

public struct TrackInfo: Identifiable, Equatable, Hashable {
    public let id: Int
    public let type: String // "video", "audio", "sub"
    public let lang: String
    public let title: String
    public let codec: String
    public let isDefault: Bool
    public let isForced: Bool
    public let isHearingImpaired: Bool
    public let isExternal: Bool
    public let isImage: Bool
    public let isSelected: Bool

    public var displayName: String {
        var parts: [String] = []
        if !title.isEmpty { parts.append(title) }
        if !lang.isEmpty { parts.append(lang.uppercased()) }
        if !codec.isEmpty { parts.append(codec.uppercased()) }
        if isExternal { parts.append("External") }
        if isForced { parts.append("Forced") }
        if isDefault && parts.isEmpty { parts.append("Default") }
        return parts.isEmpty ? "Track \(id)" : parts.joined(separator: " • ")
    }

    public init(
        id: Int,
        type: String,
        lang: String = "",
        title: String = "",
        codec: String = "",
        isDefault: Bool = false,
        isForced: Bool = false,
        isHearingImpaired: Bool = false,
        isExternal: Bool = false,
        isImage: Bool = false,
        isSelected: Bool = false
    ) {
        self.id = id
        self.type = type
        self.lang = lang
        self.title = title
        self.codec = codec
        self.isDefault = isDefault
        self.isForced = isForced
        self.isHearingImpaired = isHearingImpaired
        self.isExternal = isExternal
        self.isImage = isImage
        self.isSelected = isSelected
    }
}

public struct ChapterInfo: Identifiable, Equatable {
    public let id: Int
    public let title: String
    public let time: Double

    public init(id: Int, title: String, time: Double) {
        self.id = id
        self.title = title
        self.time = time
    }
}

public struct AudioDeviceInfo: Identifiable, Equatable {
    public let id: String
    public let description: String

    public init(id: String, description: String) {
        self.id = id
        self.description = description
    }
}

public enum RepeatMode: String, CaseIterable, Identifiable {
    case off = "Off"
    case one = "One"
    case all = "All"

    public var id: String { rawValue }
}

public enum AspectRatioPreset: String, CaseIterable, Identifiable {
    case auto = "Auto"
    case r16x9 = "16:9"
    case r16x10 = "16:10"
    case r21x9 = "21:9"
    case r239x1 = "2.39:1"
    case r4x3 = "4:3"
    case r1x1 = "1:1"

    public var id: String { rawValue }

    public var mpvValue: String {
        switch self {
        case .auto: return "-1"
        case .r16x9: return "16:9"
        case .r16x10: return "16:10"
        case .r21x9: return "21:9"
        case .r239x1: return "2.39:1"
        case .r4x3: return "4:3"
        case .r1x1: return "1:1"
        }
    }
}

public enum CropPreset: String, CaseIterable, Identifiable {
    case none = "None"
    case r16x9 = "16:9"
    case r21x9 = "21:9"
    case r239x1 = "2.39:1"
    case r4x3 = "4:3"
    case r1x1 = "1:1"

    public var id: String { rawValue }
}

public enum DeinterlaceMode: String, CaseIterable, Identifiable {
    case off = "Off"
    case auto = "Auto"
    case on = "On"

    public var id: String { rawValue }

    public var mpvValue: String {
        switch self {
        case .off: return "no"
        case .auto: return "auto"
        case .on: return "yes"
        }
    }
}

public enum DebandMode: String, CaseIterable, Identifiable {
    case off = "Off"
    case gpu = "GPU"
    case cpu = "CPU"

    public var id: String { rawValue }
}

public enum StereoMode: String, CaseIterable, Identifiable {
    case stereo = "Stereo"
    case mono = "Mono"
    case left = "Left"
    case right = "Right"

    public var id: String { rawValue }
}

public enum PlaybackSpeedPresets {
    public static let values: [Double] = [0.25, 0.5, 0.75, 1.0, 1.25, 1.5, 1.75, 2.0, 2.5, 3.0, 4.0]
    public static let minSpeed: Double = 0.1
    public static let maxSpeed: Double = 8.0

    public static func label(for speed: Double) -> String {
        if abs(speed - speed.rounded()) < 0.005 {
            return String(format: "%.0f×", speed)
        } else if abs((speed * 10) - (speed * 10).rounded()) < 0.005 {
            return String(format: "%.1f×", speed)
        } else {
            return String(format: "%.2f×", speed)
        }
    }
}

public struct VideoFilterState: Equatable {
    public var brightness: Double = 0
    public var contrast: Double = 0
    public var saturation: Double = 0
    public var gamma: Double = 0
    public var hue: Double = 0
    public var sharpness: Double = 0
    public var zoom: Double = 0
    public var panX: Double = 0
    public var panY: Double = 0
    public var rotate: Int = 0
    public var flipHorizontal: Bool = false
    public var flipVertical: Bool = false
    public var aspect: AspectRatioPreset = .auto
    public var crop: CropPreset = .none
    public var deinterlace: DeinterlaceMode = .off
    public var deband: DebandMode = .off

    public init() {}
}

public struct AudioEQState: Equatable {
    public static let frequencies: [Int] = [31, 63, 125, 250, 500, 1000, 2000, 4000, 8000, 16000]
    public var enabled: Bool = false
    public var activePreset: AudioEQPreset = .flat
    public var preampDB: Double = 0
    public var bands: [Double] = Array(repeating: 0, count: 10) // -12..+12 dB
    public var compressorEnabled: Bool = false
    public var stereoWidenerEnabled: Bool = false
    public var livePresenceEnabled: Bool = false
    public var stereoMode: StereoMode = .stereo

    public init() {}

    public mutating func applyPreset(_ preset: AudioEQPreset) {
        self.activePreset = preset
        self.enabled = preset != .flat
        self.bands = preset.gains
        self.livePresenceEnabled = (preset == .live)
    }
}

public enum AudioEQPreset: String, CaseIterable, Identifiable {
    case flat = "Flat"
    case live = "Live"
    case bassBoost = "Full Bass"
    case vocal = "Vocal Clarity"
    case cinema = "Cinema"
    case headphones = "Headphones"
    case nightMode = "Night Mode"
    case rock = "Rock"
    case classical = "Classical"

    public var id: String { rawValue }

    public var gains: [Double] {
        switch self {
        case .flat:       return [0, 0, 0, 0, 0, 0, 0, 0, 0, 0]
        case .live:       return [-2, 0, 2.5, 3.5, 3.5, 3.5, 2.5, 1.5, 1.5, 1.5]
        case .bassBoost:  return [6, 5.5, 4, 2, 0, 0, 0, 0, 0, 0]
        case .vocal:      return [-2, -1, 0, 2.5, 4.5, 4.5, 3, 1.5, 0, -1]
        case .cinema:     return [4, 3, 1, 0, 1.5, 2.5, 2, 2.5, 3, 2]
        case .headphones: return [3, 5, 2, -1, -1.5, 1, 2.5, 4.5, 6, 6]
        case .nightMode:  return [-3, -2, 0, 2, 3.5, 3.5, 2, 0, -2, -3]
        case .rock:       return [4.5, 3.5, 1.5, -1, -1.5, 0.5, 2.5, 4, 4.5, 4.5]
        case .classical:  return [0, 0, 0, 0, 0, 0, -2, -2, -2, -3]
        }
    }
}
