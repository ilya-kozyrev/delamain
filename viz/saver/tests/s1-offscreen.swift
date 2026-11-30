// S1 checks that need no window and no host: built into the saver's module by s1-offscreen.sh.
// Arguments: <directory holding Common.metal and Probe.metal> <directory for the PNG dumps>.
import AppKit
import ImageIO
import Metal
import QuartzCore

var failures = 0
func check(_ name: String, _ ok: Bool, _ detail: @autoclosure () -> String = "") {
    print((ok ? "PASS " : "FAIL ") + name + (detail().isEmpty ? "" : "  [\(detail())]"))
    if !ok { failures += 1 }
}

func pump(until done: () -> Bool, seconds: Double = 20) -> Bool {
    let end = Date().addingTimeInterval(seconds)
    while !done() && Date() < end { RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.01)) }
    return done()
}

final class CountingModule: SimModule {
    var updates = 0, dts: [Double] = []
    func update(now: Double, dt: Double) { updates += 1; dts.append(dt) }
    func draw(now: Double, painter: PainterAPI) {}
}

struct Pixels {
    let width: Int, height: Int, data: [UInt8]
    init?(_ path: String) {
        guard let src = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil),
              let img = CGImageSourceCreateImageAtIndex(src, 0, nil) else { return nil }
        width = img.width; height = img.height
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        let info = CGImageAlphaInfo.noneSkipLast.rawValue
        guard let ctx = CGContext(data: &bytes, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: info) else { return nil }
        ctx.draw(img, in: CGRect(x: 0, y: 0, width: width, height: height))
        data = bytes
    }
    func at(_ x: Int, _ y: Int) -> (r: Int, g: Int, b: Int) {
        let i = (y * width + x) * 4
        return (Int(data[i]), Int(data[i + 1]), Int(data[i + 2]))
    }
}

/// The frame's digit at `slot` (0 is the leftmost of eight), as Metal must have drawn it: which segments are lit in the image.
func digitSegments(_ p: Pixels, slot: Int) -> UInt32 {
    let W = Double(p.width), H = Double(p.height)
    let unit = min(W * 0.66 / 9.75, H * 0.26 / 2)
    let ox = W / 2 - 4.875 * unit, oy = H / 2 - unit
    let samples: [(UInt32, Double, Double)] = [(0x01, 0.5, 0.09), (0x02, 0.91, 0.55), (0x04, 0.91, 1.45), (0x08, 0.5, 1.91),
                                               (0x10, 0.09, 1.45), (0x20, 0.09, 0.55), (0x40, 0.5, 1.0)]
    var bits: UInt32 = 0
    for (bit, x, y) in samples {
        let c = p.at(Int(ox + (Double(slot) * 1.25 + x) * unit), Int(oy + y * unit))
        if c.r > 200 && c.g > 170 { bits |= bit }   // blue is left out: the combine pass adds the glow over the digits
    }
    return bits
}

let SEGMENTS: [UInt32] = [0x3f, 0x06, 0x5b, 0x4f, 0x66, 0x6d, 0x7d, 0x07, 0x7f, 0x6f]

func squareCentre(_ t: Double, _ W: Int, _ H: Int) -> (Int, Int) {
    let cx = cos(Double(Float(t)) * 0.9) * 0.72, cy = sin(Double(Float(t)) * 1.3) * 0.62
    return (Int((cx + 1) / 2 * Double(W)), Int((1 - cy) / 2 * Double(H)))
}

@main
struct S1Offscreen {
    static func main() {
        let args = CommandLine.arguments
        guard args.count >= 3 else { print("usage: s1-offscreen <shader dir> <out dir>"); exit(2) }
        let resources = URL(fileURLWithPath: args[1]), out = args[2]

        // ---- the renderer choice ------------------------------------------------------------------------------------
        check("renderer key: unset is legacy", RendererChoice.resolve(nil) == .legacy)
        check("renderer key: legacy is legacy", RendererChoice.resolve("legacy") == .legacy)
        check("renderer key: a typo is legacy", RendererChoice.resolve("metl") == .legacy)
        check("renderer key: metal is metal", RendererChoice.resolve("metal") == .metal)

        // ---- the shaders ----------------------------------------------------------------------------------------------
        guard let device = MTLCreateSystemDefaultDevice() else { check("metal device", false); exit(1) }
        let t0 = CACurrentMediaTime()
        let good = try? ShaderCompiler(device: device, resources: resources, sabotage: false).library("Probe")
        let compileMs = (CACurrentMediaTime() - t0) * 1000
        check("Common + Probe compile at run time", good != nil, String(format: "%.0f ms", compileMs))
        var broke = false
        do { _ = try ShaderCompiler(device: device, resources: resources, sabotage: true).library("Probe") } catch { broke = true }
        check("testBreakShader makes the compile fail", broke)

        // ---- the fallback's causes -------------------------------------------------------------------------------------
        func load(_ rt: CityRuntime, sabotage: Bool, _ dir: URL) -> String? {
            var result: String?, finished = false
            rt.prepare(resources: dir, sabotage: sabotage) { result = $0; finished = true }
            _ = pump(until: { finished })
            return finished ? result : "timeout"
        }
        let noDevice = load(CityRuntime(makeDevice: { nil }), sabotage: false, resources)
        check("no device reports a failure", noDevice == "no Metal device", noDevice ?? "nil")
        let broken = load(CityRuntime(), sabotage: true, resources)
        check("a broken shader reports a failure", broken != nil, String((broken ?? "nil").prefix(80)))
        let missing = load(CityRuntime(), sabotage: false, URL(fileURLWithPath: "/nonexistent"))
        check("missing shader files report a failure", missing != nil, String((missing ?? "nil").prefix(80)))

        // ---- loading -----------------------------------------------------------------------------------------------------
        let rt = CityRuntime()
        var firstDone = false, secondDone = false, firstResult: String? = "unset", secondResult: String? = "unset"
        let t1 = CACurrentMediaTime()
        rt.prepare(resources: resources, sabotage: false) { firstResult = $0; firstDone = true }
        rt.prepare(resources: resources, sabotage: false) { secondResult = $0; secondDone = true }
        _ = pump(until: { firstDone && secondDone })
        check("two views waiting for one load are both told", firstDone && secondDone && firstResult == nil && secondResult == nil,
              String(format: "%.0f ms to ready", (CACurrentMediaTime() - t1) * 1000))
        guard let dev = rt.device, let queue = rt.queue, let probe = rt.probe else { check("runtime ready", false); exit(1) }
        check("probe mesh is 250k triangles", ProbeMesh.vertexCount / 3 >= 250_000, "\(ProbeMesh.vertexCount / 3) triangles")
        check("ring fits the frame's arrays", RingLayout.slotBytes >= RingLayout.painter + CityCounts.painterMaxVertices * 40,
              "\(RingLayout.slotBytes) bytes per slot")
        check("uniform layouts match the shaders", MemoryLayout<ViewUniforms>.stride == 32 && MemoryLayout<ProbeUniforms>.stride == 24,
              "\(MemoryLayout<ViewUniforms>.stride), \(MemoryLayout<ProbeUniforms>.stride)")

        // ---- the fixed-step simulation -------------------------------------------------------------------------------
        let sim = CityRuntime()
        let module = CountingModule()
        sim.modules = [module]
        sim.restartClock()
        sim.advance(to: 16)
        check("under one step nothing runs", module.updates == 0 && sim.frame.serial == 0)
        sim.advance(to: 34)
        check("two steps at 34 ms", module.updates == 2 && sim.frame.serial == 1, "\(module.updates) updates")
        check("the step is exactly 1/60 s", module.dts.allSatisfy { $0 == 1.0 / 60 })
        let same = sim.frame.serial, updates = module.updates
        sim.advance(to: 34)
        check("a second view in the same tick shares the frame", sim.frame.serial == same && module.updates == updates)
        sim.advance(to: 5000)
        check("after a stall at most 6 steps run", module.updates == updates + 6, "\(module.updates - updates) steps")
        check("after a stall the simulation has caught up", abs(sim.frame.now - 5000) < 17, "\(sim.frame.now)")

        // ---- the clock ---------------------------------------------------------------------------------------------------
        check("the machine has been up for a while, so this test means something", ProcessInfo.processInfo.systemUptime > 100,
              "\(Int(ProcessInfo.processInfo.systemUptime)) s")
        rt.restartClock()
        check("the clock starts near zero", rt.nowMs() < 1000, "\(rt.nowMs()) ms")
        check("frame time starts below 10 s", rt.frame.time < 10, "\(rt.frame.time) s")

        // ---- the dump clock -----------------------------------------------------------------------------------------------
        var dc = DumpClock()
        check("no dump on the first look", dc.due(wall: 100.5, frame: 1) == false)
        check("no dump inside the bucket", dc.due(wall: 104, frame: 2) == false)
        check("a dump on the boundary", dc.due(wall: 105.01, frame: 3) == true)
        check("the counter holds after a dump", dc.shown(wall: 106, frame: 40) == 3)
        check("the counter resumes after the hold", dc.shown(wall: 107.2, frame: 60) == 60)
        check("one dump per boundary", dc.due(wall: 106, frame: 40) == false)

        // ---- rendering at the real size, on a CAMetalLayer that no window shows --------------------------------------
        let renderer = CityRenderer(instance: 7, runtime: rt, device: dev, queue: queue, probe: probe, diagnostics: true, isPreview: false, scale: 2)
        renderer.resize(CGSize(width: 1728, height: 1117), scale: 2)
        rt.attach(renderer)
        check("a first show restarts the clock", rt.nowMs() < 1000)
        renderer.note(visible: true, occlusion: "vis")

        let frames = 120
        var dumps: [(path: String, t: Double, counter: UInt32)] = []
        var written = 0
        renderer.onDumpWritten = { _, _, _ in written += 1 }
        let times: [Int: Double] = [10: 0.0167, 90: 3.0]   // chosen so that the square is clear of the digit plate
        for i in 1...frames {
            let wanted = times[i]
            if let wanted {
                let p = "\(out)/s1-dump-\(i).png"
                renderer.requestDump(path: p)
                dumps.append((p, wanted, 0))
            }
            let now = (wanted ?? Double(i) / 30) * 1000
            rt.restartClock()
            let frame = rt.advance(to: max(now, 17))
            frame.time = Float(now / 1000)   // the card's position depends on this; the sim's rounding must not move it
            renderer.draw(frame, wall: 1000)   // a fixed wall clock: only the requested dumps fire
            if wanted != nil { dumps[dumps.count - 1].counter = renderer.lastCounterShown }
            RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.002))
        }
        _ = pump(until: { written == dumps.count })
        check("both dumps written", written == dumps.count, "\(written)")
        _ = pump(until: { false }, seconds: 0.5)   // the last GPU handlers report on the main thread
        let report = renderer.takeStats()
        print(String(format: "INFO render %@: gpu_ms %.2f, encode_ms %.2f, %d vertices, dropped %d, gpu errors %d",
                     report.drawable, report.gpuMs, report.encodeMs, report.vertices, report.dropped, report.gpuErrors))
        check("the renderer reports the drawable size", report.drawable == "3456x2234", report.drawable)
        check("no GPU errors", report.gpuErrors == 0)
        check("the vertex count includes the load", report.vertices >= ProbeMesh.vertexCount * 2, "\(report.vertices)")
        check("GPU time was measured", report.gpuMs > 0, "\(report.gpuMs)")
        check("the drawable wait was measured", !report.waits.isEmpty, "\(report.waits.count) samples, max \(report.waits.max() ?? 0) ms")

        // ---- what the dumps contain --------------------------------------------------------------------------------------
        guard dumps.count == 2, let a = Pixels(dumps[0].path), let b = Pixels(dumps[1].path) else { check("dumps readable", false); exit(1) }
        check("dump has the drawable's size", a.width == 3456 && a.height == 2234, "\(a.width)x\(a.height)")
        var differing = 0, total = 0
        for y in stride(from: 0, to: a.height, by: 16) { for x in stride(from: 0, to: a.width, by: 16) {
            let p = a.at(x, y), q = b.at(x, y); total += 1
            if abs(p.r - q.r) + abs(p.g - q.g) + abs(p.b - q.b) > 12 { differing += 1 }
        } }
        check("two dumps differ", differing > 20, "\(differing) of \(total) sampled pixels")

        for (name, p, d) in [("first", a, dumps[0]), ("second", b, dumps[1])] {
            let (sx, sy) = squareCentre(d.t, p.width, p.height)
            let s = p.at(sx, sy)
            check("\(name) dump: the moving square is where its path says", s.g > 200 && s.b > 160 && s.r < 170, "\(sx),\(sy) = \(s)")
            let border = p.at(2, p.height / 2)
            check("\(name) dump: the border reaches the drawable's edge", border.r > 200 && border.g < 140, "\(border)")
            var ok = true, seen = ""
            var value = d.counter, expected = [UInt32](repeating: 0, count: 8)
            for slot in (0..<8).reversed() { expected[slot] = value % 10; value /= 10 }
            for slot in 0..<8 {
                let bits = digitSegments(p, slot: slot)
                seen += String(format: "%02x ", bits)
                if bits != SEGMENTS[Int(expected[slot])] { ok = false }
            }
            check("\(name) dump: the Metal digits show counter \(d.counter)", ok, seen)

            // the glow pass, blur and combine: light spills beyond the square but not over the far background
            let extent = Int(0.11 * Double(p.height) / 2)
            let side = sx < p.width / 2 ? 1 : -1
            let near = p.at(sx + side * (extent + 18), sy), far = p.at(sx + side * (extent + 700), sy)
            check("\(name) dump: the bloom is visible next to the square", near.g > far.g + 12, "near \(near), far \(far)")

            // the CA overlay was composited over the Metal pixels
            var bright = 0
            for y in 30..<280 { for x in 56..<1400 {
                let c = p.at(x, y)
                if c.r > 190 && c.g > 195 && c.b > 200 { bright += 1 }
            } }
            check("\(name) dump: the CA overlay text is present", bright > 2000, "\(bright) ink pixels")
        }

        // ---- releasing and restarting ----------------------------------------------------------------------------------
        rt.detach(renderer)
        renderer.releaseFrameResources()
        check("after the last view stops, no renderer stays attached", rt.active.isEmpty)
        _ = pump(until: { false }, seconds: 0.2)
        rt.attach(renderer)
        check("a second show restarts the clock", rt.nowMs() < 1000 && rt.frame.time < 10, "\(rt.nowMs()) ms")
        let beforeRestart = renderer.drawablesRequested
        renderer.draw(rt.advance(to: 40), wall: 1000)
        check("targets and ring are rebuilt after a release", renderer.drawablesRequested == beforeRestart + 1 && renderer.takeStats().frames > 0)
        rt.detach(renderer)

        print(failures == 0 ? "ALL PASS" : "\(failures) FAILED")
        exit(failures == 0 ? 0 : 1)
    }
}
