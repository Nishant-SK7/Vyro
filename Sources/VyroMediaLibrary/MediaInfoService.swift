import Foundation

/// Inspects detailed media properties using Homebrew ffprobe (fallback safe if missing).
public enum MediaInfoService {
    public static func inspect(url: URL) async -> MediaInfoReport {
        await Task.detached(priority: .userInitiated) {
            let bundled = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/ffprobe").path
            let candidates = [bundled, "/opt/homebrew/opt/ffmpeg/bin/ffprobe", "/opt/homebrew/bin/ffprobe", "/usr/local/bin/ffprobe"]
            guard let ffprobe = candidates.first(where: { FileManager.default.isExecutableFile(atPath: $0) }) else {
                return MediaInfoReport(summary: "ffprobe not found on system.")
            }
            let process = Process()
            process.executableURL = URL(fileURLWithPath: ffprobe)
            process.arguments = [
                "-v", "quiet",
                "-print_format", "json",
                "-show_format",
                "-show_streams",
                url.path
            ]
            let pipe = Pipe()
            process.standardInput = FileHandle.nullDevice
            process.standardOutput = pipe
            process.standardError = FileHandle.nullDevice
            do {
                try process.run()
                let data = pipe.fileHandleForReading.readDataToEndOfFile()
                process.waitUntilExit()
                guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                    return MediaInfoReport(summary: "Unable to parse media metadata.")
                }
                let rawJSON = String(data: data, encoding: .utf8) ?? ""
                let streams = (json["streams"] as? [[String: Any]]) ?? []
                let format = (json["format"] as? [String: Any]) ?? [:]

                let video = streams.first { ($0["codec_type"] as? String) == "video" }
                let audio = streams.first { ($0["codec_type"] as? String) == "audio" }

                let videoCodec = (video?["codec_name"] as? String)?.uppercased()
                let w = video?["width"] as? Int
                let h = video?["height"] as? Int
                let resolution = (w != nil && h != nil) ? "\(w!)×\(h!)" : nil
                let fps = video?["r_frame_rate"] as? String

                let audioCodec = (audio?["codec_name"] as? String)?.uppercased()
                let channels = audio?["channels"] as? Int
                let audioSummary = [audioCodec, channels.map { "\($0)ch" }].compactMap { $0 }.joined(separator: " ")

                let bitRateStr = (format["bit_rate"] as? String)
                    .flatMap { Double($0) }
                    .map { String(format: "%.1f Mbps", $0 / 1_000_000) }

                let summary = [videoCodec, resolution, audioSummary.isEmpty ? nil : audioSummary, bitRateStr]
                    .compactMap { $0 }
                    .joined(separator: " • ")

                return MediaInfoReport(
                    summary: summary.isEmpty ? url.lastPathComponent : summary,
                    videoCodec: videoCodec,
                    resolution: resolution,
                    frameRate: fps,
                    audioSummary: audioSummary.isEmpty ? nil : audioSummary,
                    bitRate: bitRateStr,
                    rawJSON: rawJSON
                )
            } catch {
                return MediaInfoReport(summary: "Inspection failed: \(error.localizedDescription)")
            }
        }.value
    }
}
