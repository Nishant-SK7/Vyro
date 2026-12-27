import AppKit
import CLibMPV
import OpenGL.GL3
import QuartzCore
import SwiftUI
import VyroAmbientRenderer
import VyroMPVCore

private func getMPVProcAddress(_ ctx: UnsafeMutableRawPointer?, _ name: UnsafePointer<CChar>?) -> UnsafeMutableRawPointer? {
    guard let name else { return nil }
    let symbol = CFStringCreateWithCString(kCFAllocatorDefault, name, CFStringBuiltInEncodings.ASCII.rawValue)
    let bundle = CFBundleGetBundleWithIdentifier("com.apple.opengl" as CFString)
    return CFBundleGetFunctionPointerForName(bundle, symbol)
}

/// Core Animation OpenGL layer hosting libmpv's render context cleanly with alpha transparency.
/// Leaves letterbox / pillarbox bars transparent so the Metal Ambient Mode backdrop glows behind them.
private final class MPVOpenGLLayer: CAOpenGLLayer {
    weak var engine: MPVEngine?
    weak var ambientRenderer: AmbientMetalRenderer?
    private var renderContext: OpaquePointer?
    private var sampleFBO: GLuint = 0
    private var sampleTex: GLuint = 0
    private var sampleBuffer = [UInt8](
        repeating: 0,
        count: AmbientMetalRenderer.sampleWidth * AmbientMetalRenderer.sampleHeight * 4
    )
    private var lastSampleTime: TimeInterval = 0
    private var didLogFirstDraw = false
    private var isTornDown = false
    var isTransitioningFullScreen = false
    var forceRedraw = false
    private let renderLock = NSRecursiveLock()

    override init() {
        super.init()
        self.isOpaque = false
        // Preserve aspect ratio during live resize / minimize / maximize / fullscreen animations
        // so Core Animation never stretches the cached frame to all edges of the screen.
        self.contentsGravity = .resizeAspect
        // Event-driven updates via mpv's callback prevent wasted redraws & lag while paused.
        self.isAsynchronous = false
        self.needsDisplayOnBoundsChange = true
        self.contentsScale = NSScreen.main?.backingScaleFactor ?? 2.0
    }

    override init(layer: Any) {
        super.init(layer: layer)
        if let other = layer as? MPVOpenGLLayer {
            self.engine = other.engine
            self.ambientRenderer = other.ambientRenderer
        }
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
    }

    override func copyCGLPixelFormat(forDisplayMask mask: UInt32) -> CGLPixelFormatObj {
        let attrs: [CGLPixelFormatAttribute] = [
            kCGLPFAOpenGLProfile, CGLPixelFormatAttribute(kCGLOGLPVersion_3_2_Core.rawValue),
            kCGLPFADoubleBuffer,
            kCGLPFAAccelerated,
            kCGLPFAColorSize, CGLPixelFormatAttribute(24),
            kCGLPFAAlphaSize, CGLPixelFormatAttribute(8),
            kCGLPFAAllowOfflineRenderers,
            CGLPixelFormatAttribute(0)
        ]
        var pixelFormat: CGLPixelFormatObj?
        var numVirtualScreens: GLint = 0
        CGLChoosePixelFormat(attrs, &pixelFormat, &numVirtualScreens)
        if let pixelFormat {
            return pixelFormat
        }
        let fallback: [CGLPixelFormatAttribute] = [
            kCGLPFADoubleBuffer,
            kCGLPFAColorSize, CGLPixelFormatAttribute(24),
            kCGLPFAAlphaSize, CGLPixelFormatAttribute(8),
            CGLPixelFormatAttribute(0)
        ]
        CGLChoosePixelFormat(fallback, &pixelFormat, &numVirtualScreens)
        return pixelFormat!
    }

    override func copyCGLContext(forPixelFormat pf: CGLPixelFormatObj) -> CGLContextObj {
        let ctx = super.copyCGLContext(forPixelFormat: pf)
        var opaque: GLint = 0
        CGLSetParameter(ctx, kCGLCPSurfaceOpacity, &opaque)
        // Core Animation already vsyncs CAOpenGLLayer; swapInterval=1 double-waits and hangs on macOS fullscreen exit!
        var swapInt: GLint = 0
        CGLSetParameter(ctx, kCGLCPSwapInterval, &swapInt)
        return ctx
    }

    private func ensureInitialized(in ctx: CGLContextObj) {
        renderLock.lock()
        defer { renderLock.unlock() }
        guard !isTornDown, renderContext == nil, let mpv = engine?.handle else { return }

        CGLSetCurrentContext(ctx)

        if sampleFBO == 0 {
            let sw = GLsizei(AmbientMetalRenderer.sampleWidth)
            let sh = GLsizei(AmbientMetalRenderer.sampleHeight)
            glGenTextures(1, &sampleTex)
            glBindTexture(GLenum(GL_TEXTURE_2D), sampleTex)
            glTexImage2D(GLenum(GL_TEXTURE_2D), 0, GL_RGBA8, sw, sh, 0, GLenum(GL_RGBA), GLenum(GL_UNSIGNED_BYTE), nil)
            glTexParameteri(GLenum(GL_TEXTURE_2D), GLenum(GL_TEXTURE_MIN_FILTER), GL_LINEAR)
            glTexParameteri(GLenum(GL_TEXTURE_2D), GLenum(GL_TEXTURE_MAG_FILTER), GL_LINEAR)

            glGenFramebuffers(1, &sampleFBO)
            glBindFramebuffer(GLenum(GL_FRAMEBUFFER), sampleFBO)
            glFramebufferTexture2D(GLenum(GL_FRAMEBUFFER), GLenum(GL_COLOR_ATTACHMENT0), GLenum(GL_TEXTURE_2D), sampleTex, 0)
            glBindFramebuffer(GLenum(GL_FRAMEBUFFER), 0)
        }

        var initParams = mpv_opengl_init_params(
            get_proc_address: getMPVProcAddress,
            get_proc_address_ctx: nil
        )
        let apiType = strdup(MPV_RENDER_API_TYPE_OPENGL)
        defer { free(apiType) }

        var createdContext: OpaquePointer?
        let rc: Int32 = withUnsafeMutablePointer(to: &initParams) { initPtr in
            var params: [mpv_render_param] = [
                mpv_render_param(type: MPV_RENDER_PARAM_API_TYPE, data: apiType),
                mpv_render_param(type: MPV_RENDER_PARAM_OPENGL_INIT_PARAMS, data: initPtr),
                mpv_render_param(type: MPV_RENDER_PARAM_INVALID, data: nil)
            ]
            return params.withUnsafeMutableBufferPointer { buf in
                mpv_render_context_create(&createdContext, mpv, buf.baseAddress)
            }
        }

        if rc >= 0, let createdContext {
            self.renderContext = createdContext
            NSLog("Vyro: mpv_render_context_create succeeded")
            let selfPtr = Unmanaged.passUnretained(self).toOpaque()
            mpv_render_context_set_update_callback(createdContext, { userData in
                guard let userData else { return }
                let layer = Unmanaged<MPVOpenGLLayer>.fromOpaque(userData).takeUnretainedValue()
                DispatchQueue.main.async { [weak layer] in
                    guard let layer, !layer.isTornDown, !layer.isTransitioningFullScreen else { return }
                    layer.setNeedsDisplay()
                }
            }, selfPtr)
            // Fire any deferred loadfile now that vo/libmpv has a valid render context!
            let eng = self.engine
            DispatchQueue.main.async {
                eng?.markRenderContextReady()
            }
        } else {
            NSLog("Vyro: mpv_render_context_create FAILED rc=%d", rc)
        }
    }

    override func canDraw(
        inCGLContext ctx: CGLContextObj,
        pixelFormat pf: CGLPixelFormatObj,
        forLayerTime t: CFTimeInterval,
        displayTime ts: UnsafePointer<CVTimeStamp>?
    ) -> Bool {
        guard !isTornDown, !isTransitioningFullScreen else { return false }
        ensureInitialized(in: ctx)
        guard !isTornDown, let renderContext else { return false }
        let flags = mpv_render_context_update(renderContext)
        let needsFrame = (flags & UInt64(MPV_RENDER_UPDATE_FRAME.rawValue)) != 0
        if needsFrame || forceRedraw {
            return true
        }
        return false
    }

    override func draw(
        inCGLContext ctx: CGLContextObj,
        pixelFormat pf: CGLPixelFormatObj,
        forLayerTime t: CFTimeInterval,
        displayTime ts: UnsafePointer<CVTimeStamp>?
    ) {
        renderLock.lock()
        defer { renderLock.unlock() }
        guard !isTornDown else { return }

        CGLSetCurrentContext(ctx)
        ensureInitialized(in: ctx)
        guard let renderContext else { return }

        // Skip GL work during Space/fullscreen transition so AppKit never stalls for 10+ seconds.
        if isTransitioningFullScreen {
            glClearColor(0, 0, 0, 1)
            glClear(GLbitfield(GL_COLOR_BUFFER_BIT))
            super.draw(inCGLContext: ctx, pixelFormat: pf, forLayerTime: t, displayTime: ts)
            return
        }

        // Read the REAL framebuffer bound by Core Animation.
        var currentFBO: GLint = 0
        glGetIntegerv(GLenum(GL_FRAMEBUFFER_BINDING), &currentFBO)

        // Compute true backing pixel size from layer bounds (GL_VIEWPORT can be stale).
        let scale = max(1.0, contentsScale)
        let width = Int32(max(1, (bounds.width * scale).rounded()))
        let height = Int32(max(1, (bounds.height * scale).rounded()))

        glViewport(0, 0, width, height)
        glClearColor(0, 0, 0, 0)
        glClear(GLbitfield(GL_COLOR_BUFFER_BIT))

        var fbo = mpv_opengl_fbo(fbo: currentFBO, w: width, h: height, internal_format: 0)
        var flipY: Int32 = 1

        let renderRC: Int32 = withUnsafeMutablePointer(to: &fbo) { fboPtr in
            withUnsafeMutablePointer(to: &flipY) { flipPtr in
                var params: [mpv_render_param] = [
                    mpv_render_param(type: MPV_RENDER_PARAM_OPENGL_FBO, data: fboPtr),
                    mpv_render_param(type: MPV_RENDER_PARAM_FLIP_Y, data: flipPtr),
                    mpv_render_param(type: MPV_RENDER_PARAM_INVALID, data: nil)
                ]
                return params.withUnsafeMutableBufferPointer { buf in
                    mpv_render_context_render(renderContext, buf.baseAddress)
                }
            }
        }

        if !didLogFirstDraw {
            didLogFirstDraw = true
            let glErr = glGetError()
            NSLog("Vyro/GL first draw: bounds=(%.0f x %.0f) scale=%.1f px=(%d x %d) fbo=%d rc=%d glErr=%u vid=%dx%d",
                  bounds.width, bounds.height, scale, width, height, currentFBO, renderRC, glErr,
                  engine?.videoWidth ?? 0, engine?.videoHeight ?? 0)
        }

        let wasForced = forceRedraw
        forceRedraw = false

        // Instant single-pass GPU blit for Ambient Mode (skipped during fullscreen transitions).
        // When redrawing after a resize/fullscreen transition (even while paused), sample immediately.
        if !isTransitioningFullScreen, let ambientRenderer, ambientRenderer.isEnabled, sampleFBO != 0 {
            let now = Date.timeIntervalSinceReferenceDate
            if wasForced || (now - lastSampleTime) >= 0.030 {
                lastSampleTime = now
                blitAmbientSample(
                    fromFBO: currentFBO,
                    srcWidth: width,
                    srcHeight: height,
                    ambientRenderer: ambientRenderer
                )
            }
        }

        super.draw(inCGLContext: ctx, pixelFormat: pf, forLayerTime: t, displayTime: ts)
        mpv_render_context_report_swap(renderContext)
    }

    private func blitAmbientSample(
        fromFBO: GLint,
        srcWidth: GLint,
        srcHeight: GLint,
        ambientRenderer: AmbientMetalRenderer
    ) {
        let sw = GLint(AmbientMetalRenderer.sampleWidth)
        let sh = GLint(AmbientMetalRenderer.sampleHeight)

        glBindFramebuffer(GLenum(GL_READ_FRAMEBUFFER), GLuint(max(0, fromFBO)))
        glBindFramebuffer(GLenum(GL_DRAW_FRAMEBUFFER), sampleFBO)
        if fromFBO != 0 {
            glReadBuffer(GLenum(GL_COLOR_ATTACHMENT0))
        }
        glDrawBuffer(GLenum(GL_COLOR_ATTACHMENT0))
        glBlitFramebuffer(
            0, 0, srcWidth, srcHeight,
            0, 0, sw, sh,
            GLbitfield(GL_COLOR_BUFFER_BIT),
            GLenum(GL_LINEAR)
        )
        let blitErr = glGetError()

        glBindFramebuffer(GLenum(GL_READ_FRAMEBUFFER), sampleFBO)
        glReadBuffer(GLenum(GL_COLOR_ATTACHMENT0))
        glPixelStorei(GLenum(GL_PACK_ALIGNMENT), 1)
        sampleBuffer.withUnsafeMutableBytes { raw in
            glReadPixels(0, 0, sw, sh, GLenum(GL_RGBA), GLenum(GL_UNSIGNED_BYTE), raw.baseAddress)
        }
        if !didLogFirstDraw || blitErr != 0 {
            NSLog("Vyro/Blit: fromFBO=%d src=%dx%d blitErr=%u samplePx0=(%u,%u,%u,%u) mid=(%u,%u,%u,%u)",
                  fromFBO, srcWidth, srcHeight, blitErr,
                  sampleBuffer[0], sampleBuffer[1], sampleBuffer[2], sampleBuffer[3],
                  sampleBuffer[(Int(sh)/2 * Int(sw) + Int(sw)/2)*4],
                  sampleBuffer[(Int(sh)/2 * Int(sw) + Int(sw)/2)*4 + 1],
                  sampleBuffer[(Int(sh)/2 * Int(sw) + Int(sw)/2)*4 + 2],
                  sampleBuffer[(Int(sh)/2 * Int(sw) + Int(sw)/2)*4 + 3])
        }

        // Always restore original framebuffer binding and viewport.
        glBindFramebuffer(GLenum(GL_FRAMEBUFFER), GLuint(max(0, fromFBO)))
        glViewport(0, 0, srcWidth, srcHeight)

        sampleBuffer.withUnsafeBufferPointer { buf in
            if let base = buf.baseAddress {
                // flipVertically: false — glBlitFramebuffer preserves currentFBO's orientation (already flipY=1).
                ambientRenderer.ingestFrameRGBA(base, width: Int(sw), height: Int(sh), flipVertically: false)
            }
        }
    }

    func requestImmediateRedraw(resetAmbientSample: Bool = false) {
        forceRedraw = true
        if resetAmbientSample {
            lastSampleTime = 0
        }
        if !isTransitioningFullScreen {
            setNeedsDisplay()
        }
    }

    func tearDown() {
        renderLock.lock()
        defer { renderLock.unlock() }
        guard !isTornDown else { return }
        isTornDown = true
        if let ctx = renderContext {
            mpv_render_context_set_update_callback(ctx, nil, nil)
            mpv_render_context_free(ctx)
            renderContext = nil
            engine?.markRenderContextDestroyed()
        }
        if sampleFBO != 0 { glDeleteFramebuffers(1, &sampleFBO); sampleFBO = 0 }
        if sampleTex != 0 { glDeleteTextures(1, &sampleTex); sampleTex = 0 }
    }

    deinit {
        tearDown()
    }
}

/// Pure layer-backed NSView using `makeBackingLayer()` for reliable CAOpenGLLayer display timing.
public final class MPVHostView: NSView {
    private let glLayer = MPVOpenGLLayer()
    private var lastBounds: NSRect = .zero
    public var onDropURL: ((URL) -> Void)?
    public var onMouseMoved: (() -> Void)?
    public var onDoubleClick: (() -> Void)?

    public init(engine: MPVEngine, ambientRenderer: AmbientMetalRenderer) {
        glLayer.engine = engine
        glLayer.ambientRenderer = ambientRenderer
        super.init(frame: .zero)
        self.wantsLayer = true
        self.layerContentsRedrawPolicy = .duringViewResize
        registerForDraggedTypes([.fileURL])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    public override func makeBackingLayer() -> CALayer {
        glLayer
    }

    public override var wantsUpdateLayer: Bool {
        false
    }

    public override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        window?.acceptsMouseMovedEvents = true
        if let scale = window?.backingScaleFactor {
            glLayer.contentsScale = scale
        }
        glLayer.setNeedsDisplay()
    }

    public override func layout() {
        super.layout()
        let boundsChanged = bounds != lastBounds
        lastBounds = bounds
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        glLayer.frame = bounds
        if let scale = window?.backingScaleFactor {
            glLayer.contentsScale = scale
        }
        CATransaction.commit()
        if boundsChanged && !glLayer.isTransitioningFullScreen {
            glLayer.requestImmediateRedraw(resetAmbientSample: true)
        }
    }

    public func setTransitioningFullScreen(_ transitioning: Bool) {
        let changed = glLayer.isTransitioningFullScreen != transitioning
        if changed {
            NSLog("Vyro/GL: transitioningFullScreen=%d bounds=%@ superlayer=%d hidden=%d",
                  transitioning ? 1 : 0,
                  NSStringFromRect(glLayer.bounds),
                  glLayer.superlayer != nil ? 1 : 0,
                  glLayer.isHidden ? 1 : 0)
        }
        glLayer.isTransitioningFullScreen = transitioning
        if changed && !transitioning {
            glLayer.requestImmediateRedraw(resetAmbientSample: true)
        }
    }

    public override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        if let scale = window?.backingScaleFactor {
            glLayer.contentsScale = scale
        }
        if !glLayer.isTransitioningFullScreen {
            glLayer.requestImmediateRedraw(resetAmbientSample: false)
        }
    }

    public override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for area in trackingAreas { removeTrackingArea(area) }
        addTrackingArea(
            NSTrackingArea(
                rect: bounds,
                options: [.mouseMoved, .activeInKeyWindow, .inVisibleRect],
                owner: self,
                userInfo: nil
            )
        )
    }

    public override func mouseMoved(with event: NSEvent) {
        onMouseMoved?()
    }

    public override func mouseDown(with event: NSEvent) {
        onMouseMoved?()
        if event.clickCount == 2 {
            onDoubleClick?()
        }
    }

    public override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        .copy
    }

    public override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        guard let urls = sender.draggingPasteboard.readObjects(forClasses: [NSURL.self]) as? [URL],
              let first = urls.first else {
            return false
        }
        onDropURL?(first)
        return true
    }

    public func tearDown() {
        glLayer.tearDown()
    }

    deinit {
        glLayer.tearDown()
    }
}

public struct MPVVideoLayerView: NSViewRepresentable {
    public let engine: MPVEngine
    public let ambientRenderer: AmbientMetalRenderer
    public let onDropURL: (URL) -> Void
    public let onMouseMoved: () -> Void
    public let onDoubleClick: () -> Void
    public var isTransitioningFullScreen: Bool

    public init(
        engine: MPVEngine,
        ambientRenderer: AmbientMetalRenderer,
        isTransitioningFullScreen: Bool = false,
        onDropURL: @escaping (URL) -> Void,
        onMouseMoved: @escaping () -> Void,
        onDoubleClick: @escaping () -> Void = {}
    ) {
        self.engine = engine
        self.ambientRenderer = ambientRenderer
        self.isTransitioningFullScreen = isTransitioningFullScreen
        self.onDropURL = onDropURL
        self.onMouseMoved = onMouseMoved
        self.onDoubleClick = onDoubleClick
    }

    public func makeNSView(context: Context) -> MPVHostView {
        let view = MPVHostView(engine: engine, ambientRenderer: ambientRenderer)
        view.setTransitioningFullScreen(isTransitioningFullScreen)
        view.onDropURL = onDropURL
        view.onMouseMoved = onMouseMoved
        view.onDoubleClick = onDoubleClick
        return view
    }

    public func updateNSView(_ nsView: MPVHostView, context: Context) {
        nsView.setTransitioningFullScreen(isTransitioningFullScreen)
        nsView.onDropURL = onDropURL
        nsView.onMouseMoved = onMouseMoved
        nsView.onDoubleClick = onDoubleClick
    }

    public static func dismantleNSView(_ nsView: MPVHostView, coordinator: ()) {
        NSLog("Vyro/GL: dismantleNSView called")
        nsView.tearDown()
    }
}
