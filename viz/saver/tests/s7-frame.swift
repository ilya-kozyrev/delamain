// s7-frame: the Metal side of the S7 frozen frame (METAL-PORT.md, section 4.2 S7): the static city plus a working district's
// windows (`win` on the work instances) and halos (`workHalo`), with DistrictWork.swift run exactly as s7-ref.html runs the
// page's district-work.js (updates at 0, 1200 and T on the base window state), through StaticScene.encode; no painter.
// Build: swiftc ... saver/*.swift saver/metal/*.swift saver/tests/s7-frame.swift -o s7-frame (see s7-offscreen.sh)
// Usage: s7-frame <resources> <city.json> <out dir> <z,x,y> <T> <project>   -> work-L0.png ... work-L3.png
import AppKit
import Foundation
import ImageIO
import Metal

@main
enum S7Frame {
    static func main() {
        let a = CommandLine.arguments
        guard a.count == 7 else { FileHandle.standardError.write("usage: s7-frame <resources> <city.json> <out dir> <z,x,y> <T> <project>\n".data(using: .utf8)!); exit(2) }
        do { try run(res: URL(fileURLWithPath: a[1]), cityURL: URL(fileURLWithPath: a[2]), out: URL(fileURLWithPath: a[3]),
                     view: a[4].split(separator: ",").compactMap { Double($0) }, T: Double(a[5]) ?? 5300, project: a[6]) }
        catch { FileHandle.standardError.write("s7-frame: \(error)\n".data(using: .utf8)!); exit(1) }
    }

    static func city(_ url: URL) throws -> WorkCity {
        let raw = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any] ?? [:]
        func d(_ v: Any?) -> Double? { (v as? NSNumber)?.doubleValue }
        let projects = (raw["projects"] as? [[String: Any]] ?? []).map { p -> LiveProject in
            let m = p["mainPlot"] as? [String: Any]
            return LiveProject(id: p["id"] as? String ?? "", stages: p["stages"] as? [String] ?? [], tagPrefixes: p["tagPrefixes"] as? [String] ?? [],
                               zone: p["zone"] as? String ?? "", tower: Int(d(p["tower"]) ?? -1),
                               mainPlot: m.map { LivePlot(id: Int(d($0["id"]) ?? -1), x: d($0["X"]) ?? 0, y: d($0["Y"]) ?? 0, height: d($0["h"]) ?? 0) },
                               colour: p["colour"] as? String ?? "", plots: (p["plots"] as? [NSNumber] ?? []).map { $0.intValue },
                               light: d(p["light"]) ?? 0, closed: p["closed"] as? Bool ?? false, area: d(p["area"]) ?? 0)
        }
        let owners = (raw["plotOwners"] as? [[String: Any]] ?? []).map {
            LivePlotOwner(id: Int(d($0["id"]) ?? -1), owner: $0["owner"] as? String ?? "", dark: $0["dark"] as? Bool ?? false,
                          level: Int(d($0["level"]) ?? 0), reserved: $0["reserved"] as? Bool ?? false)
        }
        return WorkCity(projects: projects, plotOwners: owners)
    }

    static func run(res: URL, cityURL: URL, out: URL, view: [Double], T: Double, project: String) throws {
        guard view.count == 3, let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else { throw SceneError("bad view or no Metal device") }
        try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        let scene = try StaticScene(shaders: ShaderCompiler(device: device, resources: res, sabotage: false), resources: res)
        let sim = try SimData.load(from: res), work = try city(cityURL)
        let (width, height, dpr) = (1728.0, 1117.0, 2.0), w = Int(width * dpr), h = Int(height * dpr)
        guard let targets = StaticScene.makeTargets(device: device, width: w, height: h) else { throw SceneError("no targets") }
        let od = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: w, height: h, mipmapped: false)
        od.usage = [.renderTarget, .shaderRead]; od.storageMode = .private
        guard let output = device.makeTexture(descriptor: od), let ring = device.makeBuffer(length: RingLayout.slotBytes, options: .storageModeShared),
              let read = device.makeBuffer(length: w * h * 4, options: .storageModeShared) else { throw SceneError("no output") }
        let cam = StaticScene.cameraUniform(StaticScene.clampCamera(CameraView(z: view[0], x: view[1], y: view[2]), width: width, height: height), width: width, height: height)
        let base = scene.city.baseWindowState
        for level in 0...3 {
            let ground = EffectsGround(sim: sim)
            let working = Array(repeating: project, count: level)
            let dw = DistrictWork(ground: ground, feed: { [(city: work, working: working)] }, reduce: { false })
            for t in [0, 1200, T] { ground.windowState = base; dw.update(now: t, dt: 1.0 / 60) }
            let frame = SimFrame()
            frame.windowState = ground.windowState
            ground.fill(frame)
            memset(ring.contents(), 0, RingLayout.slotBytes)
            frame.windowState.withUnsafeBytes { _ = memcpy(ring.contents() + RingLayout.windows, $0.baseAddress!, $0.count) }
            guard let cb = queue.makeCommandBuffer() else { throw SceneError("no command buffer") }
            scene.encode(cb: cb, targets: targets, output: output, frame: frame, seconds: T / 1000, camera: cam,
                         ring: FrameRing(buffer: ring, base: 0, softOffset: RingLayout.painter, sharpOffset: RingLayout.painter), painter: nil, reduceMotion: false)
            if let blit = cb.makeBlitCommandEncoder() {
                blit.copy(from: output, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(), sourceSize: MTLSize(width: w, height: h, depth: 1),
                          to: read, destinationOffset: 0, destinationBytesPerRow: w * 4, destinationBytesPerImage: w * h * 4)
                blit.endEncoding()
            }
            cb.commit(); cb.waitUntilCompleted()
            if let e = cb.error { throw SceneError("GPU error: \(e)") }
            let info = CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
            let url = out.appendingPathComponent("work-L\(level).png")
            guard let provider = CGDataProvider(data: Data(bytes: read.contents(), count: w * h * 4) as CFData),
                  let image = CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGBitmapInfo(rawValue: info), provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent),
                  let dst = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil) else { throw SceneError("cannot write \(url.path)") }
            CGImageDestinationAddImage(dst, image, nil)
            guard CGImageDestinationFinalize(dst) else { throw SceneError("cannot write \(url.path)") }
            print("wrote \(url.path)  lit windows \(dw.litWindows)  work instances \(frame.workInstances.count / 7)")
        }
    }
}
