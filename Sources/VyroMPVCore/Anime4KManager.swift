import Foundation

/// Port of mpvEx's Anime4KManager.swift managing the 14 GLSL upscaling shaders.
public final class Anime4KManager {
    public enum Quality: String, CaseIterable, Identifiable, Codable {
        case fast = "FAST"
        case balanced = "BALANCED"
        case high = "HIGH"

        public var id: String { rawValue }
        public var suffix: String {
            switch self {
            case .fast: return "S"
            case .balanced: return "M"
            case .high: return "L"
            }
        }
        public var title: String {
            switch self {
            case .fast: return "Fast (S)"
            case .balanced: return "Balanced (M)"
            case .high: return "High (L)"
            }
        }
    }

    public enum Mode: String, CaseIterable, Identifiable, Codable {
        case off = "OFF"
        case a = "A"
        case b = "B"
        case c = "C"
        case aPlus = "A_PLUS"
        case bPlus = "B_PLUS"
        case cPlus = "C_PLUS"

        public var id: String { rawValue }
        public var title: String {
            switch self {
            case .off: return "Off"
            case .a: return "Mode A (Restore + Upscale)"
            case .b: return "Mode B (Soft Restore)"
            case .c: return "Mode C (Denoise + Upscale)"
            case .aPlus: return "Mode A+A (High Quality)"
            case .bPlus: return "Mode B+B (Soft HQ)"
            case .cPlus: return "Mode C+A (Denoise HQ)"
            }
        }
    }

    public let shaderDirectory: URL

    public init(shaderDirectory: URL? = nil) {
        if let shaderDirectory {
            self.shaderDirectory = shaderDirectory
        } else if let bundled = Bundle.main.resourceURL?.appendingPathComponent("Shaders"),
                  FileManager.default.fileExists(atPath: bundled.path) {
            self.shaderDirectory = bundled
        } else {
            // Fallback for SwiftPM CLI execution during development.
            let cwdShaders = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
                .appendingPathComponent("Resources/Shaders")
            self.shaderDirectory = cwdShaders
        }
    }

    public func shaderFileNames(mode: Mode, quality: Quality) -> [String] {
        guard mode != .off else { return [] }
        let q = quality.suffix
        var names = ["Anime4K_Clamp_Highlights.glsl"]

        switch mode {
        case .a:
            names += [
                "Anime4K_Restore_CNN_\(q).glsl",
                "Anime4K_Upscale_CNN_x2_\(q).glsl",
                "Anime4K_AutoDownscalePre_x2.glsl",
                "Anime4K_Upscale_CNN_x2_\(q).glsl"
            ]
        case .b:
            names += [
                "Anime4K_Restore_CNN_Soft_\(q).glsl",
                "Anime4K_Upscale_CNN_x2_\(q).glsl",
                "Anime4K_AutoDownscalePre_x2.glsl",
                "Anime4K_Upscale_CNN_x2_\(q).glsl"
            ]
        case .c:
            names += [
                "Anime4K_Upscale_Denoise_CNN_x2_\(q).glsl",
                "Anime4K_AutoDownscalePre_x2.glsl",
                "Anime4K_Upscale_CNN_x2_\(q).glsl"
            ]
        case .aPlus:
            names += [
                "Anime4K_Restore_CNN_\(q).glsl",
                "Anime4K_Upscale_CNN_x2_\(q).glsl",
                "Anime4K_AutoDownscalePre_x2.glsl",
                "Anime4K_Restore_CNN_\(q).glsl",
                "Anime4K_Upscale_CNN_x2_\(q).glsl"
            ]
        case .bPlus:
            names += [
                "Anime4K_Restore_CNN_Soft_\(q).glsl",
                "Anime4K_Upscale_CNN_x2_\(q).glsl",
                "Anime4K_AutoDownscalePre_x2.glsl",
                "Anime4K_Restore_CNN_Soft_\(q).glsl",
                "Anime4K_Upscale_CNN_x2_\(q).glsl"
            ]
        case .cPlus:
            names += [
                "Anime4K_Upscale_Denoise_CNN_x2_\(q).glsl",
                "Anime4K_AutoDownscalePre_x2.glsl",
                "Anime4K_Restore_CNN_\(q).glsl",
                "Anime4K_Upscale_CNN_x2_\(q).glsl"
            ]
        case .off:
            return []
        }

        return names
    }

    /// Returns colon-separated shader paths for mpv's `glsl-shaders` option.
    /// Returns empty string if mode is OFF or any required shader file is missing.
    public func shaderChain(mode: Mode, quality: Quality) -> String {
        let names = shaderFileNames(mode: mode, quality: quality)
        guard !names.isEmpty else { return "" }
        let paths = names.map { shaderDirectory.appendingPathComponent($0).path }
        let allExist = paths.allSatisfy { FileManager.default.fileExists(atPath: $0) }
        return allExist ? paths.joined(separator: ":") : ""
    }
}
