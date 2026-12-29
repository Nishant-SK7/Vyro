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
    private var samplePBOs: [GLuint] = [0, 0]
    private var pboIndex: Int = 0
    private var pboPrimed: Bool = false
    private var sampleBuffer = [UInt8](
        repeating: 0,
        count: AmbientMetalRenderer.sampleWidth * AmbientMetalRenderer.sampleHeight * 4
    )
    private var lastSampleTime: TimeInterval = 0
    private var didLogFirstDraw = false
    private var lastDrawnBounds: CGSize = .zero
    private var isTornDown = false
    var isTransitioningFullScreen = false
    var isAnimatingFrame = false
    var forceRedraw = false
    var forceSyncAmbient = false
    private let renderLock = NSRecursiveLock()

    override init() {
        super.init()
        self.isOpaque = false
        // Preserve aspect ratio during live resize / minimize / maximize / fullscreen animations
        // so Core Animation never stretches the cached frame to all edges of the screen.
        self.contentsGravity = .resizeAspect
        self.masksToBounds = true
        // Offload layer backing-store compositing asynchronously so video playback doesn't choke UI drags.
        self.drawsAsynchronously = true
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

            let byteCount = Int(sw) * Int(sh) * 4
            glGenBuffers(2, &samplePBOs)
            for pbo in samplePBOs {
                glBindBuffer(GLenum(GL_PIXEL_PACK_BUFFER), pbo)
                glBufferData(GLenum(GL_PIXEL_PACK_BUFFER), byteCount, nil, GLenum(GL_STREAM_READ))
            }
            glBindBuffer(GLenum(GL_PIXEL_PACK_BUFFER), 0)
            pboPrimed = false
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
        let boundsChanged = abs(bounds.width - lastDrawnBounds.width) > 0.5 ||
                            abs(bounds.height - lastDrawnBounds.height) > 0.5
        if needsFrame || boundsChanged || forceRedraw {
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
        // CRITICAL: Never block the main thread waiting for the frame's target presentation time
        // (defaults to 1, which sleeps the main thread in _pthread_cond_wait and stutters all UI drags!).
        var blockForTargetTime: Int32 = 0

        let renderRC: Int32 = withUnsafeMutablePointer(to: &fbo) { fboPtr in
            withUnsafeMutablePointer(to: &flipY) { flipPtr in
                withUnsafeMutablePointer(to: &blockForTargetTime) { blockPtr in
                    var params: [mpv_render_param] = [
                        mpv_render_param(type: MPV_RENDER_PARAM_OPENGL_FBO, data: fboPtr),
                        mpv_render_param(type: MPV_RENDER_PARAM_FLIP_Y, data: flipPtr),
                        mpv_render_param(type: MPV_RENDER_PARAM_BLOCK_FOR_TARGET_TIME, data: blockPtr),
                        mpv_render_param(type: MPV_RENDER_PARAM_INVALID, data: nil)
                    ]
                    return params.withUnsafeMutableBufferPointer { buf in
                        mpv_render_context_render(renderContext, buf.baseAddress)
                    }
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

        let wasSyncAmbient = forceSyncAmbient
        lastDrawnBounds = bounds.size
        forceRedraw = false
        forceSyncAmbient = false

        // Instant non-blocking GPU blit for Ambient Mode (double-buffered PBO avoids main-thread GPU stalls).
        // Skip during fullscreen/resize animations so frame pacing stays locked to vsync.
        if !isTransitioningFullScreen, !isAnimatingFrame, let ambientRenderer, ambientRenderer.isEnabled, sampleFBO != 0 {
            let now = Date.timeIntervalSinceReferenceDate
            if wasSyncAmbient || (now - lastSampleTime) >= 0.032 {
                lastSampleTime = now
                blitAmbientSample(
                    fromFBO: currentFBO,
                    srcWidth: width,
                    srcHeight: height,
                    ambientRenderer: ambientRenderer,
                    synchronous: wasSyncAmbient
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
        ambientRenderer: AmbientMetalRenderer,
        synchronous: Bool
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
        glBindFramebuffer(GLenum(GL_READ_FRAMEBUFFER), sampleFBO)
        glReadBuffer(GLenum(GL_COLOR_ATTACHMENT0))
        glPixelStorei(GLenum(GL_PACK_ALIGNMENT), 1)

        var hasSample = false
        if synchronous || samplePBOs[0] == 0 {
            // One-shot immediate readback for paused transitions/toggles.
            glBindBuffer(GLenum(GL_PIXEL_PACK_BUFFER), 0)
            sampleBuffer.withUnsafeMutableBytes { raw in
                glReadPixels(0, 0, sw, sh, GLenum(GL_RGBA), GLenum(GL_UNSIGNED_BYTE), raw.baseAddress)
            }
            pboPrimed = false
            hasSample = true
        } else {
            // Async double-buffered PBO: kick off GPU->PBO transfer on writePBO, read finished readPBO.
            let writeIdx = pboIndex
            let readIdx = 1 - pboIndex
            pboIndex = readIdx

            glBindBuffer(GLenum(GL_PIXEL_PACK_BUFFER), samplePBOs[writeIdx])
            glReadPixels(0, 0, sw, sh, GLenum(GL_RGBA), GLenum(GL_UNSIGNED_BYTE), nil)

            if pboPrimed {
                glBindBuffer(GLenum(GL_PIXEL_PACK_BUFFER), samplePBOs[readIdx])
                if let ptr = glMapBuffer(GLenum(GL_PIXEL_PACK_BUFFER), GLenum(GL_READ_ONLY)) {
                    sampleBuffer.withUnsafeMutableBytes { raw in
                        if let dst = raw.baseAddress {
                            memcpy(dst, ptr, Int(sw) * Int(sh) * 4)
                        }
                    }
                    glUnmapBuffer(GLenum(GL_PIXEL_PACK_BUFFER))
                    hasSample = true
                }
            } else {
                pboPrimed = true
            }
            glBindBuffer(GLenum(GL_PIXEL_PACK_BUFFER), 0)
        }

        // Always restore original framebuffer binding and viewport.
        glBindFramebuffer(GLenum(GL_FRAMEBUFFER), GLuint(max(0, fromFBO)))
        glViewport(0, 0, srcWidth, srcHeight)

        if hasSample {
            sampleBuffer.withUnsafeBufferPointer { buf in
                if let base = buf.baseAddress {
                    // flipVertically: false — glBlitFramebuffer preserves currentFBO's orientation (already flipY=1).
                    ambientRenderer.ingestFrameRGBA(base, width: Int(sw), height: Int(sh), flipVertically: false)
                }
            }
        }
    }

    func requestImmediateRedraw(resetAmbientSample: Bool = false) {
        forceRedraw = true
        if resetAmbientSample {
            forceSyncAmbient = true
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
        if samplePBOs[0] != 0 || samplePBOs[1] != 0 {
            glDeleteBuffers(2, &samplePBOs)
            samplePBOs = [0, 0]
            pboPrimed = false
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
        if boundsChanged && !glLayer.isTransitioningFullScreen && !glLayer.isAnimatingFrame {
            // Re-render video crisply without stalling animations on synchronous Ambient readback.
            glLayer.requestImmediateRedraw(resetAmbientSample: false)
        }
    }

    public func setAnimatingFrame(_ animating: Bool) {
        let changed = glLayer.isAnimatingFrame != animating
        glLayer.isAnimatingFrame = animating
        if changed && !animating && !glLayer.isTransitioningFullScreen {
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

    public override var mouseDownCanMoveWindow: Bool { false }

    public override func mouseDown(with event: NSEvent) {
        onMouseMoved?()
        if event.clickCount == 2 {
            onDoubleClick?()
            return
        }
        // Allow dragging the borderless player window by dragging anywhere on the video (when not fullscreen).
        if let window, !window.styleMask.contains(.fullScreen) {
            let isFilling = window.screen.map { screen in
                window.frame.width >= screen.frame.width - 8 &&
                (window.frame.height >= screen.frame.height - 8 || window.frame.height >= screen.visibleFrame.height - 8)
            } ?? false
            if !isFilling {
                window.performDrag(with: event)
            }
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

    public func requestAmbientRedraw() {
        glLayer.requestImmediateRedraw(resetAmbientSample: true)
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
    public var isAnimatingFrame: Bool
    public var isAmbientEnabled: Bool
    public var refreshToken: Int

    public final class Coordinator {
        var lastAmbientEnabled: Bool = false
        var lastRefreshToken: Int = 0
    }

    public init(
        engine: MPVEngine,
        ambientRenderer: AmbientMetalRenderer,
        isTransitioningFullScreen: Bool = false,
        isAnimatingFrame: Bool = false,
        isAmbientEnabled: Bool = false,
        refreshToken: Int = 0,
        onDropURL: @escaping (URL) -> Void,
        onMouseMoved: @escaping () -> Void,
        onDoubleClick: @escaping () -> Void = {}
    ) {
        self.engine = engine
        self.ambientRenderer = ambientRenderer
        self.isTransitioningFullScreen = isTransitioningFullScreen
        self.isAnimatingFrame = isAnimatingFrame
        self.isAmbientEnabled = isAmbientEnabled
        self.refreshToken = refreshToken
        self.onDropURL = onDropURL
        self.onMouseMoved = onMouseMoved
        self.onDoubleClick = onDoubleClick
    }

    public func makeCoordinator() -> Coordinator {
        let c = Coordinator()
        c.lastAmbientEnabled = isAmbientEnabled
        c.lastRefreshToken = refreshToken
        return c
    }

    public func makeNSView(context: Context) -> MPVHostView {
        let view = MPVHostView(engine: engine, ambientRenderer: ambientRenderer)
        view.setTransitioningFullScreen(isTransitioningFullScreen)
        view.setAnimatingFrame(isAnimatingFrame)
        view.onDropURL = onDropURL
        view.onMouseMoved = onMouseMoved
        view.onDoubleClick = onDoubleClick
        return view
    }

    public func updateNSView(_ nsView: MPVHostView, context: Context) {
        nsView.setTransitioningFullScreen(isTransitioningFullScreen)
        nsView.setAnimatingFrame(isAnimatingFrame)
        nsView.onDropURL = onDropURL
        nsView.onMouseMoved = onMouseMoved
        nsView.onDoubleClick = onDoubleClick
        // When Ambient Mode is turned back on while paused, or a fullscreen animation finishes, sample immediately once.
        let ambientTurnedOn = isAmbientEnabled && !context.coordinator.lastAmbientEnabled
        let tokenChanged = refreshToken != context.coordinator.lastRefreshToken
        if !isAnimatingFrame && (ambientTurnedOn || tokenChanged) {
            nsView.requestAmbientRedraw()
        }
        context.coordinator.lastAmbientEnabled = isAmbientEnabled
        context.coordinator.lastRefreshToken = refreshToken
    }

    public static func dismantleNSView(_ nsView: MPVHostView, coordinator: Coordinator) {
        NSLog("Vyro/GL: dismantleNSView called")
        nsView.tearDown()
    }
}
