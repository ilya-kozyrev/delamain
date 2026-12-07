// s8-live: the Swift side of the live scenes (METAL-PORT.md, sections 5.2 and 4.2 S8). Reads the scene.json live-ref.cjs
// wrote (fixtures, journal lines and /state updates with explicit times, the frames to capture), runs the saver's own
// LiveCity (S4 state, S5 taxis, S6 hubs, S7 celebrations and district work, wired as Runtime does) on the same 1/60 s
// clock, and renders each captured frame with the saver's pass graph: StaticScene.encode, the S3 painter's two streams
// laid out in one ring slot as CityRenderer lays them (RingLayout), the work windows, the live camera; LiveHUD runs offscreen
// for the hub signs the alerts stand on (its labels are not in the GL canvas the page side captures).
// Build: swiftc ... saver/*.swift saver/metal/*.swift saver/tests/s8-live.swift -o s8-live (see s8-offscreen.sh)
// Usage: s8-live <resources> <viz/assets/gl> <scene.json> <out dir> [--bench N]
//   Writes <capture>.png and facts.json (per capture: camera, taxi states, painter vertices, fireworks, district levels, hubs).
//   S8_MUTATE=<name> perturbs the integration for the threshold evidence: lift (x0.93), painter-sharp (no sharp stream),
//   traffic (0), camera (x + 2 units), windows (base state only), hub-lights (no hub draw), nowork (no district work windows).
//   --bench N: N more frames at the last capture's state, GPU ms per frame and CPU ms per simulation step and painter pass.
import AppKit
import Foundation
import ImageIO
import Metal

@main
enum S8Live {
    static func main() {
        var args = Array(CommandLine.arguments.dropFirst())
        var bench = 0
        if let i = args.firstIndex(of: "--bench"), i + 1 < args.count { bench = Int(args[i + 1]) ?? 0; args.removeSubrange(i...(i + 1)) }
        guard args.count == 4 else { FileHandle.standardError.write("usage: s8-live <resources> <gl> <scene.json> <out> [--bench N]\n".data(using: .utf8)!); exit(2) }
        do { try run(resources: URL(fileURLWithPath: args[0]), gl: URL(fileURLWithPath: args[1]), scene: URL(fileURLWithPath: args[2]),
                     out: URL(fileURLWithPath: args[3]), bench: bench) }
        catch { FileHandle.standardError.write("s8-live: \(error)\n".data(using: .utf8)!); exit(1) }
    }

    static func decode<T: Decodable>(_ v: Any) throws -> T { try JSONDecoder().decode(T.self, from: JSONSerialization.data(withJSONObject: v)) }

    static func run(resources: URL, gl: URL, scene sceneURL: URL, out: URL, bench: Int) throws {
        let mutate = ProcessInfo.processInfo.environment["S8_MUTATE"] ?? ""
        try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        guard let raw = try JSONSerialization.jsonObject(with: Data(contentsOf: sceneURL)) as? [String: Any] else { throw SceneError("scene.json") }
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else { throw SceneError("no Metal device") }
        let shaders = ShaderCompiler(device: device, resources: resources, sabotage: false)
        let scene = try StaticScene(shaders: shaders, resources: resources)
        let painterPass = PainterRenderer(resources: resources)
        try painterPass.prepare(shaders: shaders)
        let sim = try SimData.load(from: resources), data = try LiveStatic.load(gl: gl)
        let viewport = (raw["viewport"] as! [NSNumber]).map { $0.doubleValue }, dpr = (raw["dpr"] as! NSNumber).doubleValue
        let wallStart = (raw["wallStart"] as! NSNumber).doubleValue
        var perf = 0.0
        let city = try LiveCity(data: data, sim: sim, baseState: scene.city.baseWindowState, src: raw["src"] as! String,
                                width: viewport[0], height: viewport[1], reduceMotion: { false }, perf: { perf }, wall: { wallStart + perf })
        let live = city.live
        // viz.html connect: /city, /state; then live.initialize (/history)
        live.applyCity(try decode(raw["city"]!) as CityData)
        live.applyState(try decode(raw["state0"]!) as State)
        live.initialize(history: (try decode(raw["history"]!) as History).lines ?? [])

        let events = raw["events"] as! [[String: Any]]
        let captures = (raw["captures"] as! [[String: Any]]).map { ($0["name"] as! String, ($0["frame"] as! NSNumber).intValue) }
        let shots = Dictionary(uniqueKeysWithValues: captures.map { ($0.1, $0.0) })
        let frames = (raw["frames"] as! NSNumber).intValue
        let painter = Painter(), frame = SimFrame()
        // The HUD places the hub signs, and an alert stands on its hub's sign (t.sign); viz.html sets t.sign in drawSign after
        // the GPU frame, so drawAlerts uses the previous frame's: the saver's Renderer has the same order (advance, hud.update).
        let hud = LiveHUD(live: live), hudRoot = CALayer()
        hud.attach(to: hudRoot, scale: CGFloat(dpr), isPreview: false)
        hud.layout(size: CGSize(width: viewport[0], height: viewport[1]), scale: CGFloat(dpr))

        let w = Int((viewport[0] * dpr).rounded()), h = Int((viewport[1] * dpr).rounded())
        guard let targets = StaticScene.makeTargets(device: device, width: w, height: h) else { throw SceneError("no render targets") }
        let od = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: w, height: h, mipmapped: false)
        od.usage = [.renderTarget, .shaderRead]; od.storageMode = .private
        guard let output = device.makeTexture(descriptor: od),
              let ring = device.makeBuffer(length: RingLayout.slotBytes * RingLayout.slots, options: .storageModeShared),
              let read = device.makeBuffer(length: w * h * 4, options: .storageModeShared) else { throw SceneError("no output") }
        var slot = 0

        /// CityRuntime.advance's draw and LiveCity.fill, then CityRenderer.draw's ring copy into the next slot, then the passes.
        func render(_ now: Double, readBack: Bool) -> (MTLCommandBuffer?, Double) {
            let c0 = CFAbsoluteTimeGetCurrent()
            painter.reset()
            if mutate == "hub-lights" {
                city.aquarium.draw(now: now, painter: painter); city.celebrations.draw(now: now, painter: painter); city.work.draw(now: now, painter: painter)
            } else { city.draw(now: now, painter: painter) }
            frame.soft = painter.soft; frame.sharp = mutate == "painter-sharp" ? PainterStream() : painter.sharp
            city.fill(frame)
            let cpu = (CFAbsoluteTimeGetCurrent() - c0) * 1000
            if mutate == "lift" { frame.lift = frame.lift.map { $0 * 0.93 } }
            if mutate == "traffic" { frame.traffic = frame.traffic.map { _ in 0 } }
            if mutate == "windows" { frame.windowState = scene.city.baseWindowState }
            if mutate == "camera" { frame.camera.x += 2 }
            if mutate == "nowork" { frame.workInstances = []; frame.workState = [] }   // review-metal-s8 F4: no district work windows
            slot = (slot + 1) % RingLayout.slots
            let base = slot * RingLayout.slotBytes, bytes = ring.contents().advanced(by: base)
            frame.windowState.withUnsafeBytes { _ = memcpy(bytes + RingLayout.windows, $0.baseAddress!, $0.count) }
            frame.traffic.withUnsafeBytes { _ = memcpy(bytes + RingLayout.traffic, $0.baseAddress!, $0.count) }
            frame.lift.withUnsafeBytes { _ = memcpy(bytes + RingLayout.lift, $0.baseAddress!, $0.count) }
            func copy(_ s: PainterStream, _ offset: Int) -> Int {
                let length = min(s.vertices.count * 4, RingLayout.slotBytes - offset)
                s.vertices.withUnsafeBytes { if let p = $0.baseAddress { memcpy(bytes + offset, p, length) } }
                return offset + length
            }
            let softOffset = RingLayout.painter, sharpOffset = copy(frame.soft, softOffset)
            _ = copy(frame.sharp, sharpOffset)
            let cam = StaticScene.cameraUniform(frame.camera, width: viewport[0], height: viewport[1])
            guard let cb = queue.makeCommandBuffer() else { return (nil, cpu) }
            scene.encode(cb: cb, targets: targets, output: output, frame: frame, seconds: now / 1000, camera: cam,
                         ring: FrameRing(buffer: ring, base: base, softOffset: softOffset, sharpOffset: sharpOffset), painter: painterPass, reduceMotion: false)
            if readBack, let blit = cb.makeBlitCommandEncoder() {
                blit.copy(from: output, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(), sourceSize: MTLSize(width: w, height: h, depth: 1),
                          to: read, destinationOffset: 0, destinationBytesPerRow: w * 4, destinationBytesPerImage: w * h * 4)
                blit.endEncoding()
            }
            cb.commit(); cb.waitUntilCompleted()
            if let e = cb.error { FileHandle.standardError.write("GPU error: \(e)\n".data(using: .utf8)!) }
            return (cb, cpu)
        }

        /// growth.point on the first raised hub and on a building that is not raised (the control): [id, dx, dy] each.
        func pointShift() -> [[Double]] {
            let raised = city.hubs.heights.factors.filter { $0.value > 1 }.keys.sorted()
            let still = city.ground.buildings.keys.sorted().first { city.hubs.heights.factors[$0] == nil }
            return [raised.first, still].compactMap { $0 }.map { id in
                let p = SIMD2(500.0, 400.0), q = city.ground.point(id, p); return [Double(id), q.x - p.x, q.y - p.y] }
        }
        var facts: [[String: Any]] = [], trace: [[String: Any]] = []
        // S8_TRACE=a-b: taxi positions and firework stats at every frame a..b (as live-ref.cjs), to localise a divergence
        let tr = (ProcessInfo.processInfo.environment["S8_TRACE"] ?? "0-0").split(separator: "-").map { Int($0) ?? 0 }
        func flyers() -> [[Any]] { city.aquarium.fl.map { [$0.state, ($0.x * 100).rounded() / 100, ($0.y * 100).rounded() / 100, ($0.z * 100).rounded() / 100] as [Any] } }
        func stats() -> [String: Any] { ["queued": city.celebrations.stats.queued, "started": city.celebrations.stats.started, "skipped": city.celebrations.stats.skipped] }
        var stepMs: [Double] = []
        var last = 0.0, dt = 1.0 / 60
        for f in 1...frames {
            perf = Double(f) * 1000 / 60
            dt = min(0.05, (perf - last) / 1000); last = perf   // viz.html frame(): the rAF clock's difference, not a fixed 1/60
            for e in events where (e["frame"] as! NSNumber).intValue == f {
                if let l = e["line"] { live.event(try decode(l) as Event) } else if let s = e["state"] { live.applyState(try decode(s) as State) }
            }
            let s0 = CFAbsoluteTimeGetCurrent()
            city.update(now: perf, dt: dt)
            stepMs.append((CFAbsoluteTimeGetCurrent() - s0) * 1000)
            // viz.html draws every frame, and drawing moves the simulation (runtime.js drawBolts fires a bolt's sparks and
            // window cascade, with live.rand(), on its first drawn frame): the painter draws every frame here too.
            if shots[f] == nil { painter.reset(); city.draw(now: perf, painter: painter); frame.camera = live.cameraView(); hud.update(frame: frame, now: perf) }
            if tr.count == 2, f >= tr[0], f <= tr[1] { trace.append(["frame": f, "rand": live.randCalls, "fl": city.aquarium.fl.map { [$0.state, $0.x, $0.y, $0.z, $0.phase.isNaN ? 0 : $0.phase, $0.route?.duration ?? 0] as [Any] }, "celebrations": stats(), "work": city.work.active.map { "\($0.id):\($0.a.level ?? 0)" }]) }
            guard let name = shots[f] else { continue }
            _ = render(perf, readBack: true)
            hud.update(frame: frame, now: perf)
            try MetalFrameIO.writePNG(read, w, h, to: out.appendingPathComponent("\(name).png"))
            let v = frame.camera
            facts.append(["name": name, "frame": f, "camera": ["z": v.z, "x": v.x, "y": v.y], "flyers": city.aquarium.fl.map { $0.state }, "fl": flyers(),
                          "celebrations": stats(),
                          "soft": frame.soft.vertexCount, "sharp": frame.sharp.vertexCount, "painterOverflow": painter.overflow,
                          "ringFits": (frame.soft.vertexCount + frame.sharp.vertexCount) * 40 <= RingLayout.painterBytes,
                          "fireworks": city.celebrations.events.map { $0.kind },
                          // S7 review F4: with snapshot wired a merge lights more than its main tower; point moves a raised building
                          "fireworkBuildings": city.celebrations.events.map { [$0.kind, $0.buildings.count] as [Any] },
                          "pointShift": pointShift(), "particles": city.celebrations.stats.particles,
                          "workInstances": frame.workInstances.count / 7, "litWindows": city.work.litWindows,
                          "work": city.work.active.map { [$0.id, $0.a.level ?? 0, ($0.a.s * 1000).rounded() / 1000] as [Any] },
                          "hubs": city.hubs.heights.factors.map { "\($0.key):\($0.value)" }.sorted(),
                          "alerts": live.alerts.count, "alertOrder": live.book.ordered.map { [$0.stage, $0.t0] as [Any] },
                          "signs": live.towers.compactMap { t in t.sign.map { [t.stage, $0.x, $0.top, $0.icon] as [Any] } }, "liftedBuildings": frame.lift.filter { $0 != 0 }.count,
                          "obstacles": hud.labelObstacles.map { [$0.minX, $0.minY, $0.maxX, $0.maxY] }])
            print("wrote \(name).png frame \(f) camera \(v) flyers \(city.aquarium.fl.count) painter \(frame.soft.vertexCount)+\(frame.sharp.vertexCount)")
        }
        var result: [String: Any] = ["facts": facts, "trace": trace]
        if bench > 0 {
            var gpu: [Double] = [], cpu: [Double] = []
            for i in 0..<(bench + 5) {
                perf += 1000.0 / 30
                let s0 = CFAbsoluteTimeGetCurrent()
                city.update(now: perf - 1000.0 / 60, dt: dt); city.update(now: perf, dt: dt)   // two 1/60 s steps per 30 fps frame
                let sim = (CFAbsoluteTimeGetCurrent() - s0) * 1000
                let (cb, paint) = render(perf, readBack: false)
                if i >= 5, let cb { gpu.append((cb.gpuEndTime - cb.gpuStartTime) * 1000); cpu.append(sim + paint) }
            }
            func stats(_ a: [Double]) -> [String: Double] {
                let s = a.sorted(); return ["median": s[s.count / 2], "p95": s[min(s.count - 1, Int(Double(s.count) * 0.95))], "max": s.last ?? 0]
            }
            result["bench"] = ["frames": gpu.count, "size": "\(w)x\(h)", "gpu_ms": stats(gpu), "cpu_ms_two_steps_and_painter": stats(cpu),
                               "cpu_ms_one_step_scene": stats(stepMs)]
            print("bench \(w)x\(h): GPU ms \(stats(gpu)), CPU ms (2 steps + painter) \(stats(cpu)), one step over the scene \(stats(stepMs))")
        }
        try JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted, .sortedKeys]).write(to: out.appendingPathComponent("facts.json"))
    }
}

enum MetalFrameIO {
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
