// s6-frame: the static city with raised hubs, through the saver's own shaders and pass graph, to PNG, without the host.
// It is metal-frame.swift with the S6 pipeline in front: the hub list of the spec goes through HubHeights (first sight: the
// current height at once) and GrowthModel.fillLift, and SimFrame.lift carries the result to the GPU, as the live saver will.
// Hub lights, signs and taxis are painter and HUD content; this tool draws none (no painter yet), so the frames hold the buildings.
// Usage: s6-frame <resources> <out dir> <spec.json from s6-capture-ref.cjs>   writes <hub>-<T>.png per view and time.
import AppKit
import Foundation
import ImageIO
import Metal

@main
enum S6Frame {
    static func main() {
        let args = Array(CommandLine.arguments.dropFirst())
        guard args.count == 3 else { FileHandle.standardError.write("usage: s6-frame <resources> <out dir> <spec.json>\n".data(using: .utf8)!); exit(2) }
        do { try run(resources: URL(fileURLWithPath: args[0]), out: URL(fileURLWithPath: args[1]), spec: URL(fileURLWithPath: args[2])) }
        catch { FileHandle.standardError.write("s6-frame: \(error)\n".data(using: .utf8)!); exit(1) }
    }

    static func run(resources: URL, out: URL, spec specURL: URL) throws {
        try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        let spec = try JSONSerialization.jsonObject(with: Data(contentsOf: specURL)) as! [String: Any]
        func num(_ v: Any?) -> Double { (v as? NSNumber)?.doubleValue ?? 0 }
        let size = (spec["size"] as! [NSNumber]).map { $0.doubleValue }, dpr = num(spec["dpr"]), times = (spec["times"] as! [NSNumber]).map { $0.doubleValue }
        let width = size[0], height = size[1]
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else { throw SceneError("no Metal device") }
        let scene = try StaticScene(shaders: ShaderCompiler(device: device, resources: resources, sabotage: false), resources: resources)
        let sim = try SimData.load(from: resources)
        let w = Int((width * dpr).rounded()), h = Int((height * dpr).rounded())
        guard let targets = StaticScene.makeTargets(device: device, width: w, height: h) else { throw SceneError("no render targets") }
        let od = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: w, height: h, mipmapped: false)
        od.usage = [.renderTarget, .shaderRead]; od.storageMode = .private
        guard let output = device.makeTexture(descriptor: od), let ring = device.makeBuffer(length: RingLayout.slotBytes, options: .storageModeShared),
              let read = device.makeBuffer(length: w * h * 4, options: .storageModeShared) else { throw SceneError("no output") }
        memset(ring.contents(), 0, RingLayout.slotBytes)
        let fr = FrameRing(buffer: ring, base: 0, softOffset: RingLayout.painter, sharpOffset: RingLayout.painter)

        // the S6 pipeline: hub list -> heights -> lift[]
        let growth = GrowthModel(sim: sim)
        let heights = HubHeights(growth: growth, ownerHeight: HubHeights.ownerHeight(pads: sim.pads, buildings: sim.buildings.map(GrowthBuilding.init)))
        let list = (spec["list"] as! [[String: Any]]).map { HubHeightEntry(building: Int(num($0["building"])), ctx: num($0["ctx"]), open: ($0["open"] as! NSNumber).boolValue) }
        heights.update(list, now: 1000, reduceMotion: false)
        let frame = SimFrame()
        frame.windowState = scene.city.baseWindowState
        if ProcessInfo.processInfo.environment["S6_NOLIFT"] == nil { growth.fillLift(&frame.lift) }   // S6_NOLIFT: the negative control, lift 0
        // the pass graph reads the per-frame arrays from the ring slot (the renderer's own copy does this in the live saver)
        let bytes = ring.contents()
        frame.windowState.withUnsafeBytes { _ = memcpy(bytes + RingLayout.windows, $0.baseAddress!, $0.count) }
        frame.lift.withUnsafeBytes { _ = memcpy(bytes + RingLayout.lift, $0.baseAddress!, $0.count) }
        print("lift: \(frame.lift.filter { $0 != 0 }.count) buildings raised; factors \(heights.factors.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" })")

        for v in spec["views"] as! [[String: Any]] {
            let name = v["name"] as! String
            let wanted = CameraView(z: num(v["z"]), x: num(v["x"]), y: num(v["y"]))
            let c = StaticScene.clampCamera(wanted, width: width, height: height)
            // the view must survive the port's clamp, and the hub's raised box (spec.json, scene units) must lie inside it: a hub clamped out
            // of the frame would pass every pixel check
            guard abs(c.x - wanted.x) < 1e-6, abs(c.y - wanted.y) < 1e-6, abs(c.z - wanted.z) < 1e-9 else {
                throw SceneError("\(name): clampCamera moved the view (\(wanted.x), \(wanted.y)) to (\(c.x), \(c.y))")
            }
            let box = v["box"] as! [String: Any], scale = max(width / 1800, height / 780) * c.z
            guard num(box["x0"]) >= c.x, num(box["x1"]) <= c.x + width / scale, num(box["y0"]) >= c.y, num(box["y1"]) <= c.y + height / scale else {
                throw SceneError("\(name): the hub's raised box is not inside the clamped view")
            }
            let cam = StaticScene.cameraUniform(c, width: width, height: height)
            for t in times {
                guard let cb = queue.makeCommandBuffer() else { continue }
                scene.encode(cb: cb, targets: targets, output: output, frame: frame, seconds: t / 1000, camera: cam, ring: fr, painter: nil, reduceMotion: false)
                if let blit = cb.makeBlitCommandEncoder() {
                    blit.copy(from: output, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(), sourceSize: MTLSize(width: w, height: h, depth: 1),
                              to: read, destinationOffset: 0, destinationBytesPerRow: w * 4, destinationBytesPerImage: w * h * 4)
                    blit.endEncoding()
                }
                cb.commit(); cb.waitUntilCompleted()
                if let error = cb.error { FileHandle.standardError.write("GPU error: \(error)\n".data(using: .utf8)!) }
                let path = out.appendingPathComponent("\(name)-\(Int(t)).png")
                try writePNG(read, w, h, to: path)
                print("wrote \(path.path)  camera \(cam)")
            }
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
