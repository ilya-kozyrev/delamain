// CityRenderer: one per visible view: the CAMetalLayer, the render targets and the pass graph of METAL-PORT.md, section 3.2.
// S1 is the skeleton: the pass order, targets and ring are the city's, and the drawn content is the probe's test card.
import AppKit
import ImageIO
import Metal
import QuartzCore

/// `ProbeU` in Probe.metal.
struct ProbeUniforms {
    var size = SIMD2<Float>(0, 0)
    var time: Float = 0, emission: Float = 0
    var counter: UInt32 = 0
}

/// One ring slot's layout (section 3.1): everything that changes per frame. The painter streams share one budget, as in painter.js.
enum RingLayout {
    static let viewGlow = 0, viewMain = 32, probeGlow = 64, probeMain = 88
    static let windows = 256
    static let traffic = windows + CityCounts.windows * 16
    static let lift = traffic + CityCounts.roads * 4
    static let painter = (lift + CityCounts.buildings * 4 + 15) & ~15
    static let painterBytes = CityCounts.painterMaxVertices * 40
    static let slotBytes = painter + painterBytes
    static let slots = 3
}

/// What one renderer reports with the next /state poll; the numbers cover the time since the previous poll.
struct RenderReport {
    var instance: Int, visible: Bool, occlusion: String
    var fps = 0.0, encodeMs = 0.0, gpuMs = 0.0, vertices = 0, drawable = "0x0"
    var waits: [Double] = [], frames = 0, dropped = 0, gpuErrors = 0
}

/// When to dump a frame: on the wall clock's 15 s boundaries, so a screenshot taken by the verify script lands on the same one.
/// The counter on the card holds still for `freeze` seconds after a dump, so the screenshot and the PNG show the same number.
struct DumpClock {
    static let period = 15.0, freeze = 2.0
    private var bucket: Int?
    private(set) var frozenUntil = 0.0, frozenValue: UInt32 = 0

    mutating func due(wall: Double, frame: UInt32) -> Bool {
        let b = Int(floor(wall / DumpClock.period))
        defer { bucket = b }
        guard let last = bucket, b != last else { return false }
        frozenUntil = wall + DumpClock.freeze
        frozenValue = frame
        return true
    }

    func shown(wall: Double, frame: UInt32) -> UInt32 { wall < frozenUntil ? frozenValue : frame }
}

/// The S1 overlay: Core Animation text over the Metal layer, with the same counter the Metal digits draw.
final class ProbeHUD: HUDProvider {
    var counter: UInt32 = 0, info = "", instance = 0
    /// S2 `scene=static`: a small corner label over the city instead of the card's large counter.
    var staticCity = false
    private var title: TextL!, count: TextL!, detail: TextL!
    private var size = CGSize.zero

    func attach(to root: CALayer, scale: CGFloat, isPreview: Bool) {
        let ink = Pal.ink.cg()
        title = text(root, scale: scale, color: ink, align: .left)
        count = text(root, scale: scale, color: ink, align: .left)
        detail = text(root, scale: scale, color: ink, align: .left)
    }

    func layout(size: CGSize, scale: CGFloat) { self.size = size }

    func update(frame: SimFrame, now: Double) {
        let u = max(0.6, min(size.width / 1728, 1.4))
        if staticCity {
            title.set("DELAMAIN METAL  static city  view \(instance)", 13 * u)
            title.place(20 * u, baseline: 28 * u, align: 0)
            count.set(String(format: "frame %08u", counter), 12 * u)
            count.place(20 * u, baseline: 46 * u, align: 0)
            detail.set(info, 11 * u)
            detail.place(20 * u, baseline: 62 * u, align: 0)
            return
        }
        title.set("DELAMAIN METAL PROBE  view \(instance)", 22 * u)
        title.place(28 * u, baseline: 46 * u, align: 0)
        count.set(String(format: "CA overlay frame %08u", counter), 34 * u)
        count.place(28 * u, baseline: 92 * u, align: 0)
        detail.set(info, 18 * u)
        detail.place(28 * u, baseline: 124 * u, align: 0)
    }
}

final class CityRenderer {
    let instance: Int
    let layer = CAMetalLayer()
    let overlay = CALayer()                 // unflipped root of the CA text, so render(in:) reads it as the screen shows it
    private let hudRoot = CALayer()         // flipped: origin top-left, as HUDProvider promises
    private let runtime: CityRuntime
    private let probe: ProbeAssets
    private let device: MTLDevice, queue: MTLCommandQueue
    private let dumping: Bool
    private var hud: HUDProvider
    private var hudGeneration: Int
    private let isPreview: Bool
    private let inflight = DispatchSemaphore(value: RingLayout.slots)

    private var ring: MTLBuffer?, slot = 0
    private var glow, temp, wide, glowDepth, msaa, depth: MTLTexture?
    private var size = CGSize.zero, scale: CGFloat = 1

    private var counter: UInt32 = 0
    private var dumpClock = DumpClock()
    private var dumpSerial = 0
    private var pendingDump: String?
    /// path, the counter shown, the frame's `now` (ms on the CityRuntime clock): a test renders the same moment to compare
    var onDumpWritten: ((String, UInt32, Double) -> Void)?

    // main thread only; the GPU's completion handler hops here
    private var visible = false, occlusion = "none"
    private var frames = 0, windowStart = CACurrentMediaTime(), waits: [Double] = [], encodeMs = 0.0, gpuMs = 0.0, gpuSamples = 0
    private var dropped = 0, gpuErrors = 0, vertices = 0
    private(set) var drawablesRequested = 0
    private(set) var lastCounterShown: UInt32 = 0

    init(instance: Int, runtime: CityRuntime, device: MTLDevice, queue: MTLCommandQueue, probe: ProbeAssets, diagnostics: Bool, isPreview: Bool, scale: CGFloat) {
        self.instance = instance; self.runtime = runtime; self.device = device; self.queue = queue; self.probe = probe
        dumping = diagnostics
        hud = runtime.makeHUD?() ?? ProbeHUD()
        hudGeneration = runtime.liveGeneration
        self.isPreview = isPreview
        layer.device = device
        layer.pixelFormat = .bgra8Unorm                                              // section 3.5: blend in encoded values, as WebGL
        layer.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
        layer.framebufferOnly = !diagnostics                                         // the blit dump reads the drawable
        layer.presentsWithTransaction = true
        layer.allowsNextDrawableTimeout = true
        layer.maximumDrawableCount = 3
        layer.isOpaque = true
        layer.delegate = NoAnim.shared
        overlay.delegate = NoAnim.shared
        hudRoot.delegate = NoAnim.shared
        hudRoot.isGeometryFlipped = true
        overlay.addSublayer(hudRoot)
        hud.attach(to: hudRoot, scale: scale, isPreview: isPreview)
    }

    func install(in root: CALayer) {
        root.addSublayer(layer)
        root.addSublayer(overlay)
    }

    func uninstall() {
        layer.removeFromSuperlayer()
        overlay.removeFromSuperlayer()
    }

    func resize(_ newSize: CGSize, scale newScale: CGFloat) {
        guard newSize != size || newScale != scale else { return }
        size = newSize; scale = newScale
        CATransaction.begin(); CATransaction.setDisableActions(true)
        let r = CGRect(origin: .zero, size: newSize)
        layer.frame = r; layer.contentsScale = newScale
        layer.drawableSize = CGSize(width: newSize.width * newScale, height: newSize.height * newScale)
        overlay.frame = r; hudRoot.frame = r
        hud.layout(size: newSize, scale: newScale)
        CATransaction.commit()
        msaa = nil; depth = nil   // sized by the drawable; rebuilt on the next frame
    }

    /// Frees the ring and the targets when the show stops; the next frame rebuilds them.
    func releaseFrameResources() {
        ring = nil; glow = nil; temp = nil; wide = nil; glowDepth = nil; msaa = nil; depth = nil
    }

    /// The last nextDrawable wait in ms, infinity when none came: the view backs off from a screen that does not take frames.
    private(set) var lastWaitMs = 0.0

    func note(visible: Bool, occlusion: String) { self.visible = visible; self.occlusion = occlusion }

    func requestDump(path: String) { pendingDump = path }

    func takeStats() -> RenderReport {
        let now = CACurrentMediaTime(), span = max(0.001, now - windowStart)
        let d = layer.drawableSize
        let r = RenderReport(instance: instance, visible: visible, occlusion: occlusion, fps: Double(frames) / span,
                             encodeMs: frames > 0 ? encodeMs / Double(frames) : 0, gpuMs: gpuSamples > 0 ? gpuMs / Double(gpuSamples) : 0,
                             vertices: vertices, drawable: "\(Int(d.width))x\(Int(d.height))", waits: waits, frames: Int(counter),
                             dropped: dropped, gpuErrors: gpuErrors)
        frames = 0; windowStart = now; waits.removeAll(); encodeMs = 0; gpuMs = 0; gpuSamples = 0; dropped = 0; gpuErrors = 0
        return r
    }

    // ---- targets -----------------------------------------------------------------------------------------------------------
    private func target(_ format: MTLPixelFormat, _ w: Int, _ h: Int, samples: Int = 1, memoryless: Bool, read: Bool = false) -> MTLTexture? {
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: w, height: h, mipmapped: false)
        d.textureType = samples > 1 ? .type2DMultisample : .type2D
        d.sampleCount = samples
        d.usage = read ? [.renderTarget, .shaderRead] : .renderTarget
        d.storageMode = memoryless && device.supportsFamily(.apple1) ? .memoryless : .private
        return device.makeTexture(descriptor: d)
    }

    private func ensureTargets(_ w: Int, _ h: Int) -> Bool {
        if glow == nil {
            glow = target(.rgba8Unorm, 960, 540, memoryless: false, read: true)
            temp = target(.rgba8Unorm, 960, 540, memoryless: false, read: true)
            wide = target(.rgba8Unorm, 960, 540, memoryless: false, read: true)
            glowDepth = target(.depth16Unorm, 960, 540, memoryless: true)
        }
        if msaa == nil || msaa?.width != w || msaa?.height != h {
            msaa = target(.bgra8Unorm, w, h, samples: 4, memoryless: true)
            depth = target(.depth32Float, w, h, samples: 4, memoryless: true)
        }
        if ring == nil { ring = device.makeBuffer(length: RingLayout.slotBytes * RingLayout.slots, options: .storageModeShared) }
        return glow != nil && temp != nil && wide != nil && glowDepth != nil && msaa != nil && depth != nil && ring != nil
    }

    // ---- one frame -----------------------------------------------------------------------------------------------------
    /// Draws one frame. The caller has checked that the view is visible: nextDrawable may otherwise wait a second on the main thread.
    func draw(_ frame: SimFrame, wall: Double) {
        lastWaitMs = 0   // a frame dropped before nextDrawable measured nothing
        guard inflight.wait(timeout: .now()) == .success else { dropped += 1; return }
        drawablesRequested += 1
        let waitStart = CACurrentMediaTime()
        guard let drawable = layer.nextDrawable() else {
            waits.append((CACurrentMediaTime() - waitStart) * 1000)
            lastWaitMs = .infinity
            inflight.signal(); dropped += 1
            return
        }
        lastWaitMs = (CACurrentMediaTime() - waitStart) * 1000
        waits.append(lastWaitMs)
        if waits.count > 512 { waits.removeFirst(256) }

        let w = drawable.texture.width, h = drawable.texture.height
        guard ensureTargets(w, h), let ring, let cb = queue.makeCommandBuffer() else { inflight.signal(); dropped += 1; return }
        let encodeStart = CACurrentMediaTime()

        counter &+= 1
        var dumpPath = pendingDump
        pendingDump = nil
        if dumping, dumpClock.due(wall: wall, frame: counter), dumpPath == nil {
            dumpPath = (NSTemporaryDirectory() as NSString).appendingPathComponent("delamain-metal-p\(getpid())-v\(instance)-\(dumpSerial % 8).png")   // pid: tests of other worktrees share the temp dir
            dumpSerial += 1
        }
        let shown = dumping ? dumpClock.shown(wall: wall, frame: counter) : counter
        lastCounterShown = shown

        slot = (slot + 1) % RingLayout.slots
        let base = slot * RingLayout.slotBytes
        let camera = SIMD4<Float>(0, 0, 1.0 / 1800, 1.0 / 780)
        var viewGlow = ViewUniforms(camera: camera, time: frame.time, emission: 1)
        var viewMain = ViewUniforms(camera: camera, time: frame.time, emission: 0)
        let sizeF = SIMD2<Float>(Float(w), Float(h))
        var probeMain = ProbeUniforms(size: sizeF, time: frame.time, emission: 0, counter: shown)
        var probeGlow = ProbeUniforms(size: SIMD2<Float>(960, 540), time: frame.time, emission: 1, counter: shown)
        let bytes = ring.contents().advanced(by: base)
        memcpy(bytes + RingLayout.viewGlow, &viewGlow, MemoryLayout<ViewUniforms>.stride)
        memcpy(bytes + RingLayout.viewMain, &viewMain, MemoryLayout<ViewUniforms>.stride)
        memcpy(bytes + RingLayout.probeGlow, &probeGlow, MemoryLayout<ProbeUniforms>.stride)
        memcpy(bytes + RingLayout.probeMain, &probeMain, MemoryLayout<ProbeUniforms>.stride)
        frame.windowState.withUnsafeBytes { _ = memcpy(bytes + RingLayout.windows, $0.baseAddress!, $0.count) }
        frame.traffic.withUnsafeBytes { _ = memcpy(bytes + RingLayout.traffic, $0.baseAddress!, $0.count) }
        frame.lift.withUnsafeBytes { _ = memcpy(bytes + RingLayout.lift, $0.baseAddress!, $0.count) }
        var offset = RingLayout.painter
        let softOffset = offset
        offset = copyStream(frame.soft, to: bytes, at: offset)
        let sharpOffset = offset
        offset = copyStream(frame.sharp, to: bytes, at: offset)

        let pass = { (color: MTLTexture, resolve: MTLTexture?, depthTex: MTLTexture?, load: MTLLoadAction) -> MTLRenderCommandEncoder? in
            let d = MTLRenderPassDescriptor()
            d.colorAttachments[0].texture = color
            d.colorAttachments[0].resolveTexture = resolve
            d.colorAttachments[0].loadAction = load
            d.colorAttachments[0].storeAction = resolve != nil ? .multisampleResolve : .store
            d.colorAttachments[0].clearColor = MTLClearColorMake(0, 0, 0, 1)
            if let depthTex {
                d.depthAttachment.texture = depthTex
                d.depthAttachment.loadAction = .clear
                d.depthAttachment.storeAction = .dontCare
                d.depthAttachment.clearDepth = 1
            }
            return cb.makeRenderCommandEncoder(descriptor: d)
        }

        if let city = runtime.staticScene {
            // S2: the baked city at the home view of this screen, through the same encoder metal-frame uses
            let (vw, vh) = (Double(size.width), Double(size.height))
            // S8: the live city's camera (live.cameraView); S2: the home view of this screen
            let view = runtime.liveCity != nil ? frame.camera : StaticScene.homeCamera(width: vw, height: vh)
            let cam = StaticScene.cameraUniform(view, width: vw, height: vh)
            city.encode(cb: cb, targets: FrameTargets(glow: glow!, temp: temp!, wide: wide!, glowDepth: glowDepth!, msaa: msaa!, depth: depth!),
                        output: drawable.texture, frame: frame, seconds: frame.now / 1000, camera: cam,
                        ring: FrameRing(buffer: ring, base: base, softOffset: softOffset, sharpOffset: sharpOffset),
                        painter: runtime.painterPass, reduceMotion: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
        } else {
            // 1: glow, 960x540, without MSAA
            if let e = pass(glow!, nil, glowDepth, .clear) {
                e.setRenderPipelineState(probe.meshGlow)
                e.setDepthStencilState(probe.depthWrite)
                e.setVertexBuffer(probe.mesh, offset: 0, index: 0)
                e.setVertexBuffer(ring, offset: base + RingLayout.viewGlow, index: 1)
                e.setFragmentBuffer(ring, offset: base + RingLayout.viewGlow, index: 0)
                e.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: ProbeMesh.vertexCount)
                e.setRenderPipelineState(probe.squareGlow)
                e.setVertexBuffer(ring, offset: base + RingLayout.probeGlow, index: 0)
                e.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 6)
                runtime.painterPass?.encode(frame.soft, target: .glow, encoder: e, vertices: ring, offset: base + softOffset, uniforms: viewGlow)
                e.endEncoding()
            }

            // 2-5: blur
            func blur(_ source: MTLTexture, into destination: MTLTexture, _ dir: SIMD2<Float>) {
                guard let e = pass(destination, nil, nil, .dontCare) else { return }
                var d = dir
                e.setRenderPipelineState(probe.blur)
                e.setFragmentTexture(source, index: 0)
                e.setFragmentSamplerState(probe.sampler, index: 0)
                e.setFragmentBytes(&d, length: MemoryLayout<SIMD2<Float>>.stride, index: 0)
                e.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
                e.endEncoding()
            }
            blur(glow!, into: temp!, SIMD2<Float>(2.0 / 960, 0))
            blur(temp!, into: glow!, SIMD2<Float>(0, 2.0 / 540))
            blur(glow!, into: wide!, SIMD2<Float>(10.0 / 960, 0))
            blur(wide!, into: temp!, SIMD2<Float>(0, 10.0 / 540))

            // 6: the main pass, MSAA 4x, resolved into the drawable
            if let e = pass(msaa!, drawable.texture, depth, .clear) {
                e.setRenderPipelineState(probe.meshMain)
                e.setDepthStencilState(probe.depthWrite)
                e.setVertexBuffer(probe.mesh, offset: 0, index: 0)
                e.setVertexBuffer(ring, offset: base + RingLayout.viewMain, index: 1)
                e.setFragmentBuffer(ring, offset: base + RingLayout.viewMain, index: 0)
                e.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: ProbeMesh.vertexCount)

                e.setRenderPipelineState(probe.squareMain)
                e.setVertexBuffer(ring, offset: base + RingLayout.probeMain, index: 0)
                e.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 6)
                runtime.painterPass?.encode(frame.sharp, target: .main, encoder: e, vertices: ring, offset: base + sharpOffset, uniforms: viewMain)

                e.setDepthStencilState(probe.depthOff)
                e.setFragmentBuffer(ring, offset: base + RingLayout.probeMain, index: 0)
                e.setRenderPipelineState(probe.card)
                e.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
                e.setRenderPipelineState(probe.digits)
                e.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
                e.setRenderPipelineState(probe.combine)
                e.setFragmentSamplerState(probe.sampler, index: 0)
                e.setFragmentTexture(glow, index: 0)
                e.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
                e.setFragmentTexture(temp, index: 0)
                e.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
                e.endEncoding()
            }

        }

        // 7: the diagnostic read-back
        if let dumpPath { encodeDump(cb, drawable.texture, path: dumpPath, counter: shown, now: frame.now) }

        let drawn = runtime.staticScene.map { c in ["terrain", "city", "roads", "reflect", "ads"].reduce(0) { $0 + (c.city.counts[$1] ?? 0) } }
        vertices = (drawn ?? ProbeMesh.vertexCount) * 2 + 12 + frame.soft.vertexCount + frame.sharp.vertexCount
        encodeMs += (CACurrentMediaTime() - encodeStart) * 1000
        frames += 1

        cb.addCompletedHandler { [weak self, inflight] b in
            inflight.signal()
            let gpu = (b.gpuEndTime - b.gpuStartTime) * 1000, failed = b.status == .error
            DispatchQueue.main.async {
                guard let self else { return }
                self.gpuMs += gpu; self.gpuSamples += 1
                if failed { self.gpuErrors += 1 }
            }
        }

        // a rebuilt live city (a new show) brings a new state: the HUD follows it
        if hudGeneration != runtime.liveGeneration, let make = runtime.makeHUD {
            hudRoot.sublayers?.forEach { $0.removeFromSuperlayer() }
            hud = make(); hudGeneration = runtime.liveGeneration
            hud.attach(to: hudRoot, scale: scale, isPreview: isPreview)
            hud.layout(size: size, scale: scale)
        }
        // section 3.8: the labels and the Metal frame reach the screen together
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if let p = hud as? ProbeHUD {
            p.counter = shown
            p.instance = instance
            p.staticCity = runtime.staticScene != nil
            p.info = String(format: "%dx%d  t %.1f s  presentsWithTransaction", w, h, frame.time)
        }
        hud.update(frame: frame, now: frame.now)
        cb.commit()
        cb.waitUntilScheduled()
        drawable.present()
        CATransaction.commit()
    }

    private func copyStream(_ s: PainterStream, to bytes: UnsafeMutableRawPointer, at offset: Int) -> Int {
        let length = min(s.vertices.count * MemoryLayout<Float>.stride, RingLayout.slotBytes - offset)
        s.vertices.withUnsafeBytes { if let p = $0.baseAddress { memcpy(bytes + offset, p, length) } }
        return offset + length
    }

    // ---- the frame dump (section 3.8): CALayer.render(in:) cannot see a CAMetalLayer, so the drawable is blitted to memory ----
    private func encodeDump(_ cb: MTLCommandBuffer, _ texture: MTLTexture, path: String, counter: UInt32, now: Double) {
        let w = texture.width, h = texture.height, rowBytes = w * 4
        guard let buffer = device.makeBuffer(length: rowBytes * h, options: .storageModeShared), let blit = cb.makeBlitCommandEncoder() else { return }
        blit.copy(from: texture, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(x: 0, y: 0, z: 0), sourceSize: MTLSize(width: w, height: h, depth: 1),
                  to: buffer, destinationOffset: 0, destinationBytesPerRow: rowBytes, destinationBytesPerImage: rowBytes * h)
        blit.endEncoding()
        cb.addCompletedHandler { [weak self] _ in
            DispatchQueue.main.async { self?.writeDump(buffer, w, h, path: path, counter: counter, now: now) }
        }
    }

    private func writeDump(_ buffer: MTLBuffer, _ w: Int, _ h: Int, path: String, counter: UInt32, now: Double) {
        let info = CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: info), let target = ctx.data else { return }
        let row = ctx.bytesPerRow
        for y in 0..<h { memcpy(target + y * row, buffer.contents() + y * w * 4, w * 4) }
        ctx.scaleBy(x: scale, y: scale)
        overlay.render(in: ctx)
        guard let image = ctx.makeImage() else { return }
        let done = onDumpWritten
        DispatchQueue.global(qos: .utility).async {
            guard let dst = CGImageDestinationCreateWithURL(URL(fileURLWithPath: path) as CFURL, "public.png" as CFString, 1, nil) else { return }
            CGImageDestinationAddImage(dst, image, nil)
            guard CGImageDestinationFinalize(dst) else { return }
            DispatchQueue.main.async { done?(path, counter, now) }
        }
    }
}
