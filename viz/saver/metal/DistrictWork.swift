// "Work is happening here" (S7): district-work.js line for line, and what it and celebrations.js read from main.js `gpu`.
// PORTED_FROM viz/assets/gl/district-work.js sha256:55833035cd4af62ed8e598434c0a90a5848dea52eba04bd65cf2ef09c23a4565
// PORTED_FROM viz/assets/gl/main.js (setWorkWindows, writeWorkWindows) sha256:9c561a7089dc6b4474fdebef512a699a725689ec68bb144622424ebe8cf8d63a
// PORTED_FROM viz/assets/gl/growth.js (displayColour) sha256:b3d0edae592a7ee1aa7665a6612d6c70ac2d57432832332d7018864bab66eab0
// Out of the port: the test stand (`setDemo`, demo levels) and `stats()` beyond the lit-window count.
// Parity: tests/s7-parity.mjs runs the page's module in a Node vm against tests/s7-dump.swift (METAL-PORT.md, section 5.1).
import Foundation

// ---- the helpers celebrations.js and district-work.js declare alike -----------------------------------------------------
enum FX {
    static func clamp(_ v: Double, _ a: Double = 0, _ b: Double = 1) -> Double { max(a, min(b, v)) }
    static func smooth(_ a: Double, _ b: Double, _ v: Double) -> Double { let t = clamp((v - a) / (b - a)); return t * t * (3 - 2 * t) }
    static func mix(_ a: SIMD3<Double>, _ b: SIMD3<Double>, _ t: Double) -> SIMD3<Double> {
        SIMD3(a.x + (b.x - a.x) * t, a.y + (b.y - a.y) * t, a.z + (b.z - a.z) * t)
    }
    /// `Math.round`: halves go up.
    static func round(_ x: Double) -> Double { let r = x.rounded(.down); return x - r >= 0.5 ? r + 1 : r }

    /// `[1,3,5].map(i=>parseInt(String(s).slice(i,i+2),16)||0)`.
    static func hex(_ s: String) -> SIMD3<Double> {
        let u = Array(s.utf16)
        func part(_ i: Int) -> Double {
            guard i < u.count else { return 0 }
            var j = i, sign = 1.0, value = 0.0, digits = 0
            let end = min(u.count, i + 2)
            while j < end, u[j] == 32 || u[j] == 9 || u[j] == 10 { j += 1 }
            if j < end, u[j] == 45 || u[j] == 43 { if u[j] == 45 { sign = -1 }; j += 1 }
            while j < end, let d = Int(String(UnicodeScalar(UInt8(truncatingIfNeeded: u[j]))), radix: 16), u[j] < 128 { value = value * 16 + Double(d); digits += 1; j += 1 }
            return digits > 0 ? sign * value : 0
        }
        return SIMD3(part(1), part(3), part(5))
    }

    /// The modules' `rng(seed)`: FNV-1a over the seed's UTF-16 units, then a 32-bit mix per call.
    static func rng(_ seed: String) -> () -> Double {
        var h = jsHash(seed)
        return {
            h = (h ^ (h >> 15)) &* 2246822507
            h = (h ^ (h >> 13)) &* 3266489909
            h ^= h >> 16
            return Double(h) / 4294967296
        }
    }

    /// The colour arrays the modules hand to the painter: `[...c.map(v=>v/255),a]`.
    static func rgba(_ c: SIMD3<Double>, _ a: Double) -> PaintStyle { .rgba(PaintColor(c.x / 255, c.y / 255, c.z / 255, a)) }

    /// growth.js `displayColour`: the project colour lifted until its relative luminance reaches .26.
    private static var displayColours: [String: String] = [:]
    static func displayColour(_ hex: String) -> String {
        if let c = displayColours[hex] { return c }
        let ok = hex.utf16.count == 7 && hex.hasPrefix("#") && hex.dropFirst().allSatisfy { $0.isHexDigit && $0.isASCII }
        let c: [Double] = ok ? [1, 3, 5].map { Double(Int(String(Array(hex)[$0...($0 + 1)]), radix: 16)!) } : [150, 180, 210]
        func linear(_ v: Double) -> Double { let x = v / 255; return x <= 0.04045 ? x / 12.92 : pow((x + 0.055) / 1.055, 2.4) }
        var t = 0.0
        while t <= 1 {
            let out = c.map { FX.round($0 + (255 - $0) * t) }
            let w = [0.2126, 0.7152, 0.0722]
            var luminance = 0.0
            for i in 0..<3 { luminance += linear(out[i]) * w[i] }
            if luminance >= 0.26 {
                let result = "#" + out.map { String(format: "%02x", Int($0)) }.joined()
                displayColours[hex] = result
                return result
            }
            t += 0.025
        }
        return "#ffffff"
    }

    /// `Date.parse` for the ISO forms the server writes; nil where JS gives NaN.
    static func dateParse(_ s: String) -> Double? {
        let re = try! NSRegularExpression(pattern: #"^(\d{4})-(\d{2})-(\d{2})(?:T(\d{2}):(\d{2})(?::(\d{2})(?:\.(\d+))?)?(Z|[+-]\d{2}:\d{2})?)?$"#)
        let ns = s as NSString
        guard let m = re.firstMatch(in: s, range: NSRange(location: 0, length: ns.length)) else { return nil }
        func g(_ i: Int) -> String? { let r = m.range(at: i); return r.location == NSNotFound ? nil : ns.substring(with: r) }
        var parts = DateComponents()
        parts.year = Int(g(1)!); parts.month = Int(g(2)!); parts.day = Int(g(3)!)
        parts.hour = Int(g(4) ?? "0"); parts.minute = Int(g(5) ?? "0"); parts.second = Int(g(6) ?? "0")
        var cal = Calendar(identifier: .gregorian)
        let zone = g(8)
        // JS: a date-only form is UTC, a date-time form without a zone is local time
        if g(4) == nil || zone == "Z" { cal.timeZone = TimeZone(secondsFromGMT: 0)! }
        else if let z = zone {
            let sign = z.hasPrefix("-") ? -1 : 1, hm = z.dropFirst().split(separator: ":").compactMap { Int($0) }
            cal.timeZone = TimeZone(secondsFromGMT: sign * (hm[0] * 3600 + hm[1] * 60))!
        } else { cal.timeZone = .current }
        guard let date = cal.date(from: parts) else { return nil }
        let ms = (g(7).map { String($0.prefix(3)).padding(toLength: 3, withPad: "0", startingAt: 0) }).flatMap { Double($0) } ?? 0
        return (date.timeIntervalSince1970 * 1000).rounded() + ms
    }
}

/// `/city` as one object, so a territory is recomputed when the city is reloaded (district-work.js compares identity).
final class WorkCity {
    let projects: [LiveProject]
    let plotOwners: [LivePlotOwner]
    init(projects: [LiveProject], plotOwners: [LivePlotOwner]) { self.projects = projects; self.plotOwners = plotOwners }
}

/// What celebrations.js and district-work.js read from main.js `gpu` (and `gpu.growth`), plus the two window outputs.
final class EffectsGround {
    let sim: SimData
    let plots: [Int: SimPlot]
    let plotOrder: [SimPlot]
    let buildings: [Int: SimBuilding]
    /// `gpu.baseWindowCount`: scene.json `windows`, the first instances; the optional ones follow.
    let baseWindowCount: Int
    /// `growth.point(id, p)`: S6's lift; identity until S8 wires Growth.
    var point: (Int, SIMD2<Double>) -> SIMD2<Double> = { _, p in p }
    /// `growth.hubScale(id)`.
    var hubScale: (Int) -> Double = { _ in 1 }
    /// `growth.snapshot`: the /city the growth model was set with.
    var snapshot: () -> WorkCity? = { nil }
    /// `gpu.windowState` (4 floats per window, as the page's Float32Array) and `live.baseState`.
    var windowState: [Float]
    var baseState: [Float]?

    /// main.js `setWorkWindows` / `writeWorkWindows`: the working districts' window instances (7 floats each) and their
    /// states (4 each). `workCount` 0 draws nothing; the buffers keep their last contents, as WebGL's do.
    private(set) var workCount = 0
    private(set) var workInstances: [Float] = []
    private(set) var workStates: [Float] = []
    private(set) var workSerial = 0

    init(sim: SimData) {
        self.sim = sim
        plotOrder = sim.plots
        var p: [Int: SimPlot] = [:]
        for x in sim.plots where p[x.id] == nil { p[x.id] = x }
        plots = p
        buildings = Dictionary(sim.buildings.map { ($0.id, $0) }, uniquingKeysWith: { _, b in b })
        baseWindowCount = sim.windows.filter { !$0.optional }.count
        windowState = [Float](repeating: 0, count: sim.windows.count * 4)
    }

    func depth(_ layer: Double) -> Double { sim.depth(layer) }
    func building(_ id: Int?) -> SimBuilding? { id.flatMap { buildings[$0] } }
    func point(_ id: Int, _ p: [Double]) -> SIMD2<Double> { point(id, SIMD2(p[0], p[1])) }

    func setWorkWindows(_ instances: [Float]) {
        workCount = instances.count / 7
        if workCount == 0 { return }
        workInstances = instances
        workStates = [Float](repeating: 0, count: workCount * 4)
        workSerial += 1
    }

    func writeWorkWindows(_ states: [Float]) {
        if workCount == 0 { return }
        workStates.replaceSubrange(0..<min(states.count, workStates.count), with: states.prefix(workStates.count))
    }

    /// Fills a frame's work-window arrays: empty while no district works.
    func fill(_ frame: SimFrame) {
        frame.workInstances = workCount > 0 ? workInstances : []
        frame.workState = workCount > 0 ? workStates : []
    }
}

// ---- district-work.js --------------------------------------------------------------------------------------------------
enum DistrictGlow {
    static let share = [0, 0.14, 0.32, 0.58], road = [0, 0.16, 0.38, 0.7], cover = [0, 0.32, 0.62, 1.0], core = [0, 0.05, 0.11, 0.2]
    static let twinkles = [0.0, 6, 12, 20], motes = [0, 0.8, 1.8, 3.2], streaks = [0, 0.6, 1.4, 2.6]
    static let breath = 5000.0, swing = 0.15, ease = 1200.0
}
enum DistrictNeon {
    static let step = [14.0, 44], spill = 34.0, body = 12.0, point = 1.2
    static let colours: [SIMD3<Double>] = [SIMD3(255, 42, 214), SIMD3(64, 226, 255), SIMD3(255, 196, 72)]
}
enum DistrictTints { static let warm = 0.74; static let colours: [SIMD3<Double>] = [SIMD3(120, 235, 255), SIMD3(255, 110, 226), SIMD3(255, 214, 110)] }
enum DistrictCentre { static let dim = 0.5, noise = 0.4 }
enum DistrictBlink { static let period = [5000.0, 17000], speed = [1, 0.8, 1, 1.3], duty = 0.8, edge = 500.0 }
enum DistrictFacade { static let step = 3.2, floor = 4.2, width = 1.9, height = 2.6; static let budget = 20000 }
enum DistrictMote { static let life = 3600.0, rise = 46.0 }
enum DistrictStreak { static let speed = 150.0, length = 18.0, piece = 160.0, min = 30.0 }

enum DistrictWorkMath {
    static let land = 18.0, cell = 6.0
    static let warm = SIMD3<Double>(255, 226, 196), white = SIMD3<Double>(246, 244, 255)

    /// 0 working agents: nothing; 1; 2; 3 and more.
    static func levelOf(_ n: Double?) -> Int { let v = n ?? 0; return Int(max(0, min(3, (v.isNaN ? 0 : v).rounded(.down)))) }
    /// A table value at a continuous level.
    static func at(_ table: [Double], _ s: Double) -> Double {
        let c = FX.clamp(s, 0, 3), i = min(2, Int(c.rounded(.down)))
        return table[i] + (table[i + 1] - table[i]) * (c - Double(i))
    }
    /// `count` distinct items chosen from the seed alone, independent of the input order.
    static func pick(_ seed: String, _ ids: [Int], _ count: Int) -> [Int] {
        var pool = ids.sorted()
        let random = FX.rng(seed)
        var out: [Int] = []
        let n = min(count, pool.count)
        while out.count < n { out.append(pool.remove(at: Int((random() * Double(pool.count)).rounded(.down)))) }
        return out
    }
    /// Events of a steady stream: slot i starts at since + i/rate s; the alive ones as (i, age).
    static func stream(_ now: Double, _ since: Double, _ rate: Double, _ life: Double) -> [(i: Int, age: Double)] {
        var out: [(Int, Double)] = []
        if !(rate > 0) { return out }
        let period = 1000 / rate
        var i = max(0, ((now - since - life) / period).rounded(.down))
        let last = ((now - since) / period).rounded(.down)
        while i <= last {
            let age = now - since - i * period
            if age >= 0 && age < life { out.append((Int(i), age)) }
            i += 1
        }
        return out
    }
    /// The window grid of one wall as (p, along, up): columns by its length, floors by its height.
    static func facadeWindows(_ points: [SIMD2<Double>]) -> [(SIMD2<Double>, SIMD2<Double>, SIMD2<Double>)] {
        let a = points[0], b = points[1], c = points[2], d = points[3]
        let len = jsHypot(b.x - a.x, b.y - a.y), height = b.y - c.y
        let cols = Int((len / DistrictFacade.step).rounded(.down)), rows = Int((height / DistrictFacade.floor).rounded(.down))
        func at(_ u: Double, _ v: Double) -> SIMD2<Double> {
            let lo = SIMD2(a.x + (b.x - a.x) * u, a.y + (b.y - a.y) * u), hi = SIMD2(d.x + (c.x - d.x) * u, d.y + (c.y - d.y) * u)
            return SIMD2(lo.x + (hi.x - lo.x) * v, lo.y + (hi.y - lo.y) * v)
        }
        var out: [(SIMD2<Double>, SIMD2<Double>, SIMD2<Double>)] = []
        guard rows > 0, cols > 0 else { return out }
        for r in 0..<rows {
            for k in 0..<cols {
                let u = (Double(k) + 0.5) / Double(cols) - DistrictFacade.width / len / 2, v = (Double(r) + 0.5) / Double(rows) - DistrictFacade.height / height / 2
                let du = DistrictFacade.width / len, dv = DistrictFacade.height / height
                out.append((at(u, v), at(u + du, v), at(u, v + dv)))
            }
        }
        return out
    }
    /// 0...1 for a window or road light: on or off per slot of its own period by a hash of (window, slot), soft edges.
    static func blink(_ k: Int, _ now: Double, _ period: Double, _ offset: Double) -> Double {
        let x = now / period + offset, slot = x.rounded(.down)
        func on(_ s: Double) -> Bool {
            let si = UInt32(truncatingIfNeeded: Int64(s))
            var h = (UInt32(truncatingIfNeeded: k + 1) &* 2654435761) ^ (si &* 2246822519)
            h = (h ^ (h >> 15)) &* 3266489917
            return Double(h ^ (h >> 13)) / 4294967296 < DistrictBlink.duty
        }
        let a = on(slot), inSlot = (x - slot) * period
        if inSlot >= DistrictBlink.edge { return a ? 1 : 0 }
        let was: Double = on(slot - 1) ? 1 : 0, t = inSlot / DistrictBlink.edge
        return was + ((a ? 1 : 0) - was) * t
    }
}

/// One project's lit territory: its buildings, the scene windows that give way, its road lights, streets and facade grid.
final class WorkTerritory {
    struct Member { let b: SimBuilding; let plot: Int; let ground: SIMD2<Double>; let d: Double }
    struct Light { let p: SIMD2<Double>; let c: SIMD3<Double>; let r: Double; let key: Double; let period: Double; let offset: Double }
    struct Piece { let p: [SIMD2<Double>]; let len: Double }
    struct Facade { let instances: [Float]; let count: Int; let tint: [SIMD3<Double>]; let tone: [Float]; let period: [Float]; let offset: [Float] }
    let id: String, project: LiveProject, ground: SIMD2<Double>
    let buildings: [Member]
    let ids: [Int]
    let own: Set<Int>
    let old: [(i: Int, r: Double)]
    let grounds: [(x: Double, y: Double, own: Bool)]
    var cells: [Int: Bool] = [:]
    let colour: SIMD3<Double>, reach: Double, phase: Double
    var roads: [[SIMD2<Double>]] = []
    var streets: [Piece] = []
    var lights: [Light] = []
    var facade: Facade?

    init(id: String, project: LiveProject, ground: SIMD2<Double>, buildings: [Member], own: Set<Int>, old: [(Int, Double)],
         grounds: [(Double, Double, Bool)], colour: SIMD3<Double>, reach: Double) {
        self.id = id; self.project = project; self.ground = ground; self.buildings = buildings
        ids = buildings.map { $0.b.id }
        self.own = own; self.old = old.map { (i: $0.0, r: $0.1) }; self.grounds = grounds.map { (x: $0.0, y: $0.1, own: $0.2) }
        self.colour = colour; self.reach = reach; phase = FX.rng(id)() * 6.283
    }
}

final class DistrictWork: SimModule {
    final class Active { var s = 0.0, t: Double, since: Double, level: Int? = nil; var T: WorkTerritory; var demo = false
        init(now: Double, T: WorkTerritory) { t = now; since = now; self.T = T } }
    struct Roof { let p: SIMD2<Double>; let q: [SIMD2<Double>]?; let depth: Double; var k: Double }

    let ground: EffectsGround
    let feed: () -> [(city: WorkCity?, working: [String])]
    let reduce: () -> Bool
    private var cache: [String: (city: ObjectIdentifier?, T: WorkTerritory?)] = [:]
    private(set) var active: [(id: String, a: Active)] = []
    private var facadeKey = "", facadeStates: [Float] = []
    private var roofs: [Int: Roof] = [:]
    /// `last.windows`: the lit facade windows of the last update.
    private(set) var litWindows = 0

    init(ground: EffectsGround, feed: @escaping () -> [(city: WorkCity?, working: [String])], reduce: @escaping () -> Bool) {
        self.ground = ground; self.feed = feed; self.reduce = reduce
    }

    private func dist(_ a: SIMD2<Double>, _ b: SIMD2<Double>) -> Double { jsHypot(a.x - b.x, (a.y - b.y) * 2) }

    /// The project's own buildings: main plot plus the plots plotOwners gives it. Nil when unseated or empty.
    func territory(_ project: LiveProject, _ city: WorkCity?) -> WorkTerritory? {
        let key = project.id, cityID = city.map(ObjectIdentifier.init)
        if let old = cache[key], old.city == cityID { return old.T }
        var T: WorkTerritory?
        if !project.closed, let mp = project.mainPlot, let main = ground.plots[mp.id] {
            var ownList = [mp.id], own: Set<Int> = [mp.id]
            for o in city?.plotOwners ?? [] where o.owner == project.id && !o.reserved && !own.contains(o.id) { own.insert(o.id); ownList.append(o.id) }
            let mg = SIMD2(main.ground[0], main.ground[1])
            var seen = Set<Int>(), members: [WorkTerritory.Member] = []
            for id in ownList {
                guard let plot = ground.plots[id], let b = ground.building(plot.building), !seen.contains(b.id) else { continue }
                seen.insert(b.id)
                let g = SIMD2(plot.ground[0], plot.ground[1])
                members.append(.init(b: b, plot: id, ground: g, d: dist(g, mg)))
            }
            if !members.isEmpty {
                let raw = FX.hex(FX.displayColour(project.colour.isEmpty ? "#4fe3ff" : project.colour))
                let peak = max(1, raw.x, raw.y, raw.z), colourJS = SIMD3(raw.x * 255 / peak, raw.y * 255 / peak, raw.z * 255 / peak)
                let reach = max(40, members.map { $0.d + 20 }.max() ?? -.infinity)
                var how: [Int: Double] = [:]
                for m in members where how[m.b.id] == nil { how[m.b.id] = m.d }
                var old: [(Int, Double)] = []
                let owners = ground.sim.owners
                for (i, w) in ground.sim.windows.enumerated() {
                    let layer = Int(w.layer.rounded(.down))
                    if layer >= 0, layer < owners.count, let d = how[owners[layer]] { old.append((i, d / reach)) }
                }
                let grounds = ground.plotOrder.filter { dist(SIMD2($0.ground[0], $0.ground[1]), mg) < reach + DistrictWorkMath.land * 2 }
                    .map { ($0.ground[0], $0.ground[1], own.contains($0.id)) }
                let t = WorkTerritory(id: project.id, project: project, ground: mg, buildings: members, own: own, old: old, grounds: grounds,
                                      colour: colourJS, reach: reach)
                t.streets = streets(t)
                t.lights = roadLights(t)
                T = t
            }
        }
        cache[key] = (cityID, T)
        return T
    }

    private func inside(_ T: WorkTerritory, _ x0: Double, _ y0: Double) -> Bool {
        let cx = FX.round(x0 / DistrictWorkMath.cell), cy = FX.round(y0 / DistrictWorkMath.cell), key = Int(cx * 65536 + cy)
        if let v = T.cells[key] { return v }
        let x = cx * DistrictWorkMath.cell, y = cy * DistrictWorkMath.cell
        var best = Double.infinity, own = false
        for g in T.grounds {
            let dx = g.x - x, dy = (g.y - y) * 2, d = dx * dx + dy * dy
            if d < best { best = d; own = g.own }
        }
        let v = own && best <= DistrictWorkMath.land * DistrictWorkMath.land
        T.cells[key] = v
        return v
    }

    /// Lights scattered along its roads, nearest the tower first, each with a colour of its own.
    private func roadLights(_ T: WorkTerritory) -> [WorkTerritory.Light] {
        let random = FX.rng(T.id + "|lights"), colours = DistrictNeon.colours + [T.colour]
        var out: [(Int, WorkTerritory.Light)] = []
        for r in T.roads {
            var left = DistrictNeon.step[0] * random()
            for i in 1..<max(1, r.count) {
                let a = r[i - 1], b = r[i]
                left -= jsHypot(b.x - a.x, b.y - a.y)
                if left > 0 { continue }
                left = DistrictNeon.step[0] + (DistrictNeon.step[1] - DistrictNeon.step[0]) * random()
                let edge = FX.clamp(dist(b, T.ground) / T.reach)
                let c = colours[Int((random() * Double(colours.count)).rounded(.down))]
                let key = edge + random() * DistrictCentre.noise
                let period = DistrictBlink.period[0] + (DistrictBlink.period[1] - DistrictBlink.period[0]) * random()
                out.append((out.count, .init(p: b, c: c, r: edge, key: key, period: period, offset: random())))
            }
        }
        return out.sorted { $0.1.key != $1.1.key ? $0.1.key < $1.1.key : $0.0 < $1.0 }.map { $0.1 }
    }

    /// Its facades' window grid, in a fixed shuffled order; windows an ad covers are left out. 7 floats per window.
    func facades(_ T: WorkTerritory) -> WorkTerritory.Facade {
        if let f = T.facade { return f }
        let ads = ground.sim.ads
        func covered(_ p: SIMD2<Double>) -> Bool {
            ads.contains { a in
                let ux = a[1][0] - a[0][0], uy = a[1][1] - a[0][1], vx = a[3][0] - a[0][0], vy = a[3][1] - a[0][1], det = ux * vy - uy * vx
                let dx = p.x - a[0][0], dy = p.y - a[0][1], u = (dx * vy - dy * vx) / det, v = (ux * dy - uy * dx) / det
                return u >= 0 && u <= 1 && v >= 0 && v <= 1
            }
        }
        var all: [(key: Double, r: Double, q: [Double], n: Int)] = []
        let order = FX.rng(T.id + "|facade")
        for m in T.buildings {
            for f in m.b.surfaces where f.kind == "wall" && f.points.count >= 4 {
                let z = ground.depth(f.layer + 0.15) - 0.000002
                for (p, along, up) in DistrictWorkMath.facadeWindows(f.points.map { ground.point(m.b.id, $0) }) where !covered(p) {
                    let r = m.d / T.reach
                    all.append((r + order() * DistrictCentre.noise, r, [p.x, p.y, z, along.x - p.x, along.y - p.y, up.x - p.x, up.y - p.y], all.count))
                }
            }
        }
        all.sort { $0.key != $1.key ? $0.key < $1.key : $0.n < $1.n }
        let list = Array(all.prefix(DistrictFacade.budget))
        let seen = FX.rng(T.id + "|facade-tone")
        let warm = FX.mix(DistrictWorkMath.warm, T.colour, 0.15) / 255, neon = DistrictTints.colours.map { $0 / 255 }
        let instances = list.flatMap { $0.q.map { Float($0) } }
        let tint: [SIMD3<Double>] = list.map { _ in
            let v = seen()
            return v < DistrictTints.warm ? warm : neon[Int(((v - DistrictTints.warm) / (1 - DistrictTints.warm) * Double(neon.count)).rounded(.down))]
        }
        let tone = list.map { Float((0.62 + 0.3 * seen()) * (1 - DistrictCentre.dim * $0.r)) }
        let period = list.map { _ in Float(DistrictBlink.period[0] + (DistrictBlink.period[1] - DistrictBlink.period[0]) * seen()) }
        let offset = list.map { _ in Float(seen()) }
        let f = WorkTerritory.Facade(instances: instances, count: list.count, tint: tint, tone: tone, period: period, offset: offset)
        T.facade = f
        return f
    }

    /// Streets: every road resampled at 4 units, cut to runs over its own land, split into pieces of at most STREAK.piece.
    private func streets(_ T: WorkTerritory) -> [WorkTerritory.Piece] {
        var out: [WorkTerritory.Piece] = []
        for r in ground.sim.streetPaths {
            var run: [SIMD2<Double>] = []
            func flush() {
                if run.count >= 8 { T.roads.append(run.enumerated().filter { $0.offset % 2 == 0 }.map { $0.element }) }
                var s = 0
                while s < run.count - 1 {
                    var len = 0.0, e = s, piece = [run[s]]
                    while e < run.count - 1 && len < DistrictStreak.piece {
                        len += jsHypot(run[e + 1].x - run[e].x, run[e + 1].y - run[e].y)
                        e += 1; piece.append(run[e])
                    }
                    if len >= DistrictStreak.min { out.append(.init(p: piece, len: len)) }
                    s = e
                }
                run = []
            }
            let pts = r.p.map { SIMD2($0[0], $0[1]) }
            if pts.count > 1 {
                for i in 1..<pts.count {
                    let a = pts[i - 1], b = pts[i], n = max(1, Int((jsHypot(b.x - a.x, b.y - a.y) / 4).rounded(.up)))
                    for j in (i == 1 ? 0 : 1)...n {
                        let q = SIMD2(a.x + (b.x - a.x) * Double(j) / Double(n), a.y + (b.y - a.y) * Double(j) / Double(n))
                        if inside(T, q.x, q.y) { run.append(q) } else { flush() }
                    }
                }
            }
            flush()
        }
        return out
    }

    /// Live level per project from real working agents.
    private func levels() -> [(id: String, project: LiveProject, city: WorkCity, level: Int)] {
        var out: [(id: String, project: LiveProject, city: WorkCity, level: Int)] = []
        var has = Set<String>()
        for f in feed() {
            guard let city = f.city else { continue }
            var n: [String: Double] = [:]
            for id in f.working where !id.isEmpty { n[id, default: 0] += 1 }
            for p in city.projects {
                let level = DistrictWorkMath.levelOf(n[p.id])
                if level > 0 && !has.contains(p.id) { has.insert(p.id); out.append((p.id, p, city, level)) }
            }
        }
        return out
    }

    private func roofOf(_ b: SimBuilding) -> Roof {
        let roofSurfaces = b.surfaces.enumerated().filter { $0.element.kind == "roof" }
            .sorted { $0.element.layer != $1.element.layer ? $0.element.layer > $1.element.layer : $0.offset < $1.offset }
        let roof = roofSurfaces.first?.element
        let src = roof ?? b.surfaces.first { $0.kind == "wall" }
        let q = src.map { $0.points.map { ground.point(b.id, $0) } } ?? [SIMD2(b.ground[0], b.ground[1])]
        var sx = 0.0, sy = 0.0
        for p in q { sx += p.x }
        for p in q { sy += p.y }
        let x = sx / Double(q.count), y = roof != nil ? sy / Double(q.count) : q.map { $0.y }.min()!
        return Roof(p: SIMD2(x, y - 1), q: roof != nil ? q : nil,
                    depth: roof.map { ground.depth($0.layer) - 0.000003 } ?? ground.depth(0) - 0.000003, k: 1)
    }

    /// Strength eases towards the level (reduced motion: at once); a project stays until it has faded out.
    func update(now: Double, dt: Double) {
        let want = levels(), reduced = reduce()
        for w in want {
            guard let T = territory(w.project, w.city) else { active.removeAll { $0.id == w.id }; continue }
            let A: Active
            if let i = active.firstIndex(where: { $0.id == w.id }) { A = active[i].a } else { A = Active(now: now, T: T); active.append((w.id, A)) }
            if A.level != w.level { A.level = w.level; A.since = now }
            A.T = T; A.demo = false
        }
        let wanted = Set(want.map { $0.id })
        for (id, A) in active {
            if !wanted.contains(id), let l = A.level, l != 0 { A.level = 0; A.since = now }
            let step = reduced ? Double.infinity : (now - A.t) * 3 / DistrictGlow.ease
            A.t = now
            let level = Double(A.level ?? 0)
            A.s = A.s < level ? min(level, A.s + step) : max(level, A.s - step)
        }
        active.removeAll { ($0.a.level ?? 0) == 0 && $0.a.s <= 0 }
        // The scene's windows go out as the district's grid comes on (updateWindows has just reset the frame's state).
        for (_, A) in active {
            let cover = DistrictWorkMath.at(DistrictGlow.cover, A.s), on = min(1, A.s)
            for (i, r) in A.T.old {
                let k = 1 - on * (1 - FX.clamp((r - cover) / 0.1)), j = i * 4 + 3
                if k < 1 { ground.windowState[j] = ground.windowState[j] > 0 ? Float(Double(ground.windowState[j]) * k) : 0 }
            }
        }
        litWindows = lightFacades(now)
    }

    private func breath(_ T: WorkTerritory, _ now: Double) -> Double {
        reduce() ? 1 : 1 + DistrictGlow.swing * sin(now / DistrictGlow.breath * 6.283 + T.phase)
    }

    /// The working projects' grids in one GPU buffer, rebuilt when the set changes; only the lit state moves per frame.
    private func lightFacades(_ now: Double) -> Int {
        let list = active.map { $0.a }
        let key = list.map { "\($0.T.id):\(facades($0.T).count)" }.joined(separator: "\n")
        if key != facadeKey {
            facadeKey = key
            let instances = list.flatMap { facades($0.T).instances }
            ground.setWorkWindows(instances)
            facadeStates = [Float](repeating: 0, count: instances.count / 7 * 4)
        }
        if list.isEmpty { return 0 }
        let reduced = reduce()
        var base = 0, lit = 0
        for i in facadeStates.indices { facadeStates[i] = 0 }
        for A in list {
            let T = A.T, F = facades(T), b = breath(T, now), count = DistrictWorkMath.at(DistrictGlow.share, A.s) * Double(F.count)
            let speed = DistrictWorkMath.at(DistrictBlink.speed, A.s)
            var k = 0
            while Double(k) < count.rounded(.up) && k < F.count {
                defer { k += 1 }
                let on = reduced ? 1 : DistrictWorkMath.blink(k, now * speed, Double(F.period[k]), Double(F.offset[k]))
                if on <= 0 { continue }
                let v = min(1, min(1, count - Double(k)) * b * on), j = (base + k) * 4, tone = Double(F.tone[k]), c = F.tint[k]
                facadeStates[j] = Float(c.x * tone); facadeStates[j + 1] = Float(c.y * tone); facadeStates[j + 2] = Float(c.z * tone)
                facadeStates[j + 3] = Float(v)
                lit += 1
            }
            base += F.count
        }
        ground.writeWorkWindows(facadeStates)
        return lit
    }

    private func glow(_ g: PainterAPI, _ p: SIMD2<Double>, _ r: Double, _ c: SIMD3<Double>, _ a: Double, _ squash: Double = 1) {
        if a <= 0.004 { return }
        g.save(); g.translate(p.x, p.y); g.scale(1, squash)
        let q = g.createRadialGradient(0, 0, 0, 0, 0, r)
        q.addColorStop(0, FX.rgba(c, a)); q.addColorStop(1, FX.rgba(c, 0))
        g.fillStyle = .gradient(q)
        g.fillRect(-r, -r, 2 * r, 2 * r)
        g.restore()
    }

    private func dot(_ g: PainterAPI, _ p: SIMD2<Double>, _ r: Double, _ c: SIMD3<Double>, _ a: Double) {
        g.fillStyle = FX.rgba(c, a)
        g.beginPath(); g.ellipse(p.x, p.y, r, r, 0, 0, Double.pi * 2); g.fill()
    }

    private func along(_ piece: WorkTerritory.Piece, _ s: Double) -> SIMD2<Double> {
        var left = s
        for i in 1..<piece.p.count {
            let a = piece.p[i - 1], b = piece.p[i], l = jsHypot(b.x - a.x, b.y - a.y)
            if left <= l { let t = l != 0 ? left / l : 0; return SIMD2(a.x + (b.x - a.x) * t, a.y + (b.y - a.y) * t) }
            left -= l
        }
        return piece.p.last!
    }

    func draw(now: Double, painter g: PainterAPI) {
        if active.isEmpty { return }
        let still = reduce()
        g.save(); g.globalCompositeOperation = .lighter
        for (_, A) in active {
            let T = A.T, s = A.s, light = FX.mix(T.colour, DistrictWorkMath.white, 0.4), level = A.level ?? 0
            // The pool of light around the tower, then the road lights.
            let b = breath(T, now)
            g.depth = -0.9
            glow(g, SIMD2(T.ground.x, T.ground.y - 24), min(170, T.reach), FX.mix(T.colour, DistrictWorkMath.white, 0.25), DistrictWorkMath.at(DistrictGlow.core, s) * b, 0.6)
            let lit = DistrictWorkMath.at(DistrictGlow.road, s) * Double(T.lights.count), pace = DistrictWorkMath.at(DistrictBlink.speed, s)
            var k = 0
            while Double(k) < lit.rounded(.up) && k < T.lights.count {
                defer { k += 1 }
                let l = T.lights[k], on = still ? 1 : DistrictWorkMath.blink(k + 7919, now * pace, l.period, l.offset)
                if on <= 0 { continue }
                let a = min(1, lit - Double(k)) * on * b * (1 - DistrictCentre.dim * l.r)
                g.depth = -0.9; glow(g, l.p, DistrictNeon.spill, l.c, 0.13 * a, 0.55)
                g.depth = 0.928; glow(g, l.p, DistrictNeon.body, l.c, 0.5 * a, 0.55)
                dot(g, l.p, DistrictNeon.point, FX.mix(l.c, DistrictWorkMath.white, 0.5), 0.9 * a)
            }
            for m in T.buildings {
                let k = ground.hubScale(m.b.id)
                if let r = roofs[m.b.id], r.k == k { continue }
                var r = roofOf(m.b); r.k = k; roofs[m.b.id] = r
            }
            // Roof twinkles: a fixed set by level; each sparkles on its own slow period.
            var byId: [Int: SimBuilding] = [:]
            for m in T.buildings { byId[m.b.id] = m.b }
            for (i, id) in DistrictWorkMath.pick(T.id + "|twinkle", T.ids, Int(FX.round(DistrictWorkMath.at(DistrictGlow.twinkles, s)))).enumerated() {
                let R = FX.rng(T.id + "|t\(i)"), period = 2200 + R() * 2400, phase = R() * 6.283
                let r = roofs[id] ?? roofOf(byId[id]!)
                let k = still ? 0.7 : 0.25 + 0.75 * pow(max(0, sin(now / period * 6.283 + phase)), 3)
                g.depth = r.depth
                glow(g, r.p, 6, light, 0.5 * k * min(1, s))
                dot(g, r.p, 1.1, DistrictWorkMath.white, 0.85 * k * min(1, s))
            }
            if !still {
                // Motes rising from random own roofs, a few per second at level 3.
                let ids = T.ids
                for m in DistrictWorkMath.stream(now, T.phase * 1000, DistrictGlow.motes[level], DistrictMote.life) {
                    let R = FX.rng(T.id + "|m\(m.i)"), id = ids[Int((R() * Double(ids.count)).rounded(.down))]
                    let r = roofs[id] ?? roofOf(byId[id]!), u = m.age / DistrictMote.life
                    let px = r.p.x + (R() - 0.5) * 6 + sin(u * 4 + R() * 6) * 3, py = r.p.y - u * DistrictMote.rise * (0.7 + 0.6 * R())
                    let a = FX.smooth(0, 0.15, u) * (1 - FX.smooth(0.55, 1, u)) * min(1, s)
                    g.depth = r.depth
                    glow(g, SIMD2(px, py), 4.5, light, 0.45 * a)
                    dot(g, SIMD2(px, py), 0.8, DistrictWorkMath.white, 0.8 * a)
                }
                // Streaks along its own streets: short, fast, fading at both ends of the piece.
                if !T.streets.isEmpty {
                    for e in DistrictWorkMath.stream(now, T.phase * 700, DistrictGlow.streaks[level], 1400) {
                        let R = FX.rng(T.id + "|s\(e.i)"), piece = T.streets[Int((R() * Double(T.streets.count)).rounded(.down))]
                        let head = e.age / 1000 * DistrictStreak.speed, life = (piece.len + DistrictStreak.length) / DistrictStreak.speed * 1000
                        if e.age > life { continue }
                        var pts: [SIMD2<Double>] = []
                        for k in 0...6 { pts.append(along(piece, FX.clamp(head - DistrictStreak.length * (1 - Double(k) / 6), 0, piece.len))) }
                        if jsHypot(pts[6].x - pts[0].x, pts[6].y - pts[0].y) < 1 { continue }
                        let a = 0.7 * min(1, s) * FX.smooth(0, 250, e.age)
                        g.depth = 0.928
                        g.trail(pts, FX.rgba(light, a), 2.2)
                    }
                }
            }
        }
        g.restore()
    }
}
