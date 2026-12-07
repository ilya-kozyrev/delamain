// s3-scenario: the Swift side of the S3 checks (METAL-PORT.md, section 4.2 S3).
// Build: swiftc ... saver/*.swift saver/metal/*.swift saver/tests/s3-scenario.swift -o s3-scenario (see s3-offscreen.sh)
// Usage:
//   s3-scenario dump <scenario.json> <out.json>     the soft and sharp streams after the scenario (s3-painter-parity.mjs)
//   s3-scenario bench [--vertices N] [--runs N]       tessellation time of N vertices (default 209 000, the budget is 209 715) of a mixed frame
//   s3-scenario frame <resources> <scenario.json> <out dir> [--views home,plaza] [--times 1000] [--size 1728x1117] [--dpr 2]
//       the painter test card over the static city, through StaticScene.encode (the encoder metal-frame and the saver
//       use) with PainterRenderer as the PainterPass; writes painter-<view>-<T>.png
// The scenario format is tests/s3-play.mjs's: one [method, ...arguments] per call.
import AppKit
import Foundation
import ImageIO
import Metal

/// A scenario compiled once into calls on a PainterAPI, so a replay costs what the painter costs.
final class PainterScript: FrameScenario {
    let name: String
    var times: [Double] = [1000]
    private var calls: [(PainterAPI, inout [String: PaintGradient]) -> Void] = []

    init(file: URL) throws {
        name = file.deletingPathExtension().lastPathComponent
        guard let root = try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any],
              let list = root["calls"] as? [[Any]] else { throw SceneError("\(file.path): no calls") }
        var images: [String: PaintImage] = [:]
        for (k, v) in root["images"] as? [String: [Double]] ?? [:] { images[k] = PaintImage(name: k, width: v[0], height: v[1]) }
        for (i, call) in list.enumerated() { calls.append(try PainterScript.compile(call, images: images, at: i)) }
    }

    func play(_ g: PainterAPI) {
        var grads: [String: PaintGradient] = [:]
        for c in calls { c(g, &grads) }
    }

    func build(frame: SimFrame, now: Double, painter: PainterAPI) {
        painter.reset()
        play(painter)
        frame.soft = painter.soft; frame.sharp = painter.sharp
    }

    private static func compile(_ call: [Any], images: [String: PaintImage], at index: Int) throws -> (PainterAPI, inout [String: PaintGradient]) -> Void {
        guard let op = call.first as? String else { throw SceneError("call \(index): no method") }
        let a = Array(call.dropFirst())
        func d(_ i: Int) throws -> Double {
            guard i < a.count, let n = a[i] as? NSNumber else { throw SceneError("call \(index) \(op): argument \(i) is not a number") }
            return n.doubleValue
        }
        func ds(_ i: Int) throws -> [Double] {
            guard i < a.count, let v = a[i] as? [NSNumber] else { throw SceneError("call \(index) \(op): argument \(i) is not a list of numbers") }
            return v.map(\.doubleValue)
        }
        func pts(_ i: Int) throws -> [SIMD2<Double>] {
            guard i < a.count, let v = a[i] as? [[NSNumber]] else { throw SceneError("call \(index) \(op): argument \(i) is not a list of points") }
            return v.map { SIMD2($0[0].doubleValue, $0[1].doubleValue) }
        }
        func image(_ i: Int) throws -> PaintImage {
            guard i < a.count, let n = a[i] as? String, let im = images[n] else { throw SceneError("call \(index) \(op): unknown image") }
            return im
        }
        /// A colour or a gradient: a CSS string, [r, g, b, a] in 0...1, or {"gradient": id}.
        func style(_ v: Any) throws -> (inout [String: PaintGradient]) -> PaintStyle {
            if let s = v as? String { let st = PaintStyle.css(s); return { _ in st } }
            if let n = v as? [NSNumber] {
                let c = n.map(\.doubleValue)
                let st = PaintStyle.rgba(PaintColor(c[0], c[1], c[2], c.count > 3 ? c[3] : .nan))
                return { _ in st }
            }
            if let o = v as? [String: Any], let id = o["gradient"] as? String { return { g in g[id].map { .gradient($0) } ?? .css("") } }
            throw SceneError("call \(index) \(op): not a style")
        }
        switch op {
        case "set":
            guard let key = a.first as? String, a.count == 2 else { throw SceneError("call \(index): set needs a property and a value") }
            switch key {
            case "fillStyle": let s = try style(a[1]); return { g, gr in g.fillStyle = s(&gr) }
            case "strokeStyle": let s = try style(a[1]); return { g, gr in g.strokeStyle = s(&gr) }
            case "lineWidth": let v = try d(1); return { g, _ in g.lineWidth = v }
            case "globalAlpha": let v = try d(1); return { g, _ in g.globalAlpha = v }
            case "depth": let v = try d(1); return { g, _ in g.depth = v }
            case "globalCompositeOperation":
                let v: PaintComposite = (a[1] as? String) == "lighter" ? .lighter : .sourceOver
                return { g, _ in g.globalCompositeOperation = v }
            default: throw SceneError("call \(index): set \(key) is not a painter property")
            }
        case "radial":
            let id = a[0] as? String ?? "", v = try (1...6).map(d)
            return { g, gr in gr[id] = g.createRadialGradient(v[0], v[1], v[2], v[3], v[4], v[5]) }
        case "linear":
            let id = a[0] as? String ?? "", v = try (1...4).map(d)
            return { g, gr in gr[id] = g.createLinearGradient(v[0], v[1], v[2], v[3]) }
        case "stop":
            let id = a[0] as? String ?? "", t = try d(1), s = try style(a[2])
            return { _, gr in gr[id]?.addColorStop(t, s(&gr)) }
        case "save": return { g, _ in g.save() }
        case "restore": return { g, _ in g.restore() }
        case "beginPath": return { g, _ in g.beginPath() }
        case "closePath": return { g, _ in g.closePath() }
        case "fill": return { g, _ in g.fill() }
        case "stroke":
            if a.isEmpty { return { g, _ in g.stroke() } }
            let m = Int(try d(0)); return { g, _ in g.stroke(mode: m) }
        case "translate": let x = try d(0), y = try d(1); return { g, _ in g.translate(x, y) }
        case "scale": let x = try d(0), y = try d(1); return { g, _ in g.scale(x, y) }
        case "rotate": let r = try d(0); return { g, _ in g.rotate(r) }
        case "moveTo": let x = try d(0), y = try d(1); return { g, _ in g.moveTo(x, y) }
        case "lineTo": let x = try d(0), y = try d(1); return { g, _ in g.lineTo(x, y) }
        case "arc": let v = try (0...4).map(d); return { g, _ in g.arc(v[0], v[1], v[2], v[3], v[4]) }
        case "ellipse": let v = try (0...6).map(d); return { g, _ in g.ellipse(v[0], v[1], v[2], v[3], v[4], v[5], v[6]) }
        case "fillRect": let v = try (0...3).map(d); return { g, _ in g.fillRect(v[0], v[1], v[2], v[3]) }
        case "ribbon":
            let p = try pts(0), s = try style(a[1]), w = try ds(2), al = try ds(3), m = a.count > 4 ? Int(try d(4)) : 9
            return { g, gr in g.ribbon(p, s(&gr), w, al, mode: m) }
        case "trail":
            let p = try pts(0), s = try style(a[1]), w = try d(2)
            return { g, gr in g.trail(p, s(&gr), w) }
        case "uplight":
            let p = try pts(0), c = try ds(1), gain = try d(2), gains = a.count > 3 ? (a[3] as? [NSNumber])?.map(\.doubleValue) : nil
            return { g, _ in g.uplight(p, SIMD3(c[0], c[1], c[2]), gain, gains) }
        case "drawImage":
            let im = try image(0), x = try d(1), y = try d(2)
            if a.count > 3 { let w = try d(3), h = try d(4); return { g, _ in g.drawImage(im, x, y, w, h) } }
            return { g, _ in g.drawImage(im, x, y) }
        case "preload": let im = try image(0); return { g, _ in g.preload(im) }
        default: throw SceneError("call \(index): unknown method \(op)")
        }
    }
}

@main
enum S3Scenario {
    static func main() {
        var args = Array(CommandLine.arguments.dropFirst())
        func option(_ name: String) -> String? {
            guard let i = args.firstIndex(of: name), i + 1 < args.count else { return nil }
            defer { args.removeSubrange(i...(i + 1)) }
            return args[i + 1]
        }
        let command = args.isEmpty ? "" : args.removeFirst()
        do {
            switch command {
            case "dump" where args.count == 2:
                try dump(URL(fileURLWithPath: args[0]), to: URL(fileURLWithPath: args[1]))
            case "bench":
                let target = Int(option("--vertices") ?? "") ?? 209_000, runs = Int(option("--runs") ?? "") ?? 60
                bench(target: target, runs: runs)
            case "frame":
                let views = (option("--views") ?? "home,plaza").split(separator: ",").map(String.init)
                let times = (option("--times") ?? "1000").split(separator: ",").compactMap { Double($0) }
                let size = (option("--size") ?? "1728x1117").split(separator: "x").compactMap { Double($0) }
                let dpr = Double(option("--dpr") ?? "2") ?? 2
                guard args.count == 3, size.count == 2 else { fallthrough }
                try frame(resources: URL(fileURLWithPath: args[0]), scenario: URL(fileURLWithPath: args[1]), out: URL(fileURLWithPath: args[2]),
                          views: views, times: times, width: size[0], height: size[1], dpr: dpr)
            default:
                FileHandle.standardError.write("usage: s3-scenario dump <scenario> <out.json> | bench [--vertices N] [--runs N] | frame <resources> <scenario> <out dir> [--views ..] [--times ..]\n".data(using: .utf8)!)
                exit(2)
            }
        } catch {
            FileHandle.standardError.write("s3-scenario: \(error)\n".data(using: .utf8)!)
            exit(1)
        }
    }

    static func dump(_ file: URL, to out: URL) throws {
        let p = Painter()
        try PainterScript(file: file).play(p)
        func stream(_ s: PainterStream) -> [String: Any] {
            ["vertices": s.vertices.map { $0.isNaN ? "NaN" as Any : Double($0) as Any },
             "batches": s.batches.map { ["start": $0.start, "count": $0.count, "image": $0.image?.name as Any? ?? NSNull(), "lighter": $0.lighter] as [String: Any] }]
        }
        let o: [String: Any] = ["soft": stream(p.soft), "sharp": stream(p.sharp), "total": p.vertices, "overflow": p.overflow, "unbalanced": p.unbalanced]
        var data = try JSONSerialization.data(withJSONObject: o)
        // JSON has no NaN: painter.js writes NaN for an unparsable colour; the parity reads the bare token back as NaN
        data = Data(String(decoding: data, as: UTF8.self).replacingOccurrences(of: "\"NaN\"", with: "NaN").utf8)
        try data.write(to: out)
    }

    /// A frame of the kinds of work the live city gives the painter (section 1.9): taxi trails, rings, gradients, joins,
    /// caps, sprites, uplights, repeated until `target` vertices. The time covers reset + tessellation; making the two
    /// stream arrays the renderer copies is timed apart.
    static func bench(target: Int, runs: Int) {
        let p = Painter()
        let sprite = PaintImage(name: "c-a-l", width: 256, height: 256)
        func frame(_ g: Painter) {
            g.reset()
            var k = 0
            while g.vertices < target && g.overflow == 0 {   // the budget is 209 715: "210 k" is the whole of it
                let x = 200 + Double(k % 40) * 35, y = 80 + Double((k / 40) % 16) * 40, a = Double(k) * 0.37
                var trail: [SIMD2<Double>] = []
                for i in 0..<12 { trail.append(SIMD2(x - cos(a) * Double(70 - 6 * i) + 4 * sin(Double(i) * 0.8), y - sin(a) * Double(70 - 6 * i) + 3 * cos(Double(i)))) }
                g.trail(trail, .rgba(PaintColor(1, 0.9, 0.78, 1)), 2.2)
                g.save(); g.translate(x, y); g.rotate(a); g.drawImage(sprite, -9, -9, 18, 18); g.restore()
                g.globalCompositeOperation = .lighter
                g.strokeStyle = .rgba(PaintColor(0.4, 0.9, 1, 0.75)); g.lineWidth = 1.1
                g.beginPath(); g.ellipse(x, y + 10, 20, 10, 0, 0, Double.pi * 2); g.stroke()
                let r = g.createRadialGradient(x, y, 0, x, y, 25); r.addColorStop(0, .css("rgba(255,200,80,.5)")); r.addColorStop(1, .css("rgba(255,200,80,0)"))
                g.fillStyle = .gradient(r); g.beginPath(); g.ellipse(x, y, 25, 12, 0, 0, Double.pi * 2); g.fill()
                g.fillStyle = .css("#ffd24a"); g.beginPath(); g.arc(x + 12, y - 8, 3, 0, Double.pi * 2); g.fill()
                g.globalCompositeOperation = .sourceOver
                g.uplight([SIMD2(x, y), SIMD2(x + 10, y), SIMD2(x + 10, y - 20), SIMD2(x, y - 20)], SIMD3(255, 140, 60), 0.8, [1, 0.5, 0.5, 1])
                g.ribbon([SIMD2(x, y), SIMD2(x + 15, y - 10), SIMD2(x + 30, y), SIMD2(x + 15, y + 10), SIMD2(x, y)], .rgba(PaintColor(1, 0.6, 0.2, 0.85)), [3, 3, 3, 3, 3], [1, 1, 1, 1, 1])
                k += 1
            }
        }
        var tess: [Double] = [], copy: [Double] = []
        var made = 0, soft = 0, sharp = 0
        for i in 0..<(runs + 5) {
            let t0 = CFAbsoluteTimeGetCurrent()
            frame(p)
            let t1 = CFAbsoluteTimeGetCurrent()
            let s = p.soft, h = p.sharp
            let t2 = CFAbsoluteTimeGetCurrent()
            made = p.vertices; soft = s.batches.count; sharp = h.batches.count
            if i >= 5 { tess.append((t1 - t0) * 1000); copy.append((t2 - t1) * 1000) }
        }
        tess.sort(); copy.sort()
        print(String(format: "bench painter: %d vertices (%d soft batches, %d sharp), %d runs: tessellation ms median %.3f, p95 %.3f, max %.3f; stream arrays ms median %.3f; overflow %d",
                     made, soft, sharp, tess.count, tess[tess.count / 2], tess[min(tess.count - 1, Int(Double(tess.count) * 0.95))], tess.last ?? 0, copy[copy.count / 2], p.overflow))
    }

    static func frame(resources: URL, scenario file: URL, out: URL, views names: [String], times: [Double], width: Double, height: Double, dpr: Double) throws {
        let views: [String: CameraView?] = ["home": nil, "plaza": CameraView(z: 3, x: 680, y: 310), "towers": CameraView(z: 6, x: 850, y: 205)]
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else { throw SceneError("no Metal device") }
        try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        let shaders = ShaderCompiler(device: device, resources: resources, sabotage: false)
        let scene = try StaticScene(shaders: shaders, resources: resources)
        let pass = PainterRenderer(resources: resources)
        try pass.prepare(shaders: shaders)
        let script = try PainterScript(file: file)
        let painter = Painter()
        let w = Int((width * dpr).rounded()), h = Int((height * dpr).rounded())
        guard let targets = StaticScene.makeTargets(device: device, width: w, height: h) else { throw SceneError("no render targets") }
        let od = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: w, height: h, mipmapped: false)
        od.usage = [.renderTarget, .shaderRead]; od.storageMode = .private
        guard let output = device.makeTexture(descriptor: od), let ring = device.makeBuffer(length: RingLayout.slotBytes, options: .storageModeShared),
              let read = device.makeBuffer(length: w * h * 4, options: .storageModeShared) else { throw SceneError("no output") }

        let frame = SimFrame()
        frame.windowState = scene.city.baseWindowState
        script.build(frame: frame, now: 0, painter: painter)
        let bytes = ring.contents()
        memset(bytes, 0, RingLayout.slotBytes)
        frame.windowState.withUnsafeBytes { _ = memcpy(bytes + RingLayout.windows, $0.baseAddress!, $0.count) }
        let softOffset = RingLayout.painter, sharpOffset = softOffset + frame.soft.vertices.count * 4
        guard sharpOffset + frame.sharp.vertices.count * 4 <= RingLayout.slotBytes else { throw SceneError("painter streams overrun the ring slot") }
        frame.soft.vertices.withUnsafeBytes { if let b = $0.baseAddress { memcpy(bytes + softOffset, b, $0.count) } }
        frame.sharp.vertices.withUnsafeBytes { if let b = $0.baseAddress { memcpy(bytes + sharpOffset, b, $0.count) } }
        let fr = FrameRing(buffer: ring, base: 0, softOffset: softOffset, sharpOffset: sharpOffset)
        print("painter: \(frame.soft.vertexCount) soft vertices in \(frame.soft.batches.count) batches, \(frame.sharp.vertexCount) sharp in \(frame.sharp.batches.count)")

        for name in names {
            guard let v = views[name] else { throw SceneError("unknown view \(name)") }
            let c = v.map { StaticScene.clampCamera($0, width: width, height: height) } ?? StaticScene.homeCamera(width: width, height: height)
            let cam = StaticScene.cameraUniform(c, width: width, height: height)
            for t in times {
                guard let cb = queue.makeCommandBuffer() else { throw SceneError("no command buffer") }
                scene.encode(cb: cb, targets: targets, output: output, frame: frame, seconds: t / 1000, camera: cam, ring: fr, painter: pass, reduceMotion: false)
                if let blit = cb.makeBlitCommandEncoder() {
                    blit.copy(from: output, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(), sourceSize: MTLSize(width: w, height: h, depth: 1),
                              to: read, destinationOffset: 0, destinationBytesPerRow: w * 4, destinationBytesPerImage: w * h * 4)
                    blit.endEncoding()
                }
                cb.commit(); cb.waitUntilCompleted()
                if let error = cb.error { throw SceneError("GPU error: \(error)") }
                let path = out.appendingPathComponent("painter-\(name)-\(Int(t)).png")
                try writePNG(read, w, h, to: path)
                print("wrote \(path.path)")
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
