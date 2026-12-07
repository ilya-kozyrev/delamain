// Hubs: an open hub's building grows with its session context and carries a spire, a beacon, a light column, a ground ring
// and edge light (METAL-PORT.md, sections 1.6 and 3.6; slice S6). The functions are hubs.js value for value; `HubLights`
// draws through `PainterAPI` in the same call order as `createHubLights().draw`, so S3's painter makes the same stream.
// `HubsModule` is the SimModule that live.js `draw()` is for hubs: the list of open hubs, their heights, their lights.
// PORTED_FROM viz/assets/gl/hubs.js sha256:d4fc1471caa8fe32bd2945397b42b67680cdcf36a0bcedf05bf44de574f9fb17 (all)
// PORTED_FROM viz/assets/gl/flight.js sha256:c5930110c0b03f6f17a739ef7bc7ec2fbf4ad6447626506f54c6b71e4e1bdf7e (createFlightPlanner: the obstacle of a building)
// PORTED_FROM viz/assets/gl/live.js sha256:f2de5fc37925e06ff87242fca1b3c71e80f8ecd6962f171a5dc3b82fa34b5977 (draw: the hub list and the call of hubHeights)
import Foundation

let hubGold = SIMD3<Double>(255, 215, 106)   // viz.html C.gold: reserved for open owner questions
let hubCtxFull = 350_000.0

/// hubs.js `hubSignal`: gold once a second while owner questions are open, else the project colour breathing (~3 s).
func hubSignal(questions: Int, now: Double, reduced: Bool) -> (gold: Bool, k: Double) {
    if questions > 0 { return (true, reduced ? 1 : max(0, min(1, 0.5 + 1.4 * sin(now * 2 * .pi / 1000)))) }
    return (false, reduced ? 0.8 : 0.55 + 0.45 * (0.5 + 0.5 * sin(now * 2 * .pi / 3000)))
}

/// hubs.js `hubHeightFactor`: 1.5x on a fresh context, linear to 2.4x at 350k tokens in 0.1 steps, never above 0.9x of the
/// owner tower, never below the plain house; closed: 1.
func hubHeightFactor(_ ctx: Double, open: Bool = true, height: Double = 1, ownerHeight: Double = .infinity) -> Double {
    if !open { return 1 }
    let c = ctx.isNaN ? 0 : ctx
    let t = max(0, min(1, c / hubCtxFull)), f = (15 + 9 * t).rounded(.toNearestOrAwayFromZero) / 10
    return max(1, min(f, ((0.9 * ownerHeight / height * 10 + 1e-9).rounded(.down)) / 10))
}

/// hubs.js `scalableHub`: only a plain box (one roof, walls of one height) scales exactly.
func scalableHub(_ b: GrowthBuilding) -> Bool {
    let walls = b.surfaces.filter { $0.isWall }, roofs = b.surfaces.filter { $0.kind == "roof" }
    if roofs.count != 1 || walls.isEmpty { return false }
    let h = walls.map { $0.points[1].y - $0.points[2].y }
    return h.max()! - h.min()! <= 0.05
}

/// hubs.js `scaledBuilding`: the building at factor k; walls stretch from the ground, the roof and its equipment translate.
func scaledBuilding(_ b: GrowthBuilding, _ k: Double) -> GrowthBuilding {
    if k == 1 { return b }
    var out = b
    out.surfaces = b.surfaces.map { f in var g = f; g.points = f.points.map { liftPoint(b, $0, k - 1) }; return g }
    return out
}

// ---- flight clearance -----------------------------------------------------------------------------------------------------
/// What `raiseClearance` patches: the flight planner's obstacle of one roof. flight.js keeps the same objects in its spatial
/// buckets and the footprint does not move, so the planner sees the new height without a rebuild. S5's planner adopts this
/// protocol (or uses `HubObstacle`).
protocol ClearanceObstacle: AnyObject {
    var id: Int { get }
    var height: Double { get set }
    /// The roof dropped by the wall height, in the planner's 2:1 ground metric (`metric(p) = [p.x, p.y * 2]`).
    var polygon: [SIMD2<Double>] { get set }
}

final class HubObstacle: ClearanceObstacle {
    let id: Int
    var height: Double
    var polygon: [SIMD2<Double>]
    init(id: Int, height: Double, polygon: [SIMD2<Double>]) { self.id = id; self.height = height; self.polygon = polygon }
}

/// flight.js `createFlightPlanner(buildings).obstacles` for the buildings given: one per roof that has a wall meeting it.
func flightObstacles(_ buildings: [GrowthBuilding]) -> [HubObstacle] {
    func distance(_ a: SIMD2<Double>, _ b: SIMD2<Double>) -> Double { jsHypot(a.x - b.x, a.y - b.y) }
    var out: [HubObstacle] = []
    for b in buildings {
        let walls = b.surfaces.filter { $0.isWall }
        for roof in b.surfaces where roof.kind == "roof" {
            guard let wall = walls.first(where: { w in roof.points.contains { distance($0, w.points[2]) < 0.03 } }) else { continue }
            let height = wall.points[1].y - wall.points[2].y
            out.append(HubObstacle(id: b.id, height: height, polygon: roof.points.map { SIMD2($0.x, ($0.y + height) * 2) }))
        }
    }
    return out
}

/// hubs.js `raiseClearance`: patch one building's obstacles in place at factor k; returns how many were patched.
@discardableResult
func raiseClearance<O: ClearanceObstacle>(_ obstacles: [O], _ b: GrowthBuilding, _ k: Double) -> Int {
    let fresh = flightObstacles([scaledBuilding(b, k)])
    var i = 0
    for o in obstacles where o.id == b.id && i < fresh.count { o.height = fresh[i].height; o.polygon = fresh[i].polygon; i += 1 }
    return i
}

// ---- geometry -------------------------------------------------------------------------------------------------------------
/// hubs.js `hubGeometry`: roof, walls and the spire/column frame of one building, in scene coordinates (y down).
struct HubGeometry {
    var id: Int, height: Double, layer: Double
    var roof: [SIMD2<Double>]
    var centre: SIMD2<Double>
    var width: Double
    var base: SIMD2<Double>, tip: SIMD2<Double>
    var spire: Double, column: Double
    var walls: [GrowthSurface]
    var ground: SIMD2<Double>
    var radius: Double
}

func hubGeometry(_ b: GrowthBuilding) -> HubGeometry? {
    let walls = b.surfaces.filter { $0.isWall }, roofs = b.surfaces.filter { $0.kind == "roof" && !$0.points.isEmpty }   // empty roof: hardening, see GrowthSurface.isWall
    if walls.isEmpty || roofs.isEmpty { return nil }
    let height = walls.map { $0.points[1].y - $0.points[2].y }.max()!
    func area(_ q: [SIMD2<Double>]) -> Double {
        var s = 0.0
        for i in 0..<q.count { let n = q[(i + 1) % q.count]; s += q[i].x * n.y - n.x * q[i].y }
        return abs(s) / 2
    }
    let roof = roofs.dropFirst().reduce(roofs[0]) { area($1.points) > area($0.points) ? $1 : $0 }, q = roof.points
    var cx = 0.0, cy = 0.0
    for p in q { cx += p.x; cy += p.y }
    let centre = SIMD2(cx / Double(q.count), cy / Double(q.count))
    let back = q.dropFirst().reduce(q[0]) { $1.y < $0.y ? $1 : $0 }
    let xs = q.map { $0.x }, width = xs.max()! - xs.min()!
    let spire = min(40, max(30, height * 0.8)), column = max(height * 2.5, spire * 2)
    // footprint: the roof dropped by the wall height; the ring circles it on the ground
    let fx = q.map { $0.x }, fy = q.map { $0.y + height }
    return HubGeometry(id: b.id, height: height, layer: roof.layer, roof: q, centre: centre, width: width, base: back,
                       tip: SIMD2(back.x, back.y - spire), spire: spire, column: column,
                       walls: walls.filter { $0.points[1].y - $0.points[2].y >= height * 0.4 },
                       ground: SIMD2((fx.min()! + fx.max()!) / 2, (fy.min()! + fy.max()!) / 2), radius: (fx.max()! - fx.min()!) / 2)
}

// ---- the lights -----------------------------------------------------------------------------------------------------------
/// hubs.js `createHubLights`: geometry of each hub through the growth transform (cached; `reset()` after it changes) and the
/// painter calls that light an open hub.
final class HubLights {
    struct Entry { var building: Int; var colour: String; var questions: Int }

    let growth: GrowthModel
    private let depth: (Double) -> Double
    private let reduced: () -> Bool
    private var cache: [Int: HubGeometry] = [:], missing = Set<Int>()
    private(set) var hubs: [Entry] = []

    /// - depth: main.js `depth(layer)`, `SimData.depth`.
    /// - reduced: `matchMedia('(prefers-reduced-motion: reduce)').matches`.
    init(growth: GrowthModel, depth: @escaping (Double) -> Double, reduced: @escaping () -> Bool) {
        self.growth = growth; self.depth = depth; self.reduced = reduced
    }

    func reset() { cache.removeAll(); missing.removeAll() }
    func set(_ list: [Entry]) { hubs = list }

    /// `hubs.geometry(id)`: the building as it stands now.
    func geometry(_ id: Int) -> HubGeometry? {
        if let g = cache[id] { return g }
        if missing.contains(id) { return nil }
        guard let b = growth.buildings[id], let g = hubGeometry(growth.grown(b)) else { missing.insert(id); return nil }
        cache[id] = g
        return g
    }

    /// The sign's anchor (live.js `hubSign`: `G.base` and `G.spire`): x, y of the spire's foot and the spire's height.
    func signAnchor(_ id: Int) -> SIMD3<Double>? { geometry(id).map { SIMD3($0.base.x, $0.base.y, $0.spire) } }

    func signal(questions: Int, now: Double) -> (gold: Bool, k: Double) { hubSignal(questions: questions, now: now, reduced: reduced()) }

    private func rgba(_ c: SIMD3<Double>, _ a: Double) -> PaintStyle { .rgba(PaintColor(c.x / 255, c.y / 255, c.z / 255, a)) }
    private func rgb(_ hex: String) -> SIMD3<Double> {
        // hubs.js `rgb` falls back to violet; displayColour always returns a valid colour, so this is the parse
        let u = Array(hex.utf8)
        guard u.count == 7, u[0] == UInt8(ascii: "#"), let n = UInt32(hex.dropFirst(), radix: 16) else { return SIMD3(180, 140, 255) }
        return SIMD3(Double((n >> 16) & 255), Double((n >> 8) & 255), Double(n & 255))
    }

    /// hubs.js `draw(g, now)`: `now` in ms on the runtime clock.
    func draw(painter g: PainterAPI, now: Double) {
        if hubs.isEmpty { return }
        g.save(); g.globalAlpha = 1
        for h in hubs {
            guard let G = geometry(h.building) else { continue }
            let c = rgb(displayColourHex(h.colour)), s = signal(questions: h.questions, now: now)
            let beacon = s.gold ? hubGold : c, z = depth(G.layer) - 0.000002
            // ground ring at the foot: crisp outline, soft pool in the bloom pass; ground depth, so buildings hide it
            let gx = G.ground.x, gy = G.ground.y, R = G.radius * 1.45 + 4
            g.globalCompositeOperation = .lighter; g.depth = 0.934
            g.strokeStyle = rgba(c, 0.75); g.lineWidth = 1.1; g.beginPath(); g.ellipse(gx, gy, R, R / 2, 0, 0, .pi * 2); g.stroke()
            var r = g.createRadialGradient(gx, gy, 0, gx, gy, R * 1.25); r.addColorStop(0, rgba(c, 0.5)); r.addColorStop(1, rgba(c, 0))
            g.fillStyle = .gradient(r); g.beginPath(); g.ellipse(gx, gy, R * 1.25, R * 0.62, 0, 0, .pi * 2); g.fill()
            // edge light: an upward wash and lit corners on the hub's own walls
            for f in G.walls {
                let a = f.points[0], b = f.points[1], cc = f.points[2], d = f.points[3]
                g.depth = depth(f.layer) - 0.000002; g.uplight(f.points, c, 0.32, nil)
                g.strokeStyle = rgba(c, 0.9); g.lineWidth = 0.7; g.beginPath(); g.moveTo(a.x, a.y); g.lineTo(d.x, d.y); g.lineTo(cc.x, cc.y); g.lineTo(b.x, b.y); g.stroke()
            }
            g.depth = z; g.strokeStyle = rgba(c, 0.9); g.lineWidth = 0.7; g.beginPath()
            for (i, p) in G.roof.enumerated() { if i > 0 { g.lineTo(p.x, p.y) } else { g.moveTo(p.x, p.y) } }
            g.closePath(); g.stroke()
            // light column above the roof, fading upward: a thin core and a wider bloom
            let cx = G.centre.x, cy = G.centre.y, top = cy - G.column, w = max(2.4, G.width * 0.22)
            g.uplight([SIMD2(cx - w / 2, cy), SIMD2(cx + w / 2, cy), SIMD2(cx + w / 2, top), SIMD2(cx - w / 2, top)], c, 0.8, nil)
            let l = g.createLinearGradient(cx, cy, cx, top); l.addColorStop(0, rgba(c, 0.75)); l.addColorStop(1, rgba(c, 0))
            g.fillStyle = .gradient(l); g.fillRect(cx - w * 2, top, w * 4, cy - top)
            // spire and beacon
            g.globalCompositeOperation = .sourceOver; g.strokeStyle = rgba(SIMD3(150, 160, 190), 0.95); g.lineWidth = 0.9
            g.beginPath(); g.moveTo(G.base.x, G.base.y); g.lineTo(G.tip.x, G.tip.y); g.stroke()
            g.globalCompositeOperation = .lighter
            let tx = G.tip.x, ty = G.tip.y
            g.fillStyle = rgba(beacon, 0.35 + 0.65 * s.k); g.beginPath(); g.ellipse(tx, ty, 2, 2, 0, 0, .pi * 2); g.fill()
            r = g.createRadialGradient(tx, ty, 0, tx, ty, 22); r.addColorStop(0, rgba(beacon, 0.9 * s.k)); r.addColorStop(1, rgba(beacon, 0))
            g.fillStyle = .gradient(r); g.beginPath(); g.ellipse(tx, ty, 22, 22, 0, 0, .pi * 2); g.fill()
        }
        g.restore()
    }
}

// ---- the module -----------------------------------------------------------------------------------------------------------
/// The hubs of the live city as one simulation module: each step it lists the open, placed hubs (live.js `draw`), hands them
/// to `HubHeights` and `HubLights`; `draw` lights them; `fillLift` writes the frame's `lift[]`. S8 registers it and sets
/// `onClearance` / `onWalls` to S5's planner and walls. Reading hubs needs `LiveState.hubProject`, so it takes the concrete state.
final class HubsModule: SimModule {
    let growth: GrowthModel
    let heights: HubHeights
    let lights: HubLights
    private unowned let live: LiveState

    init(live: LiveState, sim: SimData) {
        self.live = live
        growth = GrowthModel(sim: sim)
        let buildings = sim.buildings.map(GrowthBuilding.init)
        heights = HubHeights(growth: growth, ownerHeight: HubHeights.ownerHeight(pads: sim.pads, buildings: buildings))
        lights = HubLights(growth: growth, depth: { sim.depth($0) }, reduced: { [unowned live] in live.reduceMotion })
        heights.onMoved = { [unowned lights] _ in lights.reset() }
        live.hubLights = lights
    }

    /// `growth.set(/city)`: territory levels; the page resets the lights with it.
    func citySnapshot(plotOwners: [LivePlotOwner], projects: [LiveProject]) {
        growth.set(plotOwners: plotOwners, projects: projects.map { $0.id })
        lights.reset()
    }

    /// live.js `draw`'s hub list: the placed, open hubs (`hubProject(t)`), as `gpu.hubs.set` and `gpu.hubHeights` get them.
    /// A function of the state alone, so the S4 parity (s4-state-parity.mjs, against the page's own `live.draw()`) can compare it.
    static func listing(_ live: LiveState) -> (lights: [Entry], heights: [HubHeightEntry]) {
        let open = live.towers.filter { live.hubProject($0) != nil && $0.lot?.building != nil }
        return (open.compactMap { t in live.hubProject(t).map { Entry(building: t.lot!.building!, colour: $0.colour, questions: t.questions) } },
                open.map { HubHeightEntry(building: $0.lot!.building!, ctx: Double($0.ctx)) })
    }

    func update(now: Double, dt: Double) {
        let list = HubsModule.listing(live)
        lights.set(list.lights)
        heights.update(list.heights, now: now, reduceMotion: live.reduceMotion)
    }

    func draw(now: Double, painter: PainterAPI) { lights.draw(painter: painter, now: now) }

    func fillLift(_ frame: SimFrame) { growth.fillLift(&frame.lift) }

    typealias Entry = HubLights.Entry
}
