import AppKit
import CoreImage
import Metal
import MetalKit
import SwiftUI
import VyroDesignSystem

/// GPU-accelerated Ambient Mode backdrop that detects & crops out empty letterbox / pillarbox bars
/// (both transparent bars AND baked-in black bars), stretches the active colored movie frame to fill
/// the viewport, applies smooth Gaussian blur + saturation lift, and temporally blends across cuts.
public final class AmbientMetalRenderer: NSObject, MTKViewDelegate {
    public static let sampleWidth = 128
    public static let sampleHeight = 72

    private let device: MTLDevice?
    private let commandQueue: MTLCommandQueue?
    private let ciContext: CIContext?

    private var smoothedBuffer: [Float]
    private var incomingTexture: MTLTexture?
    private let lock = NSLock()
    private let processQueue = DispatchQueue(label: "com.vyro.ambient.process", qos: .userInitiated)

    public var parameters: AmbientParameters = AmbientMode.balanced.presetParameters
    public var isEnabled: Bool = true
    public var isAnimatingResize: Bool = false
    public weak var targetView: MTKView?
    private var hasFrame = false
    private var lastAvgLuma: Float = -1
    private var lastAvgR: Float = -1
    private var lastAvgG: Float = -1
    private var lastAvgB: Float = -1
    private var activeCropRect: CGRect = CGRect(x: 0, y: 0, width: sampleWidth, height: sampleHeight)
    private var didLogSample = false

    public override init() {
        let dev = MTLCreateSystemDefaultDevice()
        self.device = dev
        self.commandQueue = dev?.makeCommandQueue()
        if let dev {
            self.ciContext = CIContext(mtlDevice: dev, options: [.cacheIntermediates: false])
        } else {
            self.ciContext = nil
        }
        self.smoothedBuffer = Array(repeating: 0, count: Self.sampleWidth * Self.sampleHeight * 4)
        super.init()
        allocateTexture()
    }

    private func allocateTexture() {
        guard let device else { return }
        let desc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba8Unorm,
            width: Self.sampleWidth,
            height: Self.sampleHeight,
            mipmapped: false
        )
        desc.usage = [.shaderRead]
        incomingTexture = device.makeTexture(descriptor: desc)
    }

    /// Feeds a downsampled RGBA8 frame (128x72), crops out empty/black bars, snaps instantly on scene cuts/seeks,
    /// and updates the Metal backdrop off the main thread so playback never stalls UI dragging.
    public func ingestFrameRGBA(_ bytes: UnsafePointer<UInt8>, width: Int, height: Int, flipVertically: Bool = false) {
        guard width == Self.sampleWidth, height == Self.sampleHeight else { return }
        let byteCount = width * height * 4
        let copy = Data(bytes: bytes, count: byteCount)
        processQueue.async { [weak self] in
            self?.processFrameData(copy, width: width, height: height, flipVertically: flipVertically)
        }
    }

    private func processFrameData(_ data: Data, width: Int, height: Int, flipVertically: Bool) {
        data.withUnsafeBytes { raw in
            guard let bytes = raw.bindMemory(to: UInt8.self).baseAddress else { return }
            self.processFrameRGBA(bytes, width: width, height: height, flipVertically: flipVertically)
        }
    }

    private func processFrameRGBA(_ bytes: UnsafePointer<UInt8>, width: Int, height: Int, flipVertically: Bool) {
        let baseAlpha = Float(min(max(parameters.smoothing, 0.62), 1.0))
        let pixelCount = width * height

        // Pass 1: Detect active movie rect & average luma to spot instant scene cuts / seeks.
        var minY = height, maxY = -1, minX = width, maxX = -1
        var sumR: Int = 0, sumG: Int = 0, sumB: Int = 0, visibleCount: Int = 0

        for y in 0..<height {
            let srcY = flipVertically ? (height - 1 - y) : y
            let srcRow = srcY * width * 4
            for x in 0..<width {
                let p = x * 4
                let r = bytes[srcRow + p]
                let g = bytes[srcRow + p + 1]
                let b = bytes[srcRow + p + 2]
                let a = bytes[srcRow + p + 3]

                let luma = (Int(r) * 3 + Int(g) * 6 + Int(b)) / 10
                if a > 32 && luma > 6 {
                    if y < minY { minY = y }
                    if y > maxY { maxY = y }
                    if x < minX { minX = x }
                    if x > maxX { maxX = x }
                    sumR += Int(r); sumG += Int(g); sumB += Int(b)
                    visibleCount += 1
                }
            }
        }

        let avgR = Float(sumR) / Float(max(1, visibleCount))
        let avgG = Float(sumG) / Float(max(1, visibleCount))
        let avgB = Float(sumB) / Float(max(1, visibleCount))
        let avgLuma = (avgR * 0.3 + avgG * 0.6 + avgB * 0.1)

        var uploadBytes = [UInt8](repeating: 255, count: pixelCount * 4)

        lock.lock()
        // Instant snap (alpha = 1.0) on scene cuts (both brightness AND RGB hue shifts!), seeks, or first frame.
        let colorDelta = abs(avgR - lastAvgR) + abs(avgG - lastAvgG) + abs(avgB - lastAvgB)
        let isCut = !hasFrame || lastAvgLuma < 0 || colorDelta > 14.0 || abs(avgLuma - lastAvgLuma) > 6.0
        let alpha: Float = isCut ? 1.0 : baseAlpha
        let invAlpha: Float = 1.0 - alpha
        lastAvgLuma = avgLuma
        lastAvgR = avgR
        lastAvgG = avgG
        lastAvgB = avgB

        for y in 0..<height {
            let srcY = flipVertically ? (height - 1 - y) : y
            let dstRow = y * width * 4
            let srcRow = srcY * width * 4
            for x in 0..<width {
                let p = x * 4
                let idx = dstRow + p
                let tr = Float(bytes[srcRow + p])
                let tg = Float(bytes[srcRow + p + 1])
                let tb = Float(bytes[srcRow + p + 2])
                if alpha >= 0.999 {
                    smoothedBuffer[idx]     = tr
                    smoothedBuffer[idx + 1] = tg
                    smoothedBuffer[idx + 2] = tb
                } else {
                    smoothedBuffer[idx]     = smoothedBuffer[idx] * invAlpha + tr * alpha
                    smoothedBuffer[idx + 1] = smoothedBuffer[idx + 1] * invAlpha + tg * alpha
                    smoothedBuffer[idx + 2] = smoothedBuffer[idx + 2] * invAlpha + tb * alpha
                }
                smoothedBuffer[idx + 3] = 255

                uploadBytes[idx]     = UInt8(min(max(smoothedBuffer[idx], 0), 255))
                uploadBytes[idx + 1] = UInt8(min(max(smoothedBuffer[idx + 1], 0), 255))
                uploadBytes[idx + 2] = UInt8(min(max(smoothedBuffer[idx + 2], 0), 255))
                uploadBytes[idx + 3] = 255
            }
        }

        if visibleCount > 24 && maxX > minX + 8 && maxY > minY + 6 {
            let ciBottom = height - 1 - maxY
            let ciHeight = (maxY - minY + 1)
            activeCropRect = CGRect(x: minX, y: ciBottom, width: maxX - minX + 1, height: ciHeight)
        } else {
            activeCropRect = CGRect(x: 0, y: 0, width: width, height: height)
        }

        if !didLogSample && visibleCount > 0 {
            didLogSample = true
            NSLog("Vyro/Ambient first sample: active=%@ avgRGB=(%d,%d,%d) visible=%d",
                  NSStringFromRect(activeCropRect),
                  Int(avgR), Int(avgG), Int(avgB), visibleCount)
        }

        hasFrame = true
        incomingTexture?.replace(
            region: MTLRegionMake2D(0, 0, width, height),
            mipmapLevel: 0,
            withBytes: uploadBytes,
            bytesPerRow: width * 4
        )
        let shouldDraw = isEnabled && !isAnimatingResize
        let viewToDraw = targetView
        lock.unlock()

        // Immediately redraw Metal layer on the exact same vsync as the video frame!
        if shouldDraw, let viewToDraw {
            DispatchQueue.main.async {
                guard !viewToDraw.isHidden else { return }
                viewToDraw.setNeedsDisplay(viewToDraw.bounds)
            }
        }
    }

    public func clear() {
        lock.lock()
        hasFrame = false
        lastAvgLuma = -1
        lastAvgR = -1
        lastAvgG = -1
        lastAvgB = -1
        didLogSample = false
        activeCropRect = CGRect(x: 0, y: 0, width: Self.sampleWidth, height: Self.sampleHeight)
        for i in smoothedBuffer.indices { smoothedBuffer[i] = 0 }
        lock.unlock()
    }

    public func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    public func draw(in view: MTKView) {
        guard let drawable = view.currentDrawable,
              let commandQueue,
              let commandBuffer = commandQueue.makeCommandBuffer(),
              let ciContext else {
            return
        }

        let bounds = CGRect(origin: .zero, size: view.drawableSize)
        guard bounds.width > 0, bounds.height > 0 else { return }

        lock.lock()
        let active = isEnabled && hasFrame && parameters.opacity > 0.01
        let texture = incomingTexture
        let params = parameters
        let crop = activeCropRect
        lock.unlock()

        let outputImage: CIImage
        if active, let texture, let raw = CIImage(mtlTexture: texture, options: [.colorSpace: NSNull()]) {
            // Crop tightly to the actual colored movie frame (removes transparent & black letterbox bars),
            // then blur softly with NO artificial grey brightness lift, preserving true edge colors!
            let cropped = raw
                .cropped(to: crop)
                .transformed(by: CGAffineTransform(translationX: -crop.origin.x, y: -crop.origin.y))
            let cropExtent = CGRect(origin: .zero, size: crop.size)

            let blurRadius = max(params.blurSigma * 0.35, 3.0)
            let blurred = cropped
                .clampedToExtent()
                .applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: blurRadius])
                .applyingFilter("CIColorControls", parameters: [
                    kCIInputSaturationKey: params.saturation,
                    kCIInputBrightnessKey: 0.0,
                    kCIInputContrastKey: 1.08
                ])
                .cropped(to: cropExtent)

            let scaleX = bounds.width / max(cropExtent.width, 1)
            let scaleY = bounds.height / max(cropExtent.height, 1)
            let filled = blurred
                .transformed(by: CGAffineTransform(scaleX: scaleX, y: scaleY))
                .applyingFilter("CIColorMatrix", parameters: [
                    "inputAVector": CIVector(x: 0, y: 0, z: 0, w: CGFloat(params.opacity))
                ])
                .cropped(to: bounds)

            let black = CIImage(color: .black).cropped(to: bounds)
            outputImage = filled.composited(over: black)
        } else {
            outputImage = CIImage(color: .black).cropped(to: bounds)
        }

        ciContext.render(
            outputImage,
            to: drawable.texture,
            commandBuffer: commandBuffer,
            bounds: bounds,
            colorSpace: CGColorSpaceCreateDeviceRGB()
        )
        commandBuffer.present(drawable)
        commandBuffer.commit()
    }
}

public struct AmbientBackdropView: NSViewRepresentable {
    public let renderer: AmbientMetalRenderer
    public let parameters: AmbientParameters
    public let isEnabled: Bool
    public var isAnimatingResize: Bool

    public init(
        renderer: AmbientMetalRenderer,
        parameters: AmbientParameters,
        isEnabled: Bool,
        isAnimatingResize: Bool = false
    ) {
        self.renderer = renderer
        self.parameters = parameters
        self.isEnabled = isEnabled
        self.isAnimatingResize = isAnimatingResize
    }

    public func makeNSView(context: Context) -> MTKView {
        let view = MTKView()
        view.device = MTLCreateSystemDefaultDevice()
        view.framebufferOnly = false
        view.colorPixelFormat = .bgra8Unorm
        view.clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
        // Blurred backdrop originates from a 128x72 sample; fixing the drawable eliminates
        // expensive full-resolution Metal reallocations on every frame of resize/fullscreen animations.
        view.autoResizeDrawable = false
        view.drawableSize = CGSize(width: 640, height: 360)
        view.layer?.contentsGravity = .resize
        view.layer?.isOpaque = true
        view.preferredFramesPerSecond = 30
        view.enableSetNeedsDisplay = true
        view.isPaused = true
        view.delegate = renderer
        renderer.targetView = view
        renderer.parameters = parameters
        renderer.isEnabled = isEnabled
        renderer.isAnimatingResize = isAnimatingResize
        view.isHidden = !isEnabled
        return view
    }

    public func updateNSView(_ nsView: MTKView, context: Context) {
        let wasEnabled = renderer.isEnabled
        let wasAnimating = renderer.isAnimatingResize
        let paramsChanged = renderer.parameters != parameters
        let enabledChanged = wasEnabled != isEnabled
        let animSettled = wasAnimating && !isAnimatingResize

        renderer.targetView = nsView
        renderer.parameters = parameters
        renderer.isEnabled = isEnabled
        renderer.isAnimatingResize = isAnimatingResize
        nsView.isHidden = !isEnabled

        if isAnimatingResize {
            return
        }

        // Only force a Metal redraw when Ambient settings/enabled state actually changed,
        // or right after a resize/fullscreen animation settles.
        if enabledChanged || paramsChanged || animSettled {
            if isEnabled {
                nsView.setNeedsDisplay(nsView.bounds)
            } else if wasEnabled {
                renderer.clear()
            }
        }
    }
}
