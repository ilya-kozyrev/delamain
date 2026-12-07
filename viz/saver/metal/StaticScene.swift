// The static city on Metal (S2): Static.metal's pipelines, the baked buffers, the ad and hologram textures, and the
// encoding of main.js `scene()`, `bloom()` and the final combine into the pass graph of METAL-PORT.md, section 3.2.
// CityRenderer (in the host) and tests/metal-frame.swift (headless) both draw through `encode`.
import Accelerate
import Foundation
import ImageIO
import Metal

/// The render targets of one view (section 3.2): the 960x540 glow chain and the full-size MSAA colour and depth.
struct FrameTargets { let glow, temp, wide, glowDepth, msaa, depth: MTLTexture }

/// Where the per-frame arrays sit in the renderer's ring slot.
struct FrameRing { let buffer: MTLBuffer, base: Int, softOffset: Int, sharpOffset: Int }

final class StaticScene {
    static let glowSize = (w: 960, h: 540)
    let city: StaticCity
    private let device: MTLDevice
    private let terrain, cityPipe, road, window, ad, reflect, holo: [PassTarget: MTLRenderPipelineState]
    private let ground, fog, blur, combine: MTLRenderPipelineState
    /// S7: main.js `workHalo`, the halo of each lit window of a working district (main pass only, additive).
    private let workHalo: MTLRenderPipelineState
    /// S7: the constant per-instance buffers of the work windows (timing (0, 0, 99) and no lift), by instance count.
    private var workConstant: (count: Int, timing: MTLBuffer, lift: MTLBuffer)?
    private let depthWrite, depthTest, depthOff: MTLDepthStencilState
    private let linear, mipmapped: MTLSamplerState
    private let adTextures: [String: MTLTexture]
    private let holoTexture: MTLTexture
    static let wide = ["split", "bars", "circle", "wave"], tall = ["circle", "split", "chevrons", "disc-block"]

    /// `resources` holds city.bin, the .metal sources, the ad art (ad-*.png) and holo.png.
    init(shaders: ShaderLibraries, resources: URL) throws {
        device = shaders.device
        city = try StaticCity.load(from: resources, device: device).0
        let lib = try shaders.library("Static")
        func fn(_ name: String) throws -> MTLFunction {
            guard let f = lib.makeFunction(name: name) else { throw SceneError("no shader function \(name)") }
            return f
        }
        func layout(_ stride: Int, _ attrs: [(MTLVertexFormat, Int)]) -> MTLVertexDescriptor {
            let d = MTLVertexDescriptor()
            for (i, a) in attrs.enumerated() { d.attributes[i].format = a.0; d.attributes[i].offset = a.1; d.attributes[i].bufferIndex = 0 }
            d.layouts[0].stride = stride
            return d
        }
        let solidV = layout(24, [(.float3, 0), (.float3, 12)])
        let roadV = layout(36, [(.float3, 0), (.float3, 12), (.float, 24), (.float2, 28)])
        let reflV = layout(40, [(.float3, 0), (.float2, 12), (.float3, 20), (.float2, 32)])
        let fogV = layout(32, [(.float3, 0), (.float2, 12), (.float3, 20)])
        let texV = layout(20, [(.float3, 0), (.float2, 12)])

        enum Blend { case none, add, holo }
        func pipe(_ vs: String, _ fs: String, _ t: PassTarget, _ blend: Blend = .none, _ v: MTLVertexDescriptor? = nil) throws -> MTLRenderPipelineState {
            let d = MTLRenderPipelineDescriptor()
            d.label = "\(vs)/\(fs)/\(t.sampleCount)"
            d.vertexFunction = try fn(vs); d.fragmentFunction = try fn(fs)
            d.vertexDescriptor = v
            d.rasterSampleCount = t.sampleCount
            d.depthAttachmentPixelFormat = t.depth
            let c = d.colorAttachments[0]!
            c.pixelFormat = t.color
            if blend != .none {
                c.isBlendingEnabled = true
                c.sourceRGBBlendFactor = blend == .add ? .one : .sourceAlpha
                c.destinationRGBBlendFactor = .one
                c.sourceAlphaBlendFactor = c.sourceRGBBlendFactor
                c.destinationAlphaBlendFactor = .one
            }
            return try shaders.device.makeRenderPipelineState(descriptor: d)
        }
        func both(_ vs: String, _ fs: String, _ blend: Blend = .none, _ v: MTLVertexDescriptor? = nil) throws -> [PassTarget: MTLRenderPipelineState] {
            [.glow: try pipe(vs, fs, .glow, blend, v), .main: try pipe(vs, fs, .main, blend, v)]
        }
        terrain = try both("solid_vs", "solid_fs", .none, solidV)
        cityPipe = try both("city_vs", "solid_fs", .none, solidV)
        road = try both("road_vs", "solid_fs", .none, roadV)
        window = try both("win_vs", "win_fs")
        ad = try both("ad_vs", "ad_fs", .none, texV)
        reflect = try both("reflect_vs", "reflect_fs", .add, reflV)
        holo = try both("holo_vs", "holo_fs", .holo)
        ground = try pipe("full_vs", "ground_fs", .main)
        fog = try pipe("fog_vs", "fog_fs", .glow, .add, fogV)
        blur = try pipe("full_vs", "blur_fs", .blur)
        combine = try pipe("full_vs", "combine_fs", .main, .add)
        workHalo = try pipe("work_halo_vs", "work_halo_fs", .main, .add)

        func depth(_ compare: MTLCompareFunction, _ write: Bool) throws -> MTLDepthStencilState {
            let d = MTLDepthStencilDescriptor()
            d.depthCompareFunction = compare; d.isDepthWriteEnabled = write
            guard let s = shaders.device.makeDepthStencilState(descriptor: d) else { throw SceneError("no depth state") }
            return s
        }
        depthWrite = try depth(.lessEqual, true); depthTest = try depth(.lessEqual, false); depthOff = try depth(.always, false)

        func sampler(mip: Bool) throws -> MTLSamplerState {
            let d = MTLSamplerDescriptor()
            d.minFilter = .linear; d.magFilter = .linear; d.mipFilter = mip ? .linear : .notMipmapped
            d.sAddressMode = .clampToEdge; d.tAddressMode = .clampToEdge
            guard let s = shaders.device.makeSamplerState(descriptor: d) else { throw SceneError("no sampler") }
            return s
        }
        linear = try sampler(mip: false); mipmapped = try sampler(mip: true)

        var textures: [String: MTLTexture] = [:]
        for (tall, names) in [(false, StaticScene.wide), (true, StaticScene.tall)] {
            for name in names {
                let file = "ad-\(tall ? "tall" : "wide")-\(name)"
                textures["\(tall):\(name)"] = try StaticScene.texture(resources.appendingPathComponent(file + ".png"), device: device)
            }
        }
        adTextures = textures
        holoTexture = try StaticScene.texture(resources.appendingPathComponent("holo.png"), device: device)
        guard let q = device.makeCommandQueue(), let cb = q.makeCommandBuffer(), let blit = cb.makeBlitCommandEncoder() else { throw SceneError("no blit for mipmaps") }
        for t in adTextures.values { blit.generateMipmaps(for: t) }
        blit.generateMipmaps(for: holoTexture)
        blit.endEncoding(); cb.commit(); cb.waitUntilCompleted()
    }

    /// RGBA8 without premultiplication, as WebGL uploads an image (section 3.5, rule 2): vImage, alpha last.
    static func texture(_ url: URL, device: MTLDevice) throws -> MTLTexture {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil), let image = CGImageSourceCreateImageAtIndex(src, 0, nil) else {
            throw SceneError("cannot read \(url.lastPathComponent)")
        }
        guard var format = vImage_CGImageFormat(bitsPerComponent: 8, bitsPerPixel: 32, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!,
                                                bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue)) else {
            throw SceneError("no vImage format")
        }
        var buf = vImage_Buffer()
        guard vImageBuffer_InitWithCGImage(&buf, &format, nil, image, vImage_Flags(kvImageNoFlags)) == kvImageNoError else {
            throw SceneError("cannot decode \(url.lastPathComponent)")
        }
        defer { free(buf.data) }
        let w = Int(buf.width), h = Int(buf.height)
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: w, height: h, mipmapped: true)
        d.usage = .shaderRead
        guard let t = device.makeTexture(descriptor: d) else { throw SceneError("no texture for \(url.lastPathComponent)") }
        t.replace(region: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0, withBytes: buf.data, bytesPerRow: buf.rowBytes)
        t.label = url.lastPathComponent
        return t
    }

    // ---- the camera: main.js `scale()`, `clamp()`, `home()` and the `camera` uniform ------------------------------------
    /// (view.x, view.y, scale/width, scale/height); width and height in CSS pixels (points).
    static func cameraUniform(_ c: CameraView, width: Double, height: Double) -> SIMD4<Float> {
        let s = max(width / 1800, height / 780) * c.z
        return SIMD4(Float(c.x), Float(c.y), Float(s / width), Float(s / height))
    }

    static func clampCamera(_ c: CameraView, width: Double, height: Double) -> CameraView {
        var o = c
        o.z = max(1, min(6, o.z))
        let s = max(width / 1800, height / 780) * o.z
        o.x = max(0, min(1800 - width / s, o.x))
        o.y = max(0, min(780 - height / s, o.y))
        return o
    }

    static func homeCamera(width: Double, height: Double) -> CameraView {
        let s = max(width / 1800, height / 780)
        return clampCamera(CameraView(z: 1, x: (1800 - width / s) / 2, y: (780 - height / s) / 2), width: width, height: height)
    }

    // ---- one frame ---------------------------------------------------------------------------------------------------
    /// main.js `frame()`: bloom (glow pass, fog, four blurs), then the main pass resolved into `output`, then two combines.
    /// `seconds` is main.js `time` (t / 1000, in Double as JS keeps it); `reduceMotion` freezes the water and the hologram.
    func encode(cb: MTLCommandBuffer, targets t: FrameTargets, output: MTLTexture, frame: SimFrame, seconds: Double,
                camera: SIMD4<Float>, ring: FrameRing, painter: PainterPass?, reduceMotion: Bool) {
        func pass(_ color: MTLTexture, resolve: MTLTexture?, depth: MTLTexture?, clear: Bool) -> MTLRenderCommandEncoder? {
            let d = MTLRenderPassDescriptor()
            d.colorAttachments[0].texture = color
            d.colorAttachments[0].resolveTexture = resolve
            d.colorAttachments[0].loadAction = clear ? .clear : .dontCare
            d.colorAttachments[0].storeAction = resolve != nil ? .multisampleResolve : .store
            d.colorAttachments[0].clearColor = MTLClearColorMake(0, 0, 0, 1)
            if let depth {
                d.depthAttachment.texture = depth
                d.depthAttachment.loadAction = .clear
                d.depthAttachment.storeAction = .dontCare
                d.depthAttachment.clearDepth = 1
            }
            return cb.makeRenderCommandEncoder(descriptor: d)
        }
        let time = Float(seconds)
        let view = ViewUniforms(camera: camera, time: time, emission: 0, terrainFade: 0, impulse: -1)

        // 1: glow, 960x540, no MSAA: scene(1), then the fog
        if let e = pass(t.glow, resolve: nil, depth: t.glowDepth, clear: true) {
            e.label = "glow"
            scene(e, .glow, view, emission: 1, seconds: seconds, ring: ring, reduceMotion: reduceMotion, frame: frame)
            var v = view; v.emission = 1
            painter?.encode(frame.soft, target: .glow, encoder: e, vertices: ring.buffer, offset: ring.base + ring.softOffset, uniforms: v)
            e.setDepthStencilState(depthOff)
            e.setRenderPipelineState(fog)
            e.setVertexBuffer(city.fog, offset: 0, index: 0)
            e.setVertexBytes(&v, length: MemoryLayout<ViewUniforms>.stride, index: 1)
            e.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: city.counts["fog"] ?? 0)
            e.endEncoding()
        }
        // 2-5: the narrow and the wide blur
        func blurPass(_ source: MTLTexture, into destination: MTLTexture, _ dir: SIMD2<Float>) {
            guard let e = pass(destination, resolve: nil, depth: nil, clear: false) else { return }
            var d = dir
            e.setRenderPipelineState(blur)
            e.setFragmentTexture(source, index: 0)
            e.setFragmentSamplerState(linear, index: 0)
            e.setFragmentBytes(&d, length: MemoryLayout<SIMD2<Float>>.stride, index: 1)
            e.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            e.endEncoding()
        }
        let (bw, bh) = (Float(StaticScene.glowSize.w), Float(StaticScene.glowSize.h))
        blurPass(t.glow, into: t.temp, SIMD2(2 / bw, 0))
        blurPass(t.temp, into: t.glow, SIMD2(0, 2 / bh))
        blurPass(t.glow, into: t.wide, SIMD2(10 / bw, 0))
        blurPass(t.wide, into: t.temp, SIMD2(0, 10 / bh))

        // 6: the main pass, MSAA 4x, resolved into the output; the two combines add the glow
        if let e = pass(t.msaa, resolve: output, depth: t.depth, clear: true) {
            e.label = "main"
            var v = view
            e.setDepthStencilState(depthOff)
            e.setRenderPipelineState(ground)
            e.setFragmentBytes(&v, length: MemoryLayout<ViewUniforms>.stride, index: 0)
            e.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            scene(e, .main, view, emission: 0, seconds: seconds, ring: ring, reduceMotion: reduceMotion, frame: frame)
            painter?.encode(frame.sharp, target: .main, encoder: e, vertices: ring.buffer, offset: ring.base + ring.sharpOffset, uniforms: v)
            var height = Float(output.height)
            e.setDepthStencilState(depthOff)
            e.setRenderPipelineState(combine)
            e.setFragmentSamplerState(linear, index: 0)
            e.setFragmentBytes(&height, length: 4, index: 1)
            e.setFragmentTexture(t.glow, index: 0)
            e.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            e.setFragmentTexture(t.temp, index: 0)
            e.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            e.endEncoding()
        }
    }

    /// main.js `scene(e)` after the clear and the ground: terrain, reflections, roads, city, windows, ads, hologram.
    private func scene(_ e: MTLRenderCommandEncoder, _ target: PassTarget, _ base: ViewUniforms, emission: Float, seconds: Double,
                       ring: FrameRing, reduceMotion: Bool, frame: SimFrame) {
        var v = base
        v.emission = emission
        func uniforms(fade: Float, time: Float? = nil) {
            v.terrainFade = fade
            if let time { v.time = time } else { v.time = base.time }
            e.setVertexBytes(&v, length: MemoryLayout<ViewUniforms>.stride, index: 1)
            e.setFragmentBytes(&v, length: MemoryLayout<ViewUniforms>.stride, index: 0)
        }
        let r = ring.buffer
        // terrain
        e.setDepthStencilState(depthWrite)
        e.setRenderPipelineState(terrain[target]!)
        e.setVertexBuffer(city.terrain, offset: 0, index: 0)
        uniforms(fade: 1)
        e.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: city.counts["terrain"] ?? 0)
        // reflections: additive, depth-tested, not written
        e.setDepthStencilState(depthTest)
        e.setRenderPipelineState(reflect[target]!)
        e.setVertexBuffer(city.reflect, offset: 0, index: 0)
        uniforms(fade: 1, time: reduceMotion ? 0 : base.time)
        e.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: city.counts["reflect"] ?? 0)
        // roads, by traffic
        e.setDepthStencilState(depthWrite)
        e.setRenderPipelineState(road[target]!)
        e.setVertexBuffer(city.roads, offset: 0, index: 0)
        e.setVertexBuffer(r, offset: ring.base + RingLayout.traffic, index: 2)
        uniforms(fade: 1)
        e.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: city.counts["roads"] ?? 0)
        // the city, lifted per building
        e.setRenderPipelineState(cityPipe[target]!)
        e.setVertexBuffer(city.city, offset: 0, index: 0)
        e.setVertexBuffer(city.cityLift, offset: 0, index: 2)
        e.setVertexBuffer(r, offset: ring.base + RingLayout.lift, index: 3)
        uniforms(fade: 0)
        e.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: city.counts["city"] ?? 0)
        // windows: the win program never sets terrainFade, so it stays 0 as in WebGL
        e.setRenderPipelineState(window[target]!)
        e.setVertexBuffer(city.winQuad, offset: 0, index: 0)
        e.setVertexBuffer(city.winInst, offset: 0, index: 2)
        e.setVertexBuffer(r, offset: ring.base + RingLayout.windows, index: 3)
        e.setVertexBuffer(city.winTiming, offset: 0, index: 4)
        e.setVertexBuffer(city.winLift, offset: 0, index: 5)
        e.setVertexBuffer(r, offset: ring.base + RingLayout.lift, index: 6)
        uniforms(fade: 0)
        e.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 6, instanceCount: CityCounts.windows)
        workWindows(e, target, frame: frame, ring: ring)
        // ads: the frame of each is picked by the clock, in Double as JS does
        e.setRenderPipelineState(ad[target]!)
        e.setVertexBuffer(city.ads, offset: 0, index: 0)
        e.setFragmentSamplerState(mipmapped, index: 0)
        uniforms(fade: 0)
        for (i, m) in city.adMeta.enumerated() {
            let slot = Int(floor((seconds + Double(m.index) * 0.71) / (3.8 + Double(m.index) * 0.137))) % 4
            let name = (m.tall ? StaticScene.tall : StaticScene.wide)[(slot + 4) % 4]
            e.setFragmentTexture(adTextures["\(m.tall):\(name)"], index: 0)
            e.drawPrimitives(type: .triangle, vertexStart: i * 6, vertexCount: 6)
        }
        // the plaza hologram: hologram.js drifts the centre on the CPU
        let ht = reduceMotion ? 0 : seconds
        var center = SIMD2<Float>(Float(Double(city.holoCenter.x) + 3 * sin(ht * 0.68)), Float(Double(city.holoCenter.y) - 57 - 7 * sin(ht * 1.05)))
        e.setDepthStencilState(depthTest)
        e.setRenderPipelineState(holo[target]!)
        e.setVertexBytes(&center, length: MemoryLayout<SIMD2<Float>>.stride, index: 2)
        e.setFragmentTexture(holoTexture, index: 0)
        e.setFragmentSamplerState(mipmapped, index: 0)
        uniforms(fade: 0, time: Float(ht))
        e.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 6)
        e.setDepthStencilState(depthTest)   // painter: depth-tested, not written
    }

    /// S7, main.js `frame`: while a district works, its windows (the `win` program on `workVao`: the same unit quad, the
    /// instances and states district-work.js writes, timing (0, 0, 99), no lift) and, in the main pass only, their halos
    /// (`workHalo`, ONE/ONE, depth-tested without writes). `ponytail`: per-frame buffers; a ring slot if profiling asks.
    private func workWindows(_ e: MTLRenderCommandEncoder, _ target: PassTarget, frame: SimFrame, ring: FrameRing) {
        let count = min(frame.workInstances.count / 7, frame.workState.count / 4)
        guard count > 0,
              let inst = device.makeBuffer(bytes: frame.workInstances, length: count * 28, options: .storageModeShared),
              let state = device.makeBuffer(bytes: frame.workState, length: count * 16, options: .storageModeShared) else { return }
        if workConstant == nil || workConstant!.count < count {
            var timing = [Float](repeating: 0, count: count * 3)
            for i in 0..<count { timing[i * 3 + 2] = 99 }
            var lift = [UInt8](repeating: 0, count: count * 16)
            for i in 0..<count { lift[i * 16] = 0xFF; lift[i * 16 + 1] = 0xFF }   // building 0xFFFF: work windows are lifted on the CPU
            guard let t = device.makeBuffer(bytes: timing, length: timing.count * 4, options: .storageModeShared),
                  let l = device.makeBuffer(bytes: lift, length: lift.count, options: .storageModeShared) else { return }
            workConstant = (count, t, l)
        }
        e.setRenderPipelineState(window[target]!)
        e.setVertexBuffer(city.winQuad, offset: 0, index: 0)
        e.setVertexBuffer(inst, offset: 0, index: 2)
        e.setVertexBuffer(state, offset: 0, index: 3)
        e.setVertexBuffer(workConstant!.timing, offset: 0, index: 4)
        e.setVertexBuffer(workConstant!.lift, offset: 0, index: 5)
        e.setVertexBuffer(ring.buffer, offset: ring.base + RingLayout.lift, index: 6)
        e.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 6, instanceCount: count)
        guard target == .main else { return }
        e.setDepthStencilState(depthTest)
        e.setRenderPipelineState(workHalo)
        e.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 6, instanceCount: count)
        e.setDepthStencilState(depthWrite)
    }

    /// The targets of a view of `w` x `h` drawable pixels.
    static func makeTargets(device: MTLDevice, width w: Int, height h: Int) -> FrameTargets? {
        func target(_ format: MTLPixelFormat, _ w: Int, _ h: Int, samples: Int = 1, memoryless: Bool, read: Bool = false) -> MTLTexture? {
            let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: w, height: h, mipmapped: false)
            d.textureType = samples > 1 ? .type2DMultisample : .type2D
            d.sampleCount = samples
            d.usage = read ? [.renderTarget, .shaderRead] : .renderTarget
            d.storageMode = memoryless && device.supportsFamily(.apple1) ? .memoryless : .private
            return device.makeTexture(descriptor: d)
        }
        guard let glow = target(.rgba8Unorm, glowSize.w, glowSize.h, memoryless: false, read: true),
              let temp = target(.rgba8Unorm, glowSize.w, glowSize.h, memoryless: false, read: true),
              let wide = target(.rgba8Unorm, glowSize.w, glowSize.h, memoryless: false, read: true),
              let glowDepth = target(.depth16Unorm, glowSize.w, glowSize.h, memoryless: true),
              let msaa = target(.bgra8Unorm, w, h, samples: 4, memoryless: true),
              let depth = target(.depth32Float, w, h, samples: 4, memoryless: true) else { return nil }
        return FrameTargets(glow: glow, temp: temp, wide: wide, glowDepth: glowDepth, msaa: msaa, depth: depth)
    }
}
