// metal-frame: renders the baked city with the saver's own shaders and pass graph to PNG, without the host
// (METAL-PORT.md, section 3.10). S2 draws the static city: lift 0, winState0, traffic 0, no painter.
// Build: swiftc ... saver/*.swift saver/metal/*.swift saver/tests/metal-frame.swift -o metal-frame (see s2-offscreen.sh)
// Usage: metal-frame <resources> <out dir> [--views home,plaza,towers] [--times 1000,5300] [--size 1728x1117] [--dpr 2]
//                    [--bench N] [--reduce]
//   <resources>: a directory with city.bin, Common.metal, Static.metal, ad-*.png, holo.png (the bundle's Resources).
//   Writes <view>-<T>.png per pair; --bench N renders N more frames of the first view and prints the GPU time per frame.
import AppKit
import Foundation
import ImageIO
import Metal

/// The S2 views (viz/assets/gl/capture.cjs): z and the top-left of the view, through main.js `view(z, x, y)`.
let views: [String: CameraView?] = ["home": nil, "plaza": CameraView(z: 3, x: 680, y: 310), "towers": CameraView(z: 6, x: 850, y: 205)]

@main
enum MetalFrame {
    static func main() {
        var args = Array(CommandLine.arguments.dropFirst())
        func option(_ name: String) -> String? {
            guard let i = args.firstIndex(of: name), i + 1 < args.count else { return nil }
            defer { args.removeSubrange(i...(i + 1)) }
            return args[i + 1]
        }
        let viewNames = (option("--views") ?? "home,plaza,towers").split(separator: ",").map(String.init)
        let times = (option("--times") ?? "1000,5300").split(separator: ",").compactMap { Double($0) }
        let size = (option("--size") ?? "1728x1117").split(separator: "x").compactMap { Double($0) }
        let dpr = Double(option("--dpr") ?? "2") ?? 2
        let bench = Int(option("--bench") ?? "0") ?? 0
        let reduce = args.contains("--reduce"); args.removeAll { $0 == "--reduce" }
        guard args.count == 2, size.count == 2 else {
            FileHandle.standardError.write("usage: metal-frame <resources> <out dir> [--views ...] [--times ...] [--size WxH] [--dpr N] [--bench N] [--reduce]\n".data(using: .utf8)!)
            exit(2)
        }
        let resources = URL(fileURLWithPath: args[0]), out = URL(fileURLWithPath: args[1])
        try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        do {
            try run(resources: resources, out: out, views: viewNames, times: times, width: size[0], height: size[1], dpr: dpr, bench: bench, reduce: reduce)
        } catch {
            FileHandle.standardError.write("metal-frame: \(error)\n".data(using: .utf8)!)
            exit(1)
        }
    }

    static func run(resources: URL, out: URL, views names: [String], times: [Double], width: Double, height: Double, dpr: Double, bench: Int, reduce: Bool) throws {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else { throw SceneError("no Metal device") }
        let t0 = CFAbsoluteTimeGetCurrent()
        let scene = try StaticScene(shaders: ShaderCompiler(device: device, resources: resources, sabotage: false), resources: resources)
        let simStart = CFAbsoluteTimeGetCurrent()
        let sim = try? SimData.load(from: resources)
        print(String(format: "loaded: shaders + city.bin + textures %.0f ms, sim.json %.0f ms (%@)", (simStart - t0) * 1000,
                     (CFAbsoluteTimeGetCurrent() - simStart) * 1000, sim == nil ? "missing" : "\(sim!.buildings.count) buildings"))
        let w = Int((width * dpr).rounded()), h = Int((height * dpr).rounded())
        guard let targets = StaticScene.makeTargets(device: device, width: w, height: h) else { throw SceneError("no render targets") }
        let od = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: w, height: h, mipmapped: false)
        od.usage = [.renderTarget, .shaderRead]; od.storageMode = .private
        guard let output = device.makeTexture(descriptor: od),
              let ring = device.makeBuffer(length: RingLayout.slotBytes, options: .storageModeShared) else { throw SceneError("no output") }

        // the static frame: winState0, traffic 0, lift 0, no painter streams
        let frame = SimFrame()
        frame.windowState = scene.city.baseWindowState
        let bytes = ring.contents()
        memset(bytes, 0, RingLayout.slotBytes)
        frame.windowState.withUnsafeBytes { _ = memcpy(bytes + RingLayout.windows, $0.baseAddress!, $0.count) }
        let fr = FrameRing(buffer: ring, base: 0, softOffset: RingLayout.painter, sharpOffset: RingLayout.painter)

        func camera(_ name: String) throws -> SIMD4<Float> {
            guard let v = views[name] else { throw SceneError("unknown view \(name)") }
            let c = v.map { StaticScene.clampCamera($0, width: width, height: height) } ?? StaticScene.homeCamera(width: width, height: height)
            return StaticScene.cameraUniform(c, width: width, height: height)
        }
        func render(_ cam: SIMD4<Float>, _ ms: Double, read: MTLBuffer?) -> MTLCommandBuffer? {
            guard let cb = queue.makeCommandBuffer() else { return nil }
            scene.encode(cb: cb, targets: targets, output: output, frame: frame, seconds: ms / 1000, camera: cam, ring: fr, painter: nil, reduceMotion: reduce)
            if let read, let blit = cb.makeBlitCommandEncoder() {
                blit.copy(from: output, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(), sourceSize: MTLSize(width: w, height: h, depth: 1),
                          to: read, destinationOffset: 0, destinationBytesPerRow: w * 4, destinationBytesPerImage: w * h * 4)
                blit.endEncoding()
            }
            cb.commit(); cb.waitUntilCompleted()
            if let error = cb.error { FileHandle.standardError.write("GPU error: \(error)\n".data(using: .utf8)!) }
            return cb
        }
        guard let read = device.makeBuffer(length: w * h * 4, options: .storageModeShared) else { throw SceneError("no readback buffer") }
        for name in names {
            let cam = try camera(name)
            for t in times {
                _ = render(cam, t, read: read)
                let path = out.appendingPathComponent("\(name)-\(Int(t)).png")
                try writePNG(read, w, h, to: path)
                print("wrote \(path.path)  camera \(cam)")
            }
        }
        if bench > 0, let first = names.first {
            let cam = try camera(first)
            var gpu: [Double] = []
            for i in 0..<(bench + 5) {
                guard let cb = render(cam, 1000 + Double(i) * 33.3, read: nil) else { continue }
                if i >= 5 { gpu.append((cb.gpuEndTime - cb.gpuStartTime) * 1000) }   // the first frames warm the caches
            }
            gpu.sort()
            let mean = gpu.reduce(0, +) / Double(max(1, gpu.count))
            print(String(format: "bench %@ %dx%d: %d frames, GPU ms mean %.2f, median %.2f, p95 %.2f, max %.2f", first, w, h, gpu.count, mean,
                         gpu[gpu.count / 2], gpu[min(gpu.count - 1, Int(Double(gpu.count) * 0.95))], gpu.last ?? 0))
        }
    }

    static func writePNG(_ buffer: MTLBuffer, _ w: Int, _ h: Int, to url: URL) throws {
        let info = CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        guard let provider = CGDataProvider(data: Data(bytes: buffer.contents(), count: w * h * 4) as CFData),
              let image = CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGBitmapInfo(rawValue: info), provider: provider,
                                  decode: nil, shouldInterpolate: false, intent: .defaultIntent),
              let dst = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil) else { throw SceneError("cannot write \(url.path)") }
        CGImageDestinationAddImage(dst, image, nil)
        guard CGImageDestinationFinalize(dst) else { throw SceneError("cannot write \(url.path)") }
    }
}
