import AppKit
import AVFoundation
import Foundation

/// Ultra-fast hover-to-peek frame extractor for timeline thumbnails.
/// Uses keyframe-aligned seeking (`-noaccurate_seek`) and a 2-second bucket LRU cache
/// so scrubbing previews appear smoothly without stalling playback.
public final class TimelinePreviewService: @unchecked Sendable {
    public static let shared = TimelinePreviewService()

    private let cache = NSCache<NSString, NSImage>()
    private let queue = DispatchQueue(label: "com.vyro.timeline-preview", qos: .userInitiated)
    private let ffmpegPath: String?

    private init() {
        cache.countLimit = 180
        let candidates = ["/opt/homebrew/opt/ffmpeg/bin/ffmpeg", "/opt/homebrew/bin/ffmpeg", "/usr/local/bin/ffmpeg"]
        self.ffmpegPath = candidates.first(where: { FileManager.default.isExecutableFile(atPath: $0) })
    }

    public func previewFrame(for path: String, at seconds: Double, width: Int = 224) async -> NSImage? {
        guard !path.isEmpty, !path.contains("://"), seconds.isFinite, seconds >= 0 else { return nil }
        let bucket = Int((seconds / 2.0).rounded()) * 2
        let key = "\(path)|\(bucket)" as NSString

        if let cached = cache.object(forKey: key) {
            return cached
        }

        let targetSec = Double(bucket)
        return await withCheckedContinuation { continuation in
            queue.async { [weak self] in
                guard let self else {
                    continuation.resume(returning: nil)
                    return
                }
                if let cached = self.cache.object(forKey: key) {
                    continuation.resume(returning: cached)
                    return
                }
                let url = URL(fileURLWithPath: path)
                let image = self.extractWithAVFoundation(url: url, seconds: targetSec, width: width)
                    ?? self.extractWithFFmpeg(path: path, seconds: targetSec, width: width)

                if let image {
                    self.cache.setObject(image, forKey: key)
                }
                continuation.resume(returning: image)
            }
        }
    }

    public func clearCache() {
        cache.removeAllObjects()
    }

    private func extractWithAVFoundation(url: URL, seconds: Double, width: Int) -> NSImage? {
        let ext = url.pathExtension.lowercased()
        // AVFoundation natively decodes MP4/MOV/M4V super fast; skip straight to ffmpeg for MKV/AVI/WebM.
        guard ext == "mp4" || ext == "mov" || ext == "m4v" else { return nil }
        let asset = AVURLAsset(url: url)
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.requestedTimeToleranceBefore = .positiveInfinity
        generator.requestedTimeToleranceAfter = .positiveInfinity
        generator.maximumSize = CGSize(width: width, height: width)
        let time = CMTime(seconds: seconds, preferredTimescale: 600)
        guard let cg = try? generator.copyCGImage(at: time, actualTime: nil) else { return nil }
        return NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
    }

    private func extractWithFFmpeg(path: String, seconds: Double, width: Int) -> NSImage? {
        guard let ffmpeg = ffmpegPath else { return nil }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: ffmpeg)
        process.arguments = [
            "-loglevel", "error",
            "-noaccurate_seek",
            "-ss", String(format: "%.1f", seconds),
            "-i", path,
            "-frames:v", "1",
            "-vf", "scale=\(width):-2",
            "-f", "image2pipe",
            "-vcodec", "mjpeg",
            "-q:v", "6",
            "-"
        ]
        let outPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = Pipe()
        do {
            try process.run()
            let data = outPipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            guard process.terminationStatus == 0, !data.isEmpty else { return nil }
            return NSImage(data: data)
        } catch {
            return nil
        }
    }
}
