// The vector painter of the Metal city (S3, METAL-PORT.md sections 1.5, 3.1, 3.2): painter.js's Canvas-like API
// tessellated on the CPU into the two streams of section 3.1, and the PainterPass that draws them.
// PORTED_FROM viz/assets/gl/painter.js sha256:c0802961d172b775eab2b996ab2d3b3604f2ccfc8d391162e1bbc9612e9cb1de
//   (e08262a: `stroke(mode)`). Line for line where geometry is made: fans [0, j, j+1], ellipse point counts, ribbon
//   joins (4-segment quadratic corners) and caps (13 points), trail smoothing, gradient uv. Maths in Double as JS,
//   vertices in Float as the page's Float32Array (section 3.5, rule 6).
// DEVIATIONS from painter.js, all forced by the port's design, none visible in a frame:
//   - one stream per pass instead of one list of batches: a batch splits only on a texture or blend change inside its
//     stream (section 1.5); the order of draws inside each pass is the page's.
//   - past the 209 715-vertex budget painter.js throws out of the caller's frame; here the vertex is dropped and
//     counted in `overflow` (a throw would end the saver's frame the same way, but the host must not crash).
//   - `restore` with an empty stack throws in painter.js; here it is ignored and counted in `unbalanced`.
//   - modes 3 and 12 (`gpuBeam`, `smoke`) are out of the port (Contracts.swift); mode 6 (`drawImageOutline`, the flying
//     taxi's outline since 7c518d0) is in since the S8 merge, through Aquarium.swift's `PainterExtras`.
import Foundation
import ImageIO
import Metal

/// painter.js `createPainter`'s CPU half. Not thread-safe: the simulation fills it once per frame (section 3.1).
final class Painter: PainterExtras {
    // ---- state painter.js keeps on `g` ---------------------------------------------------------------------------------
    var depth = -0.97
    var fillStyle: PaintStyle = .css("#fff")
    var strokeStyle: PaintStyle = .css("#fff")
    var lineWidth = 1.0
    var globalAlpha = 1.0
    var globalCompositeOperation: PaintComposite = .sourceOver

    /// Vertices dropped past the budget, and restores without a save, since the last reset (see DEVIATIONS).
    private(set) var overflow = 0, unbalanced = 0

    private struct Matrix { var a = 1.0, b = 0.0, c = 0.0, d = 1.0, e = 0.0, f = 0.0 }
    private struct Saved {
        var m: Matrix, fill: PaintStyle, stroke: PaintStyle, width: Double, alpha: Double, blend: PaintComposite, depth: Double
    }
    private var m = Matrix()
    private var stack: [Saved] = []
    private var path: [[SIMD2<Double>]] = []
    private var hasSub = false                  // painter.js `sub`: the open subpath is path.last
    private var ellipseShape: [SIMD2<Double>]?
    private var colours: [String: SIMD4<Double>] = [:]
    private var uvScratch: [SIMD2<Double>] = []
    private var scratchP: [SIMD2<Double>] = [], scratchW: [Double] = [], scratchA: [Double] = []
    private var scratchSides: [(SIMD2<Double>, SIMD2<Double>)] = []
    private static let quadUV = [SIMD2<Double>(0, -1), SIMD2(1, -1), SIMD2(1, 1), SIMD2(0, 1)]

    // The two streams: raw storage sized for the whole budget, so tessellation never reallocates.
    private static let maxFloats = CityCounts.painterMaxVertices * 10
    private final class Store {
        let data = UnsafeMutablePointer<Float>.allocate(capacity: Painter.maxFloats)
        var used = 0                             // floats
        var batches: [PainterBatch] = []
        deinit { data.deallocate() }
        var stream: PainterStream { PainterStream(vertices: Array(UnsafeBufferPointer(start: data, count: used)), batches: batches) }
    }
    private let softStore = Store(), sharpStore = Store()

    init() {}

    var vertices: Int { (softStore.used + sharpStore.used) / 10 }
    var soft: PainterStream { softStore.stream }
    var sharp: PainterStream { sharpStore.stream }

    // ---- colour: painter.js `color()` ----------------------------------------------------------------------------------
    /// '#rgb' / '#rrggbb' (alpha 1), any other string by its runs of digits and dots (rgba(...)), an array as it is.
    /// A gradient object passed where a colour is read is "[object Object]" in JS: no digits, so white.
    func colour(_ s: PaintStyle) -> SIMD4<Double> {
        switch s {
        case .rgba(let c): return SIMD4(c.r, c.g, c.b, c.a)
        case .gradient: return SIMD4(1, 1, 1, 1)
        case .css(let text):
            if let c = colours[text] { return c }
            let c = Painter.parse(text)
            if colours.count > 2048 { colours.removeAll() }
            colours[text] = c
            return c
        }
    }

    static func parse(_ text: String) -> SIMD4<Double> {
        let chars = Array(text)
        if chars.first == "#" {
            var h = Array(chars.dropFirst())
            if h.count == 3 { h = h.flatMap { [$0, $0] } }
            // parseInt(slice, 16): the leading hex digits, NaN when there are none
            func hex(_ i: Int) -> Double {
                var v = 0.0, any = false
                for ch in h[min(i, h.count)..<min(i + 2, h.count)] {
                    guard let d = ch.hexDigitValue else { break }
                    v = v * 16 + Double(d); any = true
                }
                return any ? v : .nan
            }
            return SIMD4(hex(0) / 255, hex(2) / 255, hex(4) / 255, 1)
        }
        var runs: [Double] = [], cur = ""
        for ch in chars {
            if ch.isASCII && (ch.isNumber || ch == ".") { cur.append(ch) } else if !cur.isEmpty { runs.append(Double(cur) ?? .nan); cur = "" }
        }
        if !cur.isEmpty { runs.append(Double(cur) ?? .nan) }
        if runs.isEmpty { runs = [255, 255, 255] }
        func at(_ i: Int) -> Double { i < runs.count ? runs[i] : .nan }   // v[i] of a short match is undefined: NaN after /255
        return SIMD4(at(0) / 255, at(1) / 255, at(2) / 255, runs.count > 3 ? runs[3] : 1)
    }

    // ---- transform -----------------------------------------------------------------------------------------------------
    @inline(__always) private func point(_ x: Double, _ y: Double) -> SIMD2<Double> {
        SIMD2(m.a * x + m.c * y + m.e, m.b * x + m.d * y + m.f)
    }

    private static func inverse(_ p: SIMD2<Double>, _ t: [Double]) -> SIMD2<Double> {
        let d = t[0] * t[3] - t[1] * t[2], x = p.x - t[4], y = p.y - t[5]
        return SIMD2((x * t[3] - y * t[2]) / d, (y * t[0] - x * t[1]) / d)
    }

    // ---- emit: painter.js `emit()` -------------------------------------------------------------------------------------
    /// `varying` overrides the colour per point (its alpha is still multiplied by globalAlpha), as in painter.js.
    private func emit(_ pts: [SIMD2<Double>], _ style: PaintStyle, uvs: [SIMD2<Double>]? = nil, image: PaintImage? = nil,
                      mode inMode: Int = 0, varying: [SIMD4<Double>]? = nil) {
        guard pts.count >= 3 else { return }
        var mode = inMode
        var c: SIMD4<Double>
        var grad: PaintGradient?
        if case .gradient(let g) = style {
            grad = g
            mode = g.kind.rawValue
            // the most opaque stop; the first of equals wins (reduce keeps `a` unless `b` is strictly more opaque)
            guard var best = g.stops.first?.colour else { return }   // painter.js throws on a gradient without stops
            for s in g.stops.dropFirst() where colour(s.colour).w > colour(best).w { best = s.colour }
            c = colour(best)
        } else {
            c = colour(style)
        }
        let lighter = globalCompositeOperation == .lighter
        let glow = mode == 1 || mode == 2 || mode == 3 || mode == 8 || mode == 10
        let store = glow ? softStore : sharpStore
        let name = image?.name
        if store.batches.last.map({ $0.image?.name != name || $0.lighter != lighter }) ?? true {
            store.batches.append(PainterBatch(start: store.used / 10, count: 0, image: image, lighter: lighter))
        }

        // per point: uv and colour (painter.js computes them per emitted vertex; the values are the same)
        let n = pts.count
        let fm = Float(mode), fz = Float(depth), ga = globalAlpha
        if uvScratch.count < n { uvScratch = [SIMD2<Double>](repeating: .zero, count: n * 2) }
        var uv: [SIMD2<Double>] = []
        swap(&uv, &uvScratch)            // unique, so writing it does not copy
        defer { swap(&uv, &uvScratch) }
        for i in 0..<n { uv[i] = .zero }
        if let g = grad {
            for i in 0..<n {
                let v = Painter.inverse(pts[i], g.matrix)
                if mode == 1 { uv[i] = SIMD2((v.x - g.x) / g.r, (v.y - g.y) / g.r) }
                else {
                    let dx = g.x1 - g.x, dy = g.y1 - g.y
                    uv[i] = SIMD2(0, ((v.x - g.x) * dx + (v.y - g.y) * dy) / (dx * dx + dy * dy))
                }
            }
        } else if let uvs {
            for i in 0..<min(n, uvs.count) { uv[i] = uvs[i] }
        }
        // fans [0, j, j + 1]; the budget is shared by both streams, as painter.js's one Float32Array
        let room = Painter.maxFloats - softStore.used - sharpStore.used
        let triangles = n - 2, fit = min(triangles * 3, max(0, room / 10))
        overflow += triangles * 3 - fit
        var used = store.used
        let p = store.data
        let hasVarying = varying != nil
        @inline(__always) func put(_ i: Int) {
            let q = pts[i], vc = hasVarying && i < varying!.count ? varying![i] : c, t = uv[i]
            p[used] = Float(q.x); p[used + 1] = Float(q.y); p[used + 2] = fz
            p[used + 3] = Float(vc.x); p[used + 4] = Float(vc.y); p[used + 5] = Float(vc.z); p[used + 6] = Float(vc.w * ga)
            p[used + 7] = Float(t.x); p[used + 8] = Float(t.y); p[used + 9] = fm
            used += 10
        }
        var k = 0
        for j in 1...triangles {
            if k < fit { put(0); k += 1 }
            if k < fit { put(j); k += 1 }
            if k < fit { put(j + 1); k += 1 }
        }
        store.batches[store.batches.count - 1].count += fit
        store.used = used
    }

    // ---- state ---------------------------------------------------------------------------------------------------------
    func reset() {
        softStore.used = 0; sharpStore.used = 0
        softStore.batches.removeAll(keepingCapacity: true); sharpStore.batches.removeAll(keepingCapacity: true)
        path = []; hasSub = false; stack = []; m = Matrix()   // hasSub: S3 review nit 4 (lineTo after reset without beginPath)
        globalAlpha = 1; depth = -0.97; globalCompositeOperation = .sourceOver
        overflow = 0; unbalanced = 0
    }

    func save() {
        stack.append(Saved(m: m, fill: fillStyle, stroke: strokeStyle, width: lineWidth, alpha: globalAlpha, blend: globalCompositeOperation, depth: depth))
    }

    func restore() {
        guard let s = stack.popLast() else { unbalanced += 1; return }
        m = s.m; fillStyle = s.fill; strokeStyle = s.stroke; lineWidth = s.width; globalAlpha = s.alpha
        globalCompositeOperation = s.blend; depth = s.depth
    }

    func translate(_ x: Double, _ y: Double) { m.e += m.a * x + m.c * y; m.f += m.b * x + m.d * y }
    func scale(_ x: Double, _ y: Double) { m.a *= x; m.b *= x; m.c *= y; m.d *= y }
    func rotate(_ a: Double) {
        let c = cos(a), s = sin(a), (a0, b, c0, d) = (m.a, m.b, m.c, m.d)
        m.a = a0 * c + c0 * s; m.b = b * c + d * s; m.c = c0 * c - a0 * s; m.d = d * c - b * s
    }

    // ---- paths ---------------------------------------------------------------------------------------------------------
    func beginPath() { path = []; hasSub = false; ellipseShape = nil }
    func moveTo(_ x: Double, _ y: Double) { path.append([point(x, y)]); hasSub = true }
    func lineTo(_ x: Double, _ y: Double) {
        if !hasSub { moveTo(x, y) } else { path[path.count - 1].append(point(x, y)) }
    }
    func closePath() {
        if hasSub, let first = path.last?.first { path[path.count - 1].append(first) }
    }
    func arc(_ x: Double, _ y: Double, _ r: Double, _ a: Double, _ b: Double) { ellipse(x, y, r, r, 0, a, b) }

    func ellipse(_ x: Double, _ y: Double, _ rx: Double, _ ry: Double, _ rot: Double, _ a: Double, _ b: Double) {
        if !hasSub && b - a >= Double.pi * 2 - 0.01 && rot == 0 {
            ellipseShape = [point(x - rx, y - ry), point(x + rx, y - ry), point(x + rx, y + ry), point(x - rx, y + ry)]
        }
        let n = max(12, Int((abs(b - a) * max(6, sqrt(max(rx, ry)) * 4)).rounded(.up)))
        for i in 0...n {
            let t = a + (b - a) * Double(i) / Double(n), u = cos(t) * rx, v = sin(t) * ry
            let X = x + u * cos(rot) - v * sin(rot), Y = y + u * sin(rot) + v * cos(rot)
            if !hasSub { moveTo(X, Y) } else { lineTo(X, Y) }
        }
    }

    func fill() {
        if let shape = ellipseShape {
            if case .gradient = fillStyle {} else {
                emit(shape, fillStyle, uvs: [SIMD2(-1, -1), SIMD2(1, -1), SIMD2(1, 1), SIMD2(-1, 1)], mode: 7)
                return
            }
        }
        for poly in path { emit(poly, fillStyle) }
    }

    /// painter.js `stroke()` without a mode: a wide translucent line is a soft halo (8), otherwise a sharp line (9).
    func stroke() {
        stroke(mode: lineWidth > 2 && colour(strokeStyle).w < 0.5 ? 8 : 9)
    }

    func stroke(mode: Int) {
        let w = lineWidth * (m.a * m.a + m.b * m.b).squareRoot()
        for poly in path {
            ribbon(poly, strokeStyle, [Double](repeating: w, count: poly.count), [Double](repeating: 1, count: poly.count), mode: mode)
        }
    }

    func fillRect(_ x: Double, _ y: Double, _ w: Double, _ h: Double) {
        emit([point(x, y), point(x + w, y), point(x + w, y + h), point(x, y + h)], fillStyle)
    }

    // ---- ribbons -------------------------------------------------------------------------------------------------------
    /// Points are scene coordinates: painter.js does not apply the transform to ribbons, trails and uplights.
    func ribbon(_ source: [SIMD2<Double>], _ c: PaintStyle, _ ww: [Double], _ aa: [Double], mode: Int) {
        guard source.count >= 2 else { return }
        @inline(__always) func dist(_ p: SIMD2<Double>, _ q: SIMD2<Double>) -> Double { let d = p - q; return (d.x * d.x + d.y * d.y).squareRoot() }
        let isClosed = dist(source[0], source[source.count - 1]) < 0.001
        let N = source.count - (isClosed ? 1 : 0)
        // scratch arrays kept across calls (swapped out, so they stay unique while written)
        var P: [SIMD2<Double>] = [], W: [Double] = [], A: [Double] = [], sides: [(SIMD2<Double>, SIMD2<Double>)] = []
        swap(&P, &scratchP); swap(&W, &scratchW); swap(&A, &scratchA); swap(&sides, &scratchSides)
        defer { swap(&P, &scratchP); swap(&W, &scratchW); swap(&A, &scratchA); swap(&sides, &scratchSides) }
        P.removeAll(keepingCapacity: true); W.removeAll(keepingCapacity: true); A.removeAll(keepingCapacity: true)
        sides.removeAll(keepingCapacity: true)
        // rounded joins: each inner corner becomes a 4-segment quadratic from u through p to v
        for i in 0..<N {
            let p = source[i], a = source[(i + N - 1) % N], b = source[(i + 1) % N]
            let l = dist(p, a), r = dist(b, p)
            let lr = l * r
            let dot = ((p.x - a.x) * (b.x - p.x) + (p.y - a.y) * (b.y - p.y)) / (lr != 0 && !lr.isNaN ? lr : 1)
            let radius = min(ww[i] * 0.65, l * 0.3, r * 0.3)
            if (!isClosed && (i == 0 || i == N - 1)) || dot > 0.97 || radius < 0.01 { P.append(p); W.append(ww[i]); A.append(aa[i]); continue }
            let u = p + (a - p) * radius / l, v = p + (b - p) * radius / r
            for n in 0...4 {
                let t = Double(n) / 4, q = 1 - t
                P.append(q * q * u + 2 * q * t * p + t * t * v); W.append(ww[i]); A.append(aa[i])
            }
        }
        if isClosed { P.append(P[0]); W.append(W[0]); A.append(A[0]) }
        let n = P.count
        let closed = dist(P[0], P[n - 1]) < 0.001
        let rgba = colour(c)
        for i in 0..<n {
            let p = P[i]
            let a = P[i > 0 ? i - 1 : closed ? n - 2 : 0], b = P[i < n - 1 ? i + 1 : closed ? 1 : n - 1]
            let dx = b.x - a.x, dy = b.y - a.y, h = (dx * dx + dy * dy).squareRoot(), len = h != 0 ? h : 1, w = W[i] / 2
            sides.append((SIMD2(p.x - dy / len * w, p.y + dx / len * w), SIMD2(p.x + dy / len * w, p.y - dx / len * w)))
        }
        var quad = [SIMD2<Double>](repeating: .zero, count: 4), vary = [SIMD4<Double>](repeating: .zero, count: 4)
        for i in 1..<max(1, n) {
            var a = rgba, b = rgba
            a.w *= A[i - 1]; b.w *= A[i]
            quad[0] = sides[i - 1].0; quad[1] = sides[i].0; quad[2] = sides[i].1; quad[3] = sides[i - 1].1
            vary[0] = a; vary[1] = b; vary[2] = b; vary[3] = a
            emit(quad, c, uvs: Painter.quadUV, mode: mode, varying: vary)
        }
        guard !closed else { return }
        // round caps: a fan of 13 points around each open end
        for end in [false, true] {
            let i = end ? n - 1 : 0, p = P[i], q = P[end ? n - 2 : 1]
            let angle = atan2(p.y - q.y, p.x - q.x), w = W[i] / 2
            if w < 0.01 { continue }
            var cap = [p], uv = [SIMD2<Double>.zero]
            for j in 0..<13 {
                let t = angle - Double.pi / 2 + Double(j) * Double.pi / 12
                cap.append(SIMD2(p.x + cos(t) * w, p.y + sin(t) * w))
                uv.append(SIMD2(cos(t), sin(t)))
            }
            var cc = rgba
            cc.w *= A[i]
            let style = PaintStyle.rgba(PaintColor(cc.x, cc.y, cc.z, cc.w))
            if mode == 8 { emit(cap, style, uvs: uv, mode: 10) } else { emit(cap, style) }
        }
    }

    func trail(_ points: [SIMD2<Double>], _ c: PaintStyle, _ width: Double) {
        guard points.count >= 2 else { return }
        let last = points.count - 1
        var pts = points
        for i in 1..<max(1, last) { pts[i] = (points[i - 1] + points[i] * 2 + points[i + 1]) / 4 }
        let t = (0...last).map { Double($0) / Double(last) }
        ribbon(pts, c, t.map { width * $0 * 3 }, t.map { $0 * $0 * 0.12 }, mode: 8)
        ribbon(pts, c, t.map { width * $0 }, t.map { $0 * $0 * 0.72 }, mode: 9)
    }

    func uplight(_ points: [SIMD2<Double>], _ c: SIMD3<Double>, _ gain: Double, _ gains: [Double]?) {
        let col = SIMD4(c.x / 255, c.y / 255, c.z / 255, gain)
        emit(points, .rgba(PaintColor(col.x, col.y, col.z, col.w)), uvs: [SIMD2(0, 1), SIMD2(1, 1), SIMD2(1, 0), SIMD2(0, 0)], mode: 5,
             varying: gains?.map { SIMD4(col.x, col.y, col.z, gain * $0) })
    }

    // ---- gradients and images ------------------------------------------------------------------------------------------
    /// painter.js keeps only the outer circle: `gradient(1, x1, y1, r)`.
    func createRadialGradient(_ x0: Double, _ y0: Double, _ r0: Double, _ x1: Double, _ y1: Double, _ r1: Double) -> PaintGradient {
        PaintGradient(kind: .radial, x: x1, y: y1, r: r1, x1: 0, y1: 0, matrix: [m.a, m.b, m.c, m.d, m.e, m.f])
    }

    func createLinearGradient(_ x0: Double, _ y0: Double, _ x1: Double, _ y1: Double) -> PaintGradient {
        PaintGradient(kind: .linear, x: x0, y: y0, r: 0, x1: x1, y1: y1, matrix: [m.a, m.b, m.c, m.d, m.e, m.f])
    }

    func drawImage(_ image: PaintImage, _ x: Double, _ y: Double, _ w: Double, _ h: Double) {
        emit([point(x, y), point(x + w, y), point(x + w, y + h), point(x, y + h)], .rgba(PaintColor(1, 1, 1, 1)),
             uvs: [SIMD2(0, 0), SIMD2(1, 0), SIMD2(1, 1), SIMD2(0, 1)], image: image, mode: 4)
    }

    /// painter.js `drawImageOutline` (7c518d0): the image's quad in mode 6, the outline its alpha makes (the flying taxi's).
    func drawImageOutline(_ image: PaintImage, _ x: Double, _ y: Double, _ w: Double, _ h: Double, _ colour: PaintStyle) {
        emit([point(x, y), point(x + w, y), point(x + w, y + h), point(x, y + h)], colour,
             uvs: [SIMD2(0, 0), SIMD2(1, 0), SIMD2(1, 1), SIMD2(0, 1)], image: image, mode: 6)
    }

    /// painter.js uploads the texture here; the renderer loads it on first use, so this only records the name.
    private(set) var preloaded: Set<String> = []
    func preload(_ image: PaintImage) { preloaded.insert(image.name) }
}

// ---- the GPU half: painter.js `draw(emission)` ---------------------------------------------------------------------------
/// Draws one stream inside the renderer's glow or main pass (section 3.2): depth-tested, not written; per batch the blend
/// of `lighter` (source alpha, one) or source-over (source alpha, one minus source alpha), and the batch's texture.
final class PainterRenderer: PainterPass {
    private let resources: URL
    private var pipelines: [PassTarget: (normal: MTLRenderPipelineState, lighter: MTLRenderPipelineState)] = [:]
    private var depthTest: MTLDepthStencilState?
    private var sampler: MTLSamplerState?
    private var white: MTLTexture?
    private var device: MTLDevice?, queue: MTLCommandQueue?
    private var textures: [String: MTLTexture] = [:]
    private var missing: Set<String> = []
    private let lock = NSLock()

    /// `resources`: where the art lives (the bundle's Resources: `cp assets/gl/art/*.png`).
    init(resources: URL) { self.resources = resources }

    func prepare(shaders: ShaderLibraries) throws {
        let device = shaders.device
        let lib = try shaders.library("Painter")
        guard let vs = lib.makeFunction(name: "painter_vs"), let fs = lib.makeFunction(name: "painter_fs") else { throw SceneError("no painter shader functions") }
        let v = MTLVertexDescriptor()
        for (i, (f, o)) in [(MTLVertexFormat.float3, 0), (.float4, 12), (.float2, 28), (.float, 36)].enumerated() {
            v.attributes[i].format = f; v.attributes[i].offset = o; v.attributes[i].bufferIndex = 0
        }
        v.layouts[0].stride = 40
        func pipe(_ t: PassTarget, lighter: Bool) throws -> MTLRenderPipelineState {
            let d = MTLRenderPipelineDescriptor()
            d.label = "painter/\(t.sampleCount)/\(lighter ? "lighter" : "over")"
            d.vertexFunction = vs; d.fragmentFunction = fs; d.vertexDescriptor = v
            d.rasterSampleCount = t.sampleCount
            d.depthAttachmentPixelFormat = t.depth
            let c = d.colorAttachments[0]!
            c.pixelFormat = t.color
            c.isBlendingEnabled = true   // gl.blendFunc sets the colour and the alpha factors alike
            c.sourceRGBBlendFactor = .sourceAlpha; c.sourceAlphaBlendFactor = .sourceAlpha
            c.destinationRGBBlendFactor = lighter ? .one : .oneMinusSourceAlpha
            c.destinationAlphaBlendFactor = c.destinationRGBBlendFactor
            return try device.makeRenderPipelineState(descriptor: d)
        }
        for t in [PassTarget.glow, .main] { pipelines[t] = (try pipe(t, lighter: false), try pipe(t, lighter: true)) }
        let dd = MTLDepthStencilDescriptor()
        dd.depthCompareFunction = .lessEqual; dd.isDepthWriteEnabled = false
        let sd = MTLSamplerDescriptor()   // texture(): LINEAR_MIPMAP_LINEAR, LINEAR, CLAMP_TO_EDGE
        sd.minFilter = .linear; sd.magFilter = .linear; sd.mipFilter = .linear
        sd.sAddressMode = .clampToEdge; sd.tAddressMode = .clampToEdge
        let wd = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: 1, height: 1, mipmapped: false)
        guard let ds = device.makeDepthStencilState(descriptor: dd), let s = device.makeSamplerState(descriptor: sd),
              let w = device.makeTexture(descriptor: wd), let q = device.makeCommandQueue() else { throw SceneError("no painter states") }
        var px: [UInt8] = [255, 255, 255, 255]
        w.replace(region: MTLRegionMake2D(0, 0, 1, 1), mipmapLevel: 0, withBytes: &px, bytesPerRow: 4)
        depthTest = ds; sampler = s; white = w; self.device = device; queue = q
    }

    /// The texture of a painter image: loaded on first use like painter.js `texture(im)`, with mipmaps. A missing file
    /// draws white (and is reported once) rather than failing the frame.
    func texture(_ name: String) -> MTLTexture? {
        lock.lock(); defer { lock.unlock() }
        if let t = textures[name] { return t }
        if missing.contains(name) { return white }
        guard let device, let queue else { return white }
        let file = name.contains(".") ? name : name + ".png"
        do {
            let t = try StaticScene.texture(resources.appendingPathComponent(file), device: device)
            if let cb = queue.makeCommandBuffer(), let blit = cb.makeBlitCommandEncoder() {
                blit.generateMipmaps(for: t); blit.endEncoding(); cb.commit(); cb.waitUntilCompleted()
            }
            textures[name] = t
            return t
        } catch {
            missing.insert(name)
            NSLog("DelamainLive painter: \(error)")
            return white
        }
    }

    func encode(_ stream: PainterStream, target: PassTarget, encoder e: MTLRenderCommandEncoder, vertices: MTLBuffer, offset: Int, uniforms: ViewUniforms) {
        guard !stream.batches.isEmpty, let p = pipelines[target], let depthTest, let sampler else { return }
        let available = (vertices.length - offset) / 40   // the renderer truncates a stream that overruns its ring slot
        var u = uniforms
        e.setDepthStencilState(depthTest)
        e.setVertexBuffer(vertices, offset: offset, index: 0)
        e.setVertexBytes(&u, length: MemoryLayout<ViewUniforms>.stride, index: 1)
        e.setFragmentSamplerState(sampler, index: 0)
        for b in stream.batches where b.count > 0 {
            let count = min(b.count, available - b.start)
            guard count > 0 else { break }
            e.setRenderPipelineState(b.lighter ? p.lighter : p.normal)
            e.setFragmentTexture(b.image.map { texture($0.name) } ?? white, index: 0)
            e.drawPrimitives(type: .triangle, vertexStart: b.start, vertexCount: count)
        }
    }
}
