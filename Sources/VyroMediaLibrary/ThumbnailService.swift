import AppKit
import AVFoundation
import CryptoKit
import Foundation

/// Two-tier thumbnail generator & cache:
/// AVAssetImageGenerator (fast native MP4/MOV/HEVC) → Homebrew ffmpeg fallback (MKV/AVI/WebM).
public final class ThumbnailService: @unchecked Sendable {
    public static let shared = ThumbnailService()

    private let memoryCache = NSCache<NSString, NSImage>()
    private let diskDir: URL
    private let queue = DispatchQueue(label: "com.vyro.thumbnails", qos: .utility, attributes: .concurrent)

    private init() {
        memoryCache.countLimit = 200
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first!
        self.diskDir = caches.appendingPathComponent("Vyro/Thumbnails", isDirectory: true)
        try? FileManager.default.createDirectory(at: diskDir, withIntermediateDirectories: true)
    }

    public func thumbnail(for url: URL, targetWidth: CGFloat = 640) async -> NSImage? {
        let key = cacheKey(for: url)
        if let cached = memoryCache.object(forKey: key as NSString) {
            return cached
        }

        let diskFile = diskDir.appendingPathComponent("\(key).jpg")
        if let data = try? Data(contentsOf: diskFile), let image = NSImage(data: data) {
            memoryCache.setObject(image, forKey: key as NSString)
            return image
        }

        return await withCheckedContinuation { continuation in
            queue.async { [weak self] in
                guard let self else {
                    continuation.resume(returning: nil)
                    return
                }
                let generated = self.generateNative(url: url, maxWidth: targetWidth)
                    ?? self.generateWithFFmpeg(url: url, outputURL: diskFile, width: Int(targetWidth))

                if let generated {
                    self.memoryCache.setObject(generated, forKey: key as NSString)
                    if !FileManager.default.fileExists(atPath: diskFile.path),
                       let tiff = generated.tiffRepresentation,
                       let rep = NSBitmapImageRep(data: tiff),
                       let jpeg = rep.representation(using: .jpeg, properties: [.compressionFactor: 0.82]) {
                        try? jpeg.write(to: diskFile, options: .atomic)
                    }
                }
                continuation.resume(returning: generated)
            }
        }
    }

    public func clearCache() {
        memoryCache.removeAllObjects()
        try? FileManager.default.removeItem(at: diskDir)
        try? FileManager.default.createDirectory(at: diskDir, withIntermediateDirectories: true)
    }

    private func cacheKey(for url: URL) -> String {
        let attrs = try? FileManager.default.attributesOfItem(atPath: url.path)
        let size = (attrs?[.size] as? NSNumber)?.int64Value ?? 0
        let mod = (attrs?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        let raw = "v2|\(url.path)|\(size)|\(mod)"
        let digest = Insecure.MD5.hash(data: Data(raw.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    private func generateNative(url: URL, maxWidth: CGFloat) -> NSImage? {
        let asset = AVURLAsset(url: url)
        let durationSec = CMTimeGetSeconds(asset.duration)
        let sampleSec: Double
        if durationSec.isFinite && durationSec > 20 {
            sampleSec = min(max(durationSec * 0.12, 15.0), 180.0)
        } else {
            sampleSec = 5.0
        }
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: maxWidth, height: maxWidth)
        let time = CMTime(seconds: sampleSec, preferredTimescale: 600)
        if let cgImage = try? generator.copyCGImage(at: time, actualTime: nil) {
            return NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
        }
        return nil
    }

    private func generateWithFFmpeg(url: URL, outputURL: URL, width: Int) -> NSImage? {
        let bundled = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/ffmpeg").path
        let candidates = [bundled, "/opt/homebrew/opt/ffmpeg/bin/ffmpeg", "/opt/homebrew/bin/ffmpeg", "/usr/local/bin/ffmpeg"]
        guard let ffmpeg = candidates.first(where: { FileManager.default.isExecutableFile(atPath: $0) }) else {
            return nil
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: ffmpeg)
        process.arguments = [
            "-nostdin",
            "-y",
            "-ss", "45",
            "-i", url.path,
            "-frames:v", "1",
            "-vf", "scale=\(width):-2",
            "-q:v", "4",
            outputURL.path
        ]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
            process.waitUntilExit()
            if process.terminationStatus == 0,
               let data = try? Data(contentsOf: outputURL) {
                return NSImage(data: data)
            }
        } catch {
            return nil
        }
        return nil
    }
}
