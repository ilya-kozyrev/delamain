// Street party over a project's district (S7): celebrations.js line for line. A merge, a release or an opened PR becomes
// fireworks above its main plot and light on its own facades; everything is analytic in the event's age.
// PORTED_FROM viz/assets/gl/celebrations.js sha256:32c914c1b39c727ea751a561a7819fa9c08388b73679420f534437cb01451940
// Out of the port: the demo cycle, the DEMO caption, the test-stand panel and `takeFrame` (the demo framing).
// DEVIATION (Q-METAL-006, owner default): the release window flash measures each window from its quad's centre.
// celebrations.js passes the whole window record to groundDistance, gets NaN and writes NaN into the window alpha for
// the whole release (METAL-PORT.md, section 6.1); tests/s7-parity.mjs checks the page still does, and compares against
// the page with that one expression corrected.
// Parity: tests/s7-parity.mjs runs the page's module in a Node vm against tests/s7-dump.swift (METAL-PORT.md, section 5.1).
import Foundation

enum CelebrationMath {
    static let emissivePeak = 0.55, liveAge = 120000.0, maxLive = 4, particleBudget = 1500, minBurstGap = 340.0
    static let kinds: [String: String] = ["pr-opened": "pr", "pr-merged": "merge", "release": "release"]
    static let white = SIMD3<Double>(255, 255, 255), warm = SIMD3<Double>(255, 232, 206)
    static let central: [String: Double] = ["pr-opened": 0, "pr-merged": 70, "release": 110], maxCentral = 30
    static let waveSpeed = 160.0, waveRise = 150.0, waveDecay = 800.0, waveGain = 1.25
    static let mergedPasses: [(at: Double, share: Double)] = [(0, 1)]
    static let releasePasses: [(at: Double, share: Double)] = [(0, 0.55), (1200, 0.8), (2400, 1)]
    static let afterglow = 3000.0

    struct Recipe { let n: Int; let R, life, k, G: Double; var trail: Double? = nil; var split: Double? = nil; var thick = false }
    static let shells: [String: Recipe] = [
        "peony": Recipe(n: 46, R: 38, life: 1700, k: 1.9, G: 26),
        "ring": Recipe(n: 36, R: 41, life: 1600, k: 1.9, G: 20),
        "willow": Recipe(n: 40, R: 30, life: 3200, k: 2.4, G: 22, trail: 900),
        "crossette": Recipe(n: 8, R: 31, life: 1800, k: 1.7, G: 24, split: 0.5),
        "palm": Recipe(n: 7, R: 42, life: 2300, k: 1.3, G: 30, trail: 600, thick: true),
        "spark": Recipe(n: 18, R: 26, life: 1500, k: 1.9, G: 24),
        "small": Recipe(n: 10, R: 18, life: 1100, k: 2, G: 24),
    ]

    struct Scheduled { var type: String; var launch, burst: Double; var lean: Double? = nil; var rise: Double? = nil; var tint: Int? = nil; var finale = false }

    /// Rocket launch, flight and burst times in ms; burst onsets never closer than MIN_BURST_GAP.
    static func schedule(_ kind: String, _ random: () -> Double) -> [Scheduled] {
        var out: [Scheduled] = [], last = -1e9
        func add(_ type: String, _ launch: Double, _ flight: Double, _ extra: (inout Scheduled) -> Void = { _ in }) {
            let burst = max(launch + flight, last + minBurstGap); last = burst
            var s = Scheduled(type: type, launch: launch, burst: burst); extra(&s); out.append(s)
        }
        if kind == "pr-opened" {
            for (i, lean, rise) in [(0.0, -34.0, 0.0), (1, 4, 18), (2, 40, 34)] {
                add("spark", i * 200, 700 + i * 140) { $0.lean = lean; $0.rise = rise; $0.tint = Int(i) }
            }
        } else if kind == "pr-merged" {
            add("peony", 0, 900); add("ring", 250, 1150); add("peony", 500, 1400)
        } else {
            let types = ["peony", "willow", "ring", "crossette", "palm", "peony", "willow", "crossette", "ring", "palm", "peony"]
            let n = 8 + Int((random() * 5).rounded(.down))
            for i in 0..<n {
                let launch = Double(i) * (8600 / Double(n)) + random() * 180
                add(types[i % types.count], launch, 1000 + random() * 300)
            }
            for i in 0..<10 {
                let burst = max(last + (i != 0 ? 0 : 700), last + minBurstGap); last = burst
                for _ in 0..<2 { out.append(Scheduled(type: "small", launch: burst - 500, burst: burst, finale: true)) }
            }
        }
        return out
    }

    static func groundDistance(_ a: SIMD2<Double>, _ b: SIMD2<Double>) -> Double { jsHypot(a.x - b.x, (a.y - b.y) * 2) }

    /// The main tower plus the project's own plots within CENTRAL[kind] of it, nearest first, at most MAX_CENTRAL.
    static func centralPlots(_ kind: String, mainPlot id: Int, project: String, owners: [LivePlotOwner],
                             groundOf: (Int) -> SIMD2<Double>?) -> [(id: Int, d: Double, main: Bool)] {
        guard let g0 = groundOf(id) else { return [] }
        let main = (id: id, d: 0.0, main: true)
        if kind == "pr-opened" { return [main] }
        let R = central[kind] ?? central["release"]!
        var seen: Set<Int> = [id], near: [(id: Int, d: Double, main: Bool, n: Int)] = []
        for o in owners {
            if o.owner != project || o.reserved || seen.contains(o.id) { continue }
            seen.insert(o.id)
            guard let g = groundOf(o.id) else { continue }
            let d = groundDistance(g, g0)
            if d <= R { near.append((o.id, d, false, near.count)) }
        }
        near.sort { $0.d != $1.d ? $0.d < $1.d : $0.n < $1.n }
        return Array(([main] + near.map { (id: $0.id, d: $0.d, main: $0.main) }).prefix(maxCentral))
    }

    static func passes(_ kind: String) -> [(at: Double, share: Double)] { kind == "pr-merged" ? mergedPasses : releasePasses }

    /// One building's light (0...1) at `a` ms after the wave starts.
    static func passGain(_ kind: String, _ d: Double, _ reach: Double, _ a: Double) -> Double {
        var k = 0.0
        for p in passes(kind) {
            if d > p.share * reach + 1e-6 { continue }
            let on = p.at + d / waveSpeed * 1000
            k = max(k, FX.smooth(on, on + waveRise, a) * (1 - FX.smooth(on + waveRise, on + waveRise + waveDecay, a)))
        }
        return k
    }

    static func durationOf(_ kind: String, _ reach: Double = 0, _ at: Double = 900) -> Double {
        if kind == "pr-opened" { return 3400 }
        let last = passes(kind).last!.at
        return max(kind == "release" ? 20000 : 6000,
                   at + last + reach / waveSpeed * 1000 + waveRise + waveDecay + (kind == "release" ? afterglow : 0) + 400)
    }

    /// Velocity drag with constant gravity, closed form.
    static func travel(_ v: SIMD2<Double>, _ k: Double, _ G: Double, _ t: Double) -> SIMD2<Double> {
        let e = 1 - exp(-k * t)
        return SIMD2(v.x / k * e, v.y / k * e + G / k * (t - e / k))
    }

    /// The project's hue at full brightness; a near-black colour falls back to its display colour.
    static func vivid(_ c: String) -> SIMD3<Double> {
        let raw = FX.hex(c.isEmpty ? "#4fe3ff" : c), peak = max(raw.x, raw.y, raw.z)
        return peak < 40 ? FX.hex(FX.displayColour(c)) : FX.mix(SIMD3(raw.x * 255 / peak, raw.y * 255 / peak, raw.z * 255 / peak), white, 0.12)
    }
}

/// One shell of a show: its schedule, recipe, stars and where it bursts.
final class CelebrationShell {
    struct Star { let v: SIMD2<Double>; let colour: SIMD3<Double>; let life: Double }
    struct Water { let y, span, q: Double }
    let sched: CelebrationMath.Scheduled
    let s: CelebrationMath.Recipe
    var particles: [Star]
    let R: Double
    let from, at: SIMD2<Double>
    let water: Water?
    var bloom: Double?, life: Double?
    init(sched: CelebrationMath.Scheduled, s: CelebrationMath.Recipe, particles: [Star], R: Double, from: SIMD2<Double>, at: SIMD2<Double>, water: Water?) {
        self.sched = sched; self.s = s; self.particles = particles; self.R = R; self.from = from; self.at = at; self.water = water
    }
    var type: String { sched.type }
    var launch: Double { sched.launch }
    var burst: Double { sched.burst }
    var finale: Bool { sched.finale }

    /// celebrations.js `particles(shell, random, colour, kind)`.
    static func make(_ shell: CelebrationMath.Scheduled, from: SIMD2<Double>, at: SIMD2<Double>, water: Water?, random: () -> Double,
                     colour: SIMD3<Double>, kind: String) -> CelebrationShell {
        let s = CelebrationMath.shells[shell.type]!, white = CelebrationMath.white, warm = CelebrationMath.warm
        let R = s.R * (kind == "pr-opened" ? 1 : 1 + random() * 0.18), v0 = R * s.k
        var list: [Star] = []
        let tilt = random() * Double.pi
        let owns = [colour, white, FX.mix(colour, white, 0.5)]
        let own = shell.tint.flatMap { $0 >= 0 && $0 < 3 ? owns[$0] : nil } ?? colour
        func tint(_ i: Int) -> SIMD3<Double> {
            if kind != "release" { return own }
            if shell.type == "willow" { return i % 3 != 0 ? warm : colour }
            return i % 3 == 0 ? colour : white
        }
        for i in 0..<s.n {
            var d: SIMD2<Double>
            if shell.type == "ring" {
                let a = Double(i) / Double(s.n) * Double.pi * 2, x = cos(a), y = sin(a) * 0.5, r = (tilt - Double.pi / 2) * 0.25
                d = SIMD2(x * cos(r) - y * sin(r), x * sin(r) + y * cos(r))
            } else if shell.type == "palm" || shell.type == "crossette" {
                let a = Double(i) / Double(s.n) * Double.pi * 2 + random() * 0.2 - (shell.type == "palm" ? Double.pi / 2 : 0)
                d = SIMD2(cos(a), sin(a) * (shell.type == "palm" ? 0.8 : 1))
                if shell.type == "palm" { d.y -= 0.35 }
            } else {
                let z = random() * 2 - 1, a = random() * Double.pi * 2, r = (1 - z * z).squareRoot()
                d = SIMD2(r * cos(a), r * sin(a))
            }
            let speed = v0 * (0.9 + random() * 0.15)
            let c = tint(i)
            list.append(Star(v: SIMD2(d.x * speed, d.y * speed), colour: c, life: s.life * (kind == "pr-merged" ? 1.45 : 1) * (0.85 + random() * 0.25)))
        }
        return CelebrationShell(sched: shell, s: s, particles: list, R: R, from: from, at: at, water: water)
    }
}

/// A playable event: what it lights, its shells and its timing.
final class CelebrationEvent {
    struct Lit { let b: SimBuilding; let walls: [SimSurface]; let roofs: [SimSurface]; let d: Double; let main: Bool }
    let id, kind: String
    let project: LiveProject
    let colour: SIMD3<Double>
    let anchor, ground: SIMD2<Double>
    let sky: Double
    let buildings: [Lit]
    let shells: [CelebrationShell]
    let reduced: Bool
    let reach, waveAt: Double
    let water: CelebrationShell.Water?
    let born, duration: Double
    let count: Int
    let windows: [Int]
    init(id: String, kind: String, project: LiveProject, colour: SIMD3<Double>, anchor: SIMD2<Double>, ground: SIMD2<Double>, sky: Double,
         buildings: [Lit], shells: [CelebrationShell], reduced: Bool, reach: Double, waveAt: Double, water: CelebrationShell.Water?,
         born: Double, duration: Double, count: Int, windows: [Int]) {
        self.id = id; self.kind = kind; self.project = project; self.colour = colour; self.anchor = anchor; self.ground = ground; self.sky = sky
        self.buildings = buildings; self.shells = shells; self.reduced = reduced; self.reach = reach; self.waveAt = waveAt; self.water = water
        self.born = born; self.duration = duration; self.count = count; self.windows = windows
    }
}

/// One source of `/state` as celebrations.js reads it from `feed()`.
struct CelebrationSource {
    var src: String
    var celebrations: [LiveCelebration]
    var projects: [LiveProject]
    var atLoad: [String] = []
}

final class Celebrations: SimModule {
    struct Stats { var queued = 0, started = 0, skipped = 0, maxLive = 0, maxParticles = 0, particles = 0 }
    let ground: EffectsGround
    let feed: () -> [CelebrationSource]
    let reduce: () -> Bool
    let replaying: () -> Bool
    /// `Date.now()`: the wall clock the event timestamps are measured against.
    let wall: () -> Double
    private var seenSources = Set<String>(), seen = Set<String>()
    private(set) var events: [CelebrationEvent] = []
    private var queue: [(id: String, kind: String, project: LiveProject)] = []
    private(set) var stats = Stats()

    init(ground: EffectsGround, feed: @escaping () -> [CelebrationSource], reduce: @escaping () -> Bool,
         replaying: @escaping () -> Bool = { false }, wall: @escaping () -> Double = { Date().timeIntervalSince1970 * 1000 }) {
        self.ground = ground; self.feed = feed; self.reduce = reduce; self.replaying = replaying; self.wall = wall
    }

    private func plotGround(_ id: Int) -> SIMD2<Double>? { ground.plots[id].map { SIMD2($0.ground[0], $0.ground[1]) } }

    private func litPlots(_ kind: String, _ project: LiveProject, _ mainPlot: Int) -> [(id: Int, d: Double, main: Bool)] {
        let snap = ground.snapshot()
        let owners = snap.map { s in s.projects.contains { $0.id == project.id } ? s.plotOwners : [] } ?? []
        return CelebrationMath.centralPlots(kind, mainPlot: mainPlot, project: project.id, owners: owners, groundOf: plotGround)
    }

    /// Water: the first shoreline under (x, y), from the smoothed land contours.
    private func shoreBelow(_ x: Double, _ y: Double) -> Double? {
        var best = Double.infinity
        for pts in ground.sim.shore {
            for i in 0..<pts.count {
                let a = pts[i], b = pts[(i + 1) % pts.count]
                if a[0] == b[0] || (a[0] - x) * (b[0] - x) > 0 { continue }
                let c = a[1] + (x - a[0]) * (b[1] - a[1]) / (b[0] - a[0])
                if c > y && c < best { best = c }
            }
        }
        return best < y + 400 ? best : nil
    }

    private func waterUnder(_ x: Double, _ groundY: Double, _ top: Double) -> CelebrationShell.Water? {
        guard let bank = shoreBelow(x, groundY) else { return nil }
        let span = (shoreBelow(x, bank + 0.5) ?? bank + 120) - bank
        return .init(y: bank, span: span, q: FX.clamp(0.45 * span / max(1, bank - top), 0.08, 0.7))
    }

    private func walls(_ b: SimBuilding) -> [SimSurface] { b.surfaces.filter { $0.kind == "wall" } }

    private func buildingWindows(_ ids: Set<Int>) -> [Int] {
        let owners = ground.sim.owners
        var out: [Int] = []
        for i in 0..<ground.baseWindowCount {
            let layer = Int(ground.sim.windows[i].layer.rounded(.down))
            if layer >= 0, layer < owners.count, ids.contains(owners[layer]) { out.append(i) }
        }
        return out
    }

    /// Roof anchor: the top of the main plot's building as drawn now, centred on it.
    private func anchorOf(_ mainPlot: Int, _ main: SimBuilding?) -> SIMD2<Double> {
        let q = main.map { m in walls(m).flatMap { $0.points.map { ground.point(m.id, $0) } } } ?? []
        if q.isEmpty { return plotGround(mainPlot)! }
        let xs = q.map { $0.x }
        return SIMD2((xs.min()! + xs.max()!) / 2, q.map { $0.y }.min()!)
    }

    /// Highest roof drawn over the anchor's column, so bursts open above the skyline.
    private func skyline(_ a: SIMD2<Double>) -> Double {
        let x = a.x, y = a.y
        var top = y
        for b in ground.sim.buildings {
            for f in b.surfaces {
                if f.kind != "roof" || !f.points.contains(where: { abs($0[0] - x) < 60 && $0[1] < top && $0[1] > y - 150 }) { continue }
                for p in f.points.map({ ground.point(b.id, $0) }) where abs(p.x - x) < 60 { top = min(top, p.y) }
            }
        }
        return max(top, y - 150)
    }

    /// Builds a playable event, or nil when the project has no district on this map.
    private func start(_ item: (id: String, kind: String, project: LiveProject), now: Double) -> CelebrationEvent? {
        let (id, kind, project) = item
        guard let mp = project.mainPlot, !project.closed, let mainPlot = ground.plots[mp.id] else { return nil }
        let random = FX.rng(id), colour = CelebrationMath.vivid(project.colour), main = ground.building(mainPlot.building)
        let anchor = anchorOf(mp.id, main), groundPt = SIMD2(mainPlot.ground[0], mainPlot.ground[1])
        var ids = Set<Int>(), lit: [CelebrationEvent.Lit] = []
        let reduced = reduce()
        for c in litPlots(reduced ? "pr-opened" : kind, project, mp.id) {
            guard let plot = ground.plots[c.id], let b = ground.building(plot.building), !ids.contains(b.id) else { continue }
            ids.insert(b.id)
            lit.append(.init(b: b, walls: walls(b), roofs: b.surfaces.filter { $0.kind == "roof" }, d: c.d, main: main != nil && b.id == main!.id))
        }
        let reach = max(0, lit.map { $0.d }.max() ?? -.infinity)
        let sky = skyline(anchor)
        let shells: [CelebrationShell] = reduced ? [] : CelebrationMath.schedule(kind, random).map { s in
            let H = kind == "pr-opened" ? 62 : 84 + random() * 36
            let x = anchor.x + (s.lean ?? (random() - 0.5) * (kind == "release" ? 150 : 76))
            let skyTerm = sky - 34 - random() * 26
            var y = min(anchor.y - H, skyTerm)
            y -= s.finale ? random() * 40 : 0
            y -= s.rise ?? 0
            let at = SIMD2(x, y)
            let from = SIMD2(anchor.x + (random() - 0.5) * 6, anchor.y)
            return CelebrationShell.make(s, from: from, at: at, water: waterUnder(x, groundPt.y, at.y), random: random, colour: colour, kind: kind)
        }
        func total() -> Int { shells.reduce(0) { $0 + $1.particles.count * ($1.s.split != nil ? 5 : 1) } }
        var count = total()
        let room = CelebrationMath.particleBudget - events.reduce(0) { $0 + $1.count }
        if count > room {
            let keep = max(0.2, Double(room) / Double(count))
            for s in shells { s.particles = Array(s.particles.prefix(max(4, Int((Double(s.particles.count) * keep).rounded(.down))))) }
            count = total()
        }
        let waveAt = reduced ? 0 : (shells.first?.burst ?? 0)
        return CelebrationEvent(id: id, kind: kind, project: project, colour: colour, anchor: anchor, ground: groundPt, sky: sky, buildings: lit,
                                shells: shells, reduced: reduced, reach: reach, waveAt: waveAt, water: waterUnder(anchor.x, groundPt.y, anchor.y - 90),
                                born: now, duration: CelebrationMath.durationOf(kind, reach, waveAt), count: count,
                                windows: kind == "release" && !reduced ? buildingWindows(ids) : [])
    }

    private func enqueue(_ id: String, _ kind: String, _ project: LiveProject) {
        if seen.contains(id) { return }
        seen.insert(id); queue.append((id, kind, project)); stats.queued += 1
    }

    func update(now: Double, dt: Double) {
        for f in feed() {
            // The first view of a source only marks what already happened: nothing replays on start.
            if !seenSources.contains(f.src) {
                seenSources.insert(f.src)
                for c in f.celebrations { seen.insert(c.id) }
                for id in f.atLoad { seen.insert(id) }
                continue
            }
            if replaying() { continue }
            for c in f.celebrations {
                if CelebrationMath.kinds[c.kind] == nil || seen.contains(c.id) { continue }
                let age = FX.dateParse(c.ts).map { wall() - $0 }
                guard let age, age >= -60000 && age < CelebrationMath.liveAge else { seen.insert(c.id); continue }
                guard let project = f.projects.first(where: { $0.id == c.project }) else { seen.insert(c.id); stats.skipped += 1; continue }
                enqueue(c.id, c.kind, project)
            }
        }
        events = events.filter { now - $0.born < $0.duration }
        while !queue.isEmpty && events.count < CelebrationMath.maxLive {
            if let e = start(queue.removeFirst(), now: now) { events.append(e); stats.started += 1 } else { stats.skipped += 1 }
        }
        stats.maxLive = max(stats.maxLive, events.count)
        writeWindows(now: now)
    }

    /// Release: the central buildings' windows flash with the passing wave (the end of `update`, on `ground.windowState`).
    private func writeWindows(now: Double) {
        let base = ground.baseState
        for e in events where !e.windows.isEmpty {
            let age = now - e.born
            for i in e.windows {
                let k = i * 4
                if let base, base[k + 3] == 0 { continue }
                let q = ground.sim.windows[i].quad
                // DEVIATION (Q-METAL-006): the window's centre, where the page passes the window record and gets NaN
                let centre = SIMD2((q[0][0] + q[1][0] + q[2][0] + q[3][0]) / 4, (q[0][1] + q[1][1] + q[2][1] + q[3][1]) / 4)
                let d = min(e.reach, CelebrationMath.groundDistance(centre, e.ground))
                let on = min(1, waveGain(e, d, age))
                if on <= 0 { continue }
                ground.windowState[k] = 1; ground.windowState[k + 1] = 0.9; ground.windowState[k + 2] = 0.76
                ground.windowState[k + 3] = max(ground.windowState[k + 3], Float(0.92 * on))
            }
        }
    }

    /// One building's share of the wave at this age. Reduced motion: no front, one steady soft light.
    private func waveGain(_ e: CelebrationEvent, _ d: Double, _ age: Double) -> Double {
        if e.reduced { return 0.7 * FX.smooth(0, 800, age) * (1 - FX.smooth(e.duration - 2500, e.duration, age)) }
        return CelebrationMath.passGain(e.kind, d, e.reach, age - e.waveAt)
    }

    private func glow(_ g: PainterAPI, _ p: SIMD2<Double>, _ r: Double, _ c: SIMD3<Double>, _ a: Double) {
        if a <= 0.004 { return }
        let q = g.createRadialGradient(0, 0, 0, p.x, p.y, r)
        q.addColorStop(0, FX.rgba(c, a)); q.addColorStop(1, FX.rgba(c, 0))
        g.fillStyle = .gradient(q)
        g.fillRect(p.x - r, p.y - r, 2 * r, 2 * r)
    }

    private func dot(_ g: PainterAPI, _ p: SIMD2<Double>, _ r: Double, _ c: SIMD3<Double>, _ a: Double) {
        if a <= 0.004 { return }
        g.fillStyle = FX.rgba(c, a)
        g.beginPath(); g.ellipse(p.x, p.y, r, r, 0, 0, Double.pi * 2); g.fill()
    }

    private static let waterDepth = 0.96, skyDepth = -0.97, hazeDepth = 0.93
    private func mirrored(_ w: CelebrationShell.Water, _ p: SIMD2<Double>) -> SIMD2<Double> { SIMD2(p.x, w.y + (w.y - p.y) * w.q) }

    private func streak(_ g: PainterAPI, _ w: CelebrationShell.Water?, _ q: SIMD2<Double>, _ c: SIMD3<Double>, _ a: Double, _ age: Double, _ R: Double) {
        guard let w, a > 0.01, q.y < w.y else { return }
        let len = FX.clamp(w.span * 0.3, 8, 36) * FX.clamp(R / 36, 0.6, 1.4), y = mirrored(w, q).y
        let x = q.x + 1.2 * sin(age / 310 + q.y * 0.21) + 0.7 * sin(age / 190 + q.x * 0.17)
        let pts = [SIMD2(x, y - len * 0.5), SIMD2(x, y), SIMD2(x, y + len)]
        g.depth = Celebrations.waterDepth
        g.ribbon(pts, FX.rgba(c, 0.65 * a), [0, 6, 0], [0, 1, 0], mode: 8)
        g.ribbon(pts, FX.rgba(FX.mix(CelebrationMath.white, c, 0.5), 0.6 * a), [0, 1.6, 0], [0, 1, 0], mode: 9)
        g.depth = Celebrations.skyDepth
    }

    /// A broad coloured pool and a few soft ripples under the burst, scaled by its radius.
    private func pool(_ g: PainterAPI, _ w: CelebrationShell.Water?, _ x: Double, _ y: Double, _ R: Double, _ c: SIMD3<Double>, _ k: Double,
                      _ t: Double, ripples: Bool = true) {
        guard let w, k > 0.01, y < w.y else { return }
        let cy = mirrored(w, SIMD2(x, y)).y
        g.depth = Celebrations.waterDepth
        g.save(); g.translate(x, cy); g.scale(R * 2.4, max(w.span * 0.55, R * w.q * 2, 8))
        glow(g, SIMD2(0, 0), 1, FX.mix(c, CelebrationMath.white, 0.2), 0.55 * k)
        g.restore()
        if ripples {
            for j in 0..<3 {
                let r = R * (0.45 + 0.4 * Double(j)) + t * 12
                let pts = (0..<33).map { i in SIMD2(x + cos(Double(i) / 16 * Double.pi) * r, cy + sin(Double(i) / 16 * Double.pi) * r * 0.22) }
                g.ribbon(pts, FX.rgba(c, 0.32 * k * (1 - Double(j) * 0.25)), pts.map { _ in 3.2 }, pts.map { _ in 1 }, mode: 8)
            }
        }
        g.depth = Celebrations.skyDepth
    }

    private func bloomRadius(_ sh: CelebrationShell) -> Double {
        if let b = sh.bloom { return b }
        let b = 60 + 80 * FX.clamp((sh.s.R - 18) / 24) * (sh.finale ? 0.6 : 1)
        sh.bloom = b
        return b
    }

    /// Blurred light of one burst: bloom, sky haze, street wash and the rooftop wash, all additive.
    private func blur(_ g: PainterAPI, _ e: CelebrationEvent, _ sh: CelebrationShell, _ t: Double) {
        if t >= 2 { return }
        let white = CelebrationMath.white, Rb = bloomRadius(sh)
        let k = FX.smooth(0, 0.1, t) * (1 - FX.smooth(0.1, 1.3, t)), slow = FX.smooth(0, 0.15, t) * (1 - FX.smooth(0.2, 1.9, t))
        let c = e.colour, hot = FX.mix(white, c, 0.35), x = sh.at.x, y = sh.at.y, floor = e.ground.y
        g.depth = Celebrations.skyDepth
        glow(g, sh.at, Rb, FX.mix(c, white, 0.25), 0.42 * k)
        glow(g, sh.at, Rb * 0.3, hot, 0.3 * k * (1 - FX.smooth(0.1, 0.6, t)))
        g.depth = Celebrations.hazeDepth
        g.save(); g.translate(x, (y + floor) / 2); g.scale(Rb * 0.85, max(Rb * 1.6, (floor - y) * 0.5 + Rb))
        glow(g, SIMD2(0, 0), 1, c, 0.32 * slow); g.restore()
        g.save(); g.translate(x, floor); g.scale(Rb * 2.2, Rb * 1.1)
        glow(g, SIMD2(0, 0), 1, c, 0.3 * slow); g.restore()
        let q = g.createRadialGradient(0, 0, 0, x, floor - 20, Rb * 1.5)
        q.addColorStop(0, FX.rgba(FX.mix(c, white, 0.2), 0.5 * slow)); q.addColorStop(1, FX.rgba(c, 0))
        g.fillStyle = .gradient(q)
        for b in e.buildings {
            for f in b.roofs {
                let pts = f.points.map { ground.point(b.b.id, $0) }
                if abs(pts[0].x - x) > Rb * 1.5 { continue }
                g.depth = ground.depth(f.layer) - 0.000002
                g.beginPath()
                for (i, p) in pts.enumerated() { if i != 0 { g.lineTo(p.x, p.y) } else { g.moveTo(p.x, p.y) } }
                g.closePath(); g.fill()
            }
        }
        g.depth = Celebrations.skyDepth
    }

    private func life(_ sh: CelebrationShell) -> Double {
        if let l = sh.life { return l }
        let l = (sh.particles.map { $0.life }.max() ?? -.infinity) / 1000 * (sh.s.split != nil ? 1.6 : 1)
        sh.life = l
        return l
    }

    private func position(_ sh: CelebrationShell, _ p: CelebrationShell.Star, _ t: Double) -> SIMD2<Double> {
        let s = sh.s
        guard let split = s.split, !(t < split * p.life / 1000) else { return sh.at + CelebrationMath.travel(p.v, s.k, s.G, t) }
        return sh.at + CelebrationMath.travel(p.v, s.k, s.G, split * p.life / 1000)
    }

    private func drawShell(_ g: PainterAPI, _ e: CelebrationEvent, _ sh: CelebrationShell, _ age: Double) -> Int {
        let s = sh.s, white = CelebrationMath.white, warm = CelebrationMath.warm
        var n = 0
        // Rocket: a warm streak rising from the roof, easing out into the burst point.
        if !sh.finale && age >= sh.launch && age < sh.burst {
            let u = (age - sh.launch) / (sh.burst - sh.launch)
            func at(_ v: Double) -> SIMD2<Double> {
                let k = 1 - pow(1 - v, 2)
                return SIMD2(sh.from.x + (sh.at.x - sh.from.x) * k, sh.from.y + (sh.at.y - sh.from.y) * k)
            }
            let head = at(u), pts = [0, 0.25, 0.5, 0.75, 1].map { at(max(0, u - 0.22 * (1 - $0))) }
            let track = [sh.from] + [0.25, 0.5, 0.75, 1].map { at(u * $0) }
            g.depth = Celebrations.skyDepth
            g.ribbon(track, FX.rgba(FX.mix(warm, e.colour, 0.35), 0.22), track.indices.map { 4 + 10 * Double($0) / 4 },
                     track.indices.map { pow(Double($0) / 4, 1.5) }, mode: 8)
            g.trail(pts, .rgba(PaintColor(1, 0.9, 0.78, 1)), 2.2)
            dot(g, head, 1.5, warm, 1)
            glow(g, head, 10, warm, 0.85)
            glow(g, head, 26, FX.mix(warm, e.colour, 0.3), 0.32)
            streak(g, sh.water, head, warm, 1, age, sh.R * 0.5)
        }
        let t = (age - sh.burst) / 1000
        if t < 0 { return 0 }
        blur(g, e, sh, t)
        if t < life(sh) {
            let k = FX.smooth(0, 0.2, t) * (1 - FX.smooth(0.3, 1, t / life(sh)))
            pool(g, sh.water, sh.at.x, sh.at.y, sh.R * (e.kind == "release" ? 1.3 : 1), e.colour, k, t)
        }
        for p in sh.particles {
            let life = p.life / 1000
            if t > life + (s.split != nil ? life * 0.6 : 0) { continue }
            let u = t / life, fade = FX.smooth(0, 0.08, t) * (1 - FX.smooth(0.55, 1, u)), core = FX.mix(white, p.colour, FX.smooth(0.05, 0.4, u))
            if let split = s.split, t >= split * life {
                // Crossette: each star splits into four at half life.
                let ts = split * life, origin = position(sh, p, t), tt = t - ts, lu = tt / (life * 0.6), a = atan2(p.v.y, p.v.x)
                for j in 0..<4 {
                    let b = a + Double.pi / 4 + Double(j) * Double.pi / 2, v = SIMD2(cos(b) * sh.R * 0.9, sin(b) * sh.R * 0.9)
                    let q = origin + CelebrationMath.travel(v, 2.2, s.G, tt), f = 1 - FX.smooth(0.5, 1, lu)
                    dot(g, q, 1.3, FX.mix(white, p.colour, 0.6), f)
                    glow(g, q, 7, p.colour, 0.85 * f)
                    streak(g, sh.water, q, p.colour, f, age, sh.R * 0.7)
                    n += 1
                }
                continue
            }
            let q = position(sh, p, t)
            if let trail = s.trail {
                var pts: [SIMD2<Double>] = []
                for i in stride(from: 6, through: 0, by: -1) {
                    let tt = max(0, t - trail / 1000 * Double(i) / 6)
                    pts.append(sh.at + CelebrationMath.travel(p.v, s.k, s.G, tt))
                }
                g.trail(pts, FX.rgba(p.colour, fade), s.thick ? 3 : 1.8)
            }
            dot(g, q, (s.thick ? 1.9 : 1.4) * (1 - 0.3 * u), core, fade)
            glow(g, q, s.thick ? 10 : 8, p.colour, 0.9 * fade)
            glow(g, q, 2.6, white, 0.5 * fade * (1 - u))
            streak(g, sh.water, q, p.colour, fade, age, sh.R * (s.trail != nil ? 1.3 : 1))
            n += 1
        }
        return n
    }

    /// Facade light on each building's own walls only, at the wall's depth.
    private func facade(_ g: PainterAPI, _ b: CelebrationEvent.Lit, _ gain: Double, _ c: SIMD3<Double>, band: Bool = false) {
        if gain <= 0.003 { return }
        for f in b.walls {
            let q = f.points.map { ground.point(b.b.id, $0) }
            g.depth = ground.depth(f.layer) - 0.000002
            if band {
                func m(_ a: SIMD2<Double>, _ t: SIMD2<Double>) -> SIMD2<Double> { SIMD2(a.x + (t.x - a.x) * 0.58, a.y + (t.y - a.y) * 0.58) }
                g.uplight([q[3], q[2], m(q[1], q[2]), m(q[0], q[3])], c, gain, nil)
            } else {
                g.fillStyle = FX.rgba(c, min(1, gain * 0.6))
                g.beginPath()
                for (i, p) in q.enumerated() { if i != 0 { g.lineTo(p.x, p.y) } else { g.moveTo(p.x, p.y) } }
                g.closePath(); g.fill()
                g.uplight(q, c, min(1, gain * 1.5), nil)
            }
        }
    }

    func draw(now: Double, painter g: PainterAPI) {
        if events.isEmpty { return }
        let white = CelebrationMath.white
        g.save(); g.globalCompositeOperation = .lighter
        var n = 0
        for e in events {
            let age = now - e.born, end = 1 - FX.smooth(e.duration - 1500, e.duration, age)
            if e.kind == "pr-opened" {
                let at = e.reduced ? 0 : (e.shells.first?.burst ?? 0), last = e.shells.last?.burst ?? at
                let k = e.reduced ? FX.smooth(0, 600, age) * end : FX.smooth(at - 150, at + 250, age) * (1 - FX.smooth(last + 400, last + 800, age))
                for b in e.buildings where b.main { facade(g, b, 1.1 * k, FX.mix(white, e.colour, 0.45), band: true) }
            } else {
                // The wave: project colour, white core at the peak. Release: the main tower keeps an afterglow.
                let lastPass = e.waveAt + CelebrationMath.releasePasses.last!.at + CelebrationMath.waveRise
                let after = e.kind == "release" && !e.reduced
                    ? 0.75 * FX.smooth(lastPass, lastPass + 300, age) * (1 - FX.smooth(lastPass + CelebrationMath.afterglow - 600, lastPass + CelebrationMath.afterglow, age)) : 0
                for b in e.buildings {
                    let k = max(waveGain(e, b.d, age), b.main ? after : 0)
                    facade(g, b, CelebrationMath.waveGain * k, FX.mix(e.colour, white, 0.7 * FX.smooth(0.6, 1, k)))
                }
            }
            g.depth = -0.97
            if e.reduced {
                // One soft bloom above the district; no bursts.
                let k = FX.smooth(0, 1200, age) * end, R: Double = e.kind == "release" ? 100 : 72
                let p = SIMD2(e.anchor.x, e.anchor.y - 90)
                glow(g, p, R, FX.mix(white, e.colour, 0.5), 0.6 * k)
                glow(g, p, 20, white, 0.28 * k)
                pool(g, e.water, e.anchor.x, e.anchor.y - 90, R * 0.45, e.colour, k, 0, ripples: false)
            } else {
                for sh in e.shells { n += drawShell(g, e, sh, age) }
            }
        }
        g.restore()
        stats.particles = n
        stats.maxParticles = max(stats.maxParticles, n)
    }
}
