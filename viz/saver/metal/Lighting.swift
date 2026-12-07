// Street light by traffic, walls lit by an arrival, the light ceiling per building and the landing cap
// (METAL-PORT.md, sections 1.6 and 3.7; slice S5): lighting.js line for line, Double arithmetic in the page's order.
// PORTED_FROM viz/assets/gl/lighting.js sha256:f10368e60ffe62fecc1de7599d31711bbd6b9b03c5946658f046da19a07c676d
import Foundation

enum Lighting {
    /// `updateRoadTraffic(values, counts, lengths, dt)`: a three-minute density average. `values` is the page's
    /// Float32Array: each step is computed in Double and stored as Float.
    static func updateRoadTraffic(_ values: inout [Float], _ counts: [Int], _ lengths: [Double], _ dt: Double) {
        let a = -expm1(-jsMax(0, dt) / 180)
        for i in 0..<values.count {
            // One isolated car contributes nothing, even on the shortest road.
            let length = i < lengths.count ? jsOr(lengths[i], 0) : 0
            let density = jsMin(1, jsMax(0, Double(counts[i]) - 1) / jsMax(3, length / 60))
            let v = Double(values[i])
            values[i] = Float(v + (density - v) * a)
        }
    }

    // Fixed isometric ground metric.
    static func distance(_ a: SIMD2<Double>, _ b: SIMD2<Double>) -> Double { jsHypot(a.x - b.x, (a.y - b.y) * 2) }
    static func mix(_ a: SIMD2<Double>, _ b: SIMD2<Double>, _ t: Double) -> SIMD2<Double> { SIMD2(a.x + (b.x - a.x) * t, a.y + (b.y - a.y) * t) }
    static func cross(_ a: SIMD2<Double>, _ b: SIMD2<Double>) -> Double { a.x * b.y - a.y * b.x }
    static func crosses(_ a: SIMD2<Double>, _ b: SIMD2<Double>, _ c: SIMD2<Double>, _ d: SIMD2<Double>) -> Bool {
        let r = SIMD2(b.x - a.x, b.y - a.y), s = SIMD2(d.x - c.x, d.y - c.y), den = cross(r, s)
        if abs(den) < 1e-8 { return false }
        let q = SIMD2(c.x - a.x, c.y - a.y), t = cross(q, s) / den, u = cross(q, r) / den
        return t > 0.0001 && t < 0.9999 && u >= 0 && u <= 1
    }

    // Wall light (2026-11-05): ARRIVAL_PEAK on the receiving walls, PULSE_PEAK up the receiving building within PULSE_MS,
    // the drawn sum per building capped at ARRIVAL_CEILING.
    static let arrivalPeak = 1.8, pulsePeak = 0.7, pulseMs = 1000.0, arrivalCeiling = arrivalPeak + pulsePeak

    /// `arrivalFrame(beams, now)`: sets each beam's gain, pulse and wall light; returns the scale per lit building.
    static func arrivalFrame(_ beams: [ArrivalBeam], _ now: Double) -> [Int: Double] {
        var totals: [Int: Double] = [:]
        func smooth(_ t: Double) -> Double { t * t * (3 - 2 * t) }
        for b in beams {
            let dt = now - b.t, rise = b.rise ?? 170
            b.gain = dt < 0 ? 0 : dt < rise ? smooth(dt / rise) : dt < 850 ? 1 : smooth(jsMax(0, 1 - (dt - 850) / 1150))
            // The pulse front climbs from the base (u=0) to the roof (u=1); it fades in over 80 ms and out over its last 20 %.
            b.pulseU = jsMax(0, jsMin(1, dt / pulseMs))
            let pulse = b.pulse && b.building != nil && dt >= 0 && dt < pulseMs ? jsMin(1, dt / 80) * jsMin(1, (1 - b.pulseU) / 0.2) : 0
            b.wall = b.gain * arrivalPeak * (b.strength ?? 1); b.pulseLight = pulse * pulsePeak * (b.strength ?? 1)
            if b.levels == nil {
                var levels: [(id: Int, peak: Double)] = []
                for face in b.walls {
                    let peak = face.gains.reduce(jsOr(levels.first { $0.id == face.buildingId }?.peak ?? 0, 0)) { jsMax($0, $1) }
                    if let i = levels.firstIndex(where: { $0.id == face.buildingId }) { levels[i].peak = peak } else { levels.append((face.buildingId, peak)) }
                }
                b.levels = levels
            }
            for (id, peak) in b.levels! { totals[id] = jsOr(totals[id] ?? 0, 0) + peak * b.wall + (id == b.building?.id ? b.pulseLight : 0) }
        }
        return totals.mapValues { $0 > arrivalCeiling ? arrivalCeiling / $0 : 1 }
    }
}

/// An arrival wall: a receiving wall at full gain, or a slice of a neighbour's wall lit by distance and line of sight.
struct ArrivalFace { var points: [SIMD2<Double>], layer: Double, gains: [Double], buildingId: Int }

/// runtime.js `beam` record; `gain` ... `levels` are written by `arrivalFrame`.
final class ArrivalBeam {
    let walls: [ArrivalFace], x: Double, top: Double, bot: Double, building: SimBuilding?, col: SIMD3<Double>, t: Double
    let strength: Double?, rise: Double?, pulse: Bool
    var gain = 0.0, pulseU = 0.0, wall = 0.0, pulseLight = 0.0
    var levels: [(id: Int, peak: Double)]?
    init(walls: [ArrivalFace], x: Double, top: Double, bot: Double, building: SimBuilding?, col: SIMD3<Double>, t: Double,
         strength: Double?, rise: Double?, pulse: Bool) {
        self.walls = walls; self.x = x; self.top = top; self.bot = bot; self.building = building; self.col = col; self.t = t
        self.strength = strength; self.rise = rise; self.pulse = pulse
    }
}

/// `createArrivalWalls(buildings)`: footprints recovered from roofs, bucketed; `walls(target)` is cached per building id.
final class ArrivalWalls {
    private struct Record { let building: SimBuilding, walls: [SimSurface], edges: [(SIMD2<Double>, SIMD2<Double>)] }
    private let radius = 45.0, cell = 64.0
    private var records: [Record] = []
    private var buckets: [SIMD2<Int>: [Int]] = [:]
    private var cache: [Int: [ArrivalFace]] = [:]

    init(buildings: [SimBuilding]) {
        func pt(_ a: [Double]) -> SIMD2<Double> { SIMD2(a[0], a[1]) }
        for building in buildings {
            let walls = building.surfaces.filter { $0.kind == "wall" }
            // Recover ground footprints from the exported roof and its matching wall height.
            var edges: [(SIMD2<Double>, SIMD2<Double>)] = []
            for roof in building.surfaces where roof.kind == "roof" {
                guard let wall = walls.first(where: { w in roof.points.contains { Lighting.distance(pt($0), pt(w.points[2])) < 0.02 } }) else { continue }
                let h = wall.points[1][1] - wall.points[2][1]
                let q = roof.points.map { SIMD2($0[0], $0[1] + h) }
                for i in 0..<q.count { edges.append((q[i], q[(i + 1) % q.count])) }
            }
            if edges.isEmpty { for w in walls { edges.append((pt(w.points[0]), pt(w.points[1]))) } }
            records.append(Record(building: building, walls: walls, edges: edges))
            let points = edges.flatMap { [$0.0, $0.1] }
            guard !points.isEmpty else { continue }   // the page's bounds are ±Infinity: its loops never run
            let xs = points.map { $0.x }, ys = points.map { $0.y * 2 }
            for x in Int(floor(xs.min()! / cell))...Int(floor(xs.max()! / cell)) {
                for y in Int(floor(ys.min()! / cell))...Int(floor(ys.max()! / cell)) { buckets[SIMD2(x, y), default: []].append(records.count - 1) }
            }
        }
    }

    func callAsFunction(_ target: SimBuilding) -> [ArrivalFace] {
        if let hit = cache[target.id] { return hit }
        let source = SIMD2(target.ground[0], target.ground[1])
        var nearby: [Int] = [], seen = Set<Int>(), result: [ArrivalFace] = []
        for x in Int(floor((source.x - radius) / cell))...Int(floor((source.x + radius) / cell)) {
            for y in Int(floor((source.y * 2 - radius) / cell))...Int(floor((source.y * 2 + radius) / cell)) {
                for r in buckets[SIMD2(x, y)] ?? [] where seen.insert(r).inserted { nearby.append(r) }
            }
        }
        for face in target.surfaces where face.kind == "wall" {
            result.append(ArrivalFace(points: face.points.map { SIMD2($0[0], $0[1]) }, layer: face.layer, gains: [1, 1, 1, 1], buildingId: target.id))
        }
        for ri in nearby {
            let r = records[ri]
            if r.building.id == target.id { continue }
            let blockers = nearby.filter { $0 != ri && records[$0].building.id != target.id }
            func gain(_ p: SIMD2<Double>) -> Double {
                let t = Lighting.distance(source, p) / radius
                if t >= 1 { return 0 }
                if blockers.contains(where: { records[$0].edges.contains { Lighting.crosses(source, p, $0.0, $0.1) } }) { return 0 }
                let k = 1 - t
                return 0.45 * k * k * (3 - 2 * k)
            }
            for face in r.walls {
                let a = SIMD2(face.points[0][0], face.points[0][1]), b = SIMD2(face.points[1][0], face.points[1][1])
                let c = SIMD2(face.points[2][0], face.points[2][1]), d = SIMD2(face.points[3][0], face.points[3][1])
                let n = max(1, Int(ceil(Lighting.distance(a, b) / 3)))
                for i in 0..<n {
                    let t = Double(i) / Double(n), u = Double(i + 1) / Double(n), A = Lighting.mix(a, b, t), B = Lighting.mix(a, b, u), ga = gain(A), gb = gain(B)
                    if jsOr(ga, 0) == 0 && jsOr(gb, 0) == 0 { continue }
                    result.append(ArrivalFace(points: [A, B, Lighting.mix(d, c, u), Lighting.mix(d, c, t)], layer: face.layer, gains: [ga, gb, gb, ga], buildingId: r.building.id))
                }
            }
        }
        cache[target.id] = result
        return result
    }
}

/// A landing effect (runtime.js `landing`); `fade`, `env` and `k` are written by `Landing`.
final class LandingFX {
    let x: Double, y: Double, depth: Double, col: SIMD3<Double>, t: Double, scale: Double, kind: String, calm: Bool
    let sp: [SIMD3<Double>], crate: SIMD3<Double>?
    var fade: Double?, env = 0.0, k = 0.0
    init(x: Double, y: Double, depth: Double, col: SIMD3<Double>, t: Double, scale: Double, kind: String, calm: Bool, sp: [SIMD3<Double>], crate: SIMD3<Double>?) {
        self.x = x; self.y = y; self.depth = depth; self.col = col; self.t = t; self.scale = scale; self.kind = kind; self.calm = calm; self.sp = sp; self.crate = crate
    }
}

/// lighting.js `landing`: at most LANDING_MAX effects at once, their drawn sum scaled down to LANDING_BUDGET.
enum Landing {
    static let maxPlaying = 4, budget = 2.0, life = 1400.0, fadeMs = 200.0

    static func scale(_ kind: String) -> Double { kind == "delivery" ? 1 : 0.5 }

    /// Up in 60 ms, holds through the 150 ms flash, then eases out by LANDING_LIFE.
    static func envelope(_ e: LandingFX, _ now: Double) -> Double {
        let dt = now - e.t
        if dt < 0 || dt >= life { return 0 }
        let v = dt < 60 ? dt / 60 : dt < 150 ? 1 : 1 - { $0 * $0 * (3 - 2 * $0) }((dt - 150) / (life - 150))
        guard let fade = e.fade else { return v }
        return v * jsMax(0, 1 - (now - fade) / fadeMs)
    }

    static func admit(_ list: [LandingFX], _ e: LandingFX, _ now: Double) -> [LandingFX] {
        var out = list.filter { now - $0.t < life && ($0.fade == nil || now - $0.fade! < fadeMs) }
        var playing = out.filter { $0.fade == nil }
        func weight(_ x: LandingFX) -> Double { x === e ? x.scale : x.scale * envelope(x, jsMax(now, x.t + 60)) }   // still rising counts as its peak
        playing.append(e)
        while playing.count > maxPlaying {
            var w = playing[0]
            for b in playing.dropFirst() { let wb = weight(b), wa = weight(w); if wb < wa || wb == wa && b.t < w.t { w = b } }
            playing.remove(at: playing.firstIndex { $0 === w }!)
            if w === e { return out }
            w.fade = now
        }
        out.append(e)
        return out
    }

    /// Sets `env` and `k` (the shared budget factor) on every effect; returns k.
    @discardableResult
    static func frame(_ list: [LandingFX], _ now: Double) -> Double {
        var sum = 0.0
        for e in list { e.env = envelope(e, now); sum += e.scale * e.env }
        let k = sum > budget ? budget / sum : 1
        for e in list { e.k = k }
        return k
    }
}
