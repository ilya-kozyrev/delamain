// Growth: how buildings rise (METAL-PORT.md, section 3.6; slice S6). `liftPoint` and `GrowthModel.point` are the page's
// vertex transform; the GPU applies it as `p.y -= base * lift[building]`, so the simulation only keeps the coefficient per
// building (`fillLift`): a hub's height factor minus one, else the plot's level times 0.09, else 0. `HubHeights` is
// main.js `hubHeights`: a hub's building grows with its session context, 3 s per change, at most one change per 10 s,
// at once under reduced motion. Ported value for value in Double, as JS computes; deliberate differences are marked DEVIATION.
// PORTED_FROM viz/assets/gl/growth.js sha256:b3d0edae592a7ee1aa7665a6612d6c70ac2d57432832332d7018864bab66eab0 (displayColour, liftPoint, createGrowthModel: entry, point, setHubScale, hubScale)
// PORTED_FROM viz/assets/gl/main.js sha256:9c561a7089dc6b4474fdebef512a699a725689ec68bb144622424ebe8cf8d63a (hubHeights, hubShape, hubClearance, wallHeight)
// PORTED_FROM viz/assets/gl/flight.js sha256:c5930110c0b03f6f17a739ef7bc7ec2fbf4ad6447626506f54c6b71e4e1bdf7e (settle)
import Foundation

// ---- buildings ----------------------------------------------------------------------------------------------------------
/// One face of a building, in scene coordinates (y down). Walls: q0 and q1 on the ground line, q2 and q3 above them.
struct GrowthSurface {
    var kind: String
    var points: [SIMD2<Double>]
    var layer: Double
    /// A wall has its four corners. Hardening, not in the page: JS throws on a short wall, scene.json is baked so none exists, and the
    /// saver must not trap at load if one ever does, so a wall with fewer than four points is not a wall here (it lifts as equipment).
    var isWall: Bool { kind == "wall" && points.count >= 4 }
}

/// scene.json `buildings[i]` with SIMD points; `SimBuilding` is the decoded sim.json form.
struct GrowthBuilding {
    var id: Int
    var kind: String
    var ground: SIMD2<Double>
    var surfaces: [GrowthSurface]

    init(id: Int, kind: String, ground: SIMD2<Double>, surfaces: [GrowthSurface]) {
        self.id = id; self.kind = kind; self.ground = ground; self.surfaces = surfaces
    }

    init(_ b: SimBuilding) {
        self.init(id: b.id, kind: b.kind, ground: SIMD2(b.ground[0], b.ground[1]), surfaces: b.surfaces.map { s in
            GrowthSurface(kind: s.kind, points: s.points.map { SIMD2($0[0], $0[1]) }, layer: s.layer)
        })
    }

    /// main.js `wallHeight`: the tallest wall.
    var wallHeight: Double {
        var h = 0.0
        for f in surfaces where f.isWall && f.points.count > 2 { h = max(h, f.points[1].y - f.points[2].y) }
        return h
    }
}

extension SimBuilding {
    /// The sim.json form of a building S6 has scaled (`hubShape`), for S5's arrival walls (S8 merge).
    init(_ g: GrowthBuilding) {
        self.init(id: g.id, kind: g.kind, ground: [g.ground.x, g.ground.y],
                  surfaces: g.surfaces.map { SimSurface(kind: $0.kind, points: $0.points.map { [$0.x, $0.y] }, layer: $0.layer) })
    }
}

// ---- colour -------------------------------------------------------------------------------------------------------------
/// growth.js `rgb`: `#rrggbb` (any case), else the page's fallback blue-grey.
private func growthRGB(_ hex: String) -> [Double] {
    let u = Array(hex.utf8)
    guard u.count == 7, u[0] == UInt8(ascii: "#"), let n = UInt32(hex.dropFirst(), radix: 16), u.dropFirst().allSatisfy({ $0 != UInt8(ascii: "+") && $0 != UInt8(ascii: "-") }) else {
        return [150, 180, 210]
    }
    return [Double((n >> 16) & 255), Double((n >> 8) & 255), Double(n & 255)]
}

/// growth.js `displayColour`: the project colour lifted towards white until its luminance reaches 0.26, as `#rrggbb`.
/// JS rounds with Math.round (ties up); every value here is positive, so half-away-from-zero is the same.
func displayColourHex(_ hex: String) -> String {
    let c = growthRGB(hex)
    func linear(_ v: Double) -> Double { let v = v / 255; return v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
    var t = 0.0
    while t <= 1 {
        let out = c.map { ($0 + (255 - $0) * t).rounded(.toNearestOrAwayFromZero) }
        let l = [0.2126, 0.7152, 0.0722]
        var luminance = 0.0
        for i in 0..<3 { luminance += linear(out[i]) * l[i] }
        if luminance >= 0.26 { return "#" + out.map { String(format: "%02x", Int($0)) }.joined() }
        t += 0.025
    }
    return "#ffffff"
}

func displayColour(_ hex: String) -> RGB {
    let c = growthRGB(displayColourHex(hex))
    return RGB(Int(c[0]), Int(c[1]), Int(c[2]))
}

// ---- the lift of one point ------------------------------------------------------------------------------------------------
/// growth.js `liftPoint`: raise `building` by `lift` x its height. Wall vertices stretch from their ground line, the roof and
/// the equipment translate by the full wall height, so the front wall's ground vertices stay.
func liftPoint(_ building: GrowthBuilding, _ p: SIMD2<Double>, _ lift: Double) -> SIMD2<Double> {
    var height = 0.0
    for f in building.surfaces where f.isWall {
        let a = f.points[0], b = f.points[1], c = f.points[2], h = b.y - c.y
        height = max(height, h)
        if p.x < min(a.x, b.x) - 0.001 || p.x > max(a.x, b.x) + 0.001 { continue }
        let groundY = a.y + (p.x - a.x) * (b.y - a.y) / (b.x - a.x)
        if p.y <= groundY + 0.001 && p.y >= groundY - h - 0.001 { return SIMD2(p.x, p.y - max(0, groundY - p.y) * lift) }
    }
    return SIMD2(p.x, p.y - height * lift)
}

/// flight.js `settle`: the quintic ease the rise uses.
func growthSettle(_ t: Double) -> Double {
    let t = max(0, min(1, t))
    return t * t * t * (10 + t * (-15 + 6 * t))
}

// ---- the growth model -----------------------------------------------------------------------------------------------------
/// The part of growth.js `createGrowthModel` the Activity view uses: which building stands on which plot, the plot owners of
/// `/city`, and a hub's own height factor. `set` takes the plots and projects of the last `/city`.
final class GrowthModel {
    let buildings: [Int: GrowthBuilding]
    let ordered: [GrowthBuilding]
    private let buildingPlot: [Int: Int]
    private let fixed: Set<Int>
    private var owners: [Int: LivePlotOwner] = [:]
    private var projects: Set<String> = []
    private var hubScales: [Int: Double] = [:]

    /// - plots: growth-plots.json `plots` (id, building), in file order: a building on two plots keeps the last, as `new Map`.
    /// - fixed: the buildings that carry a pad of scene.json (`SimData.fixedBuildings`).
    init(buildings: [GrowthBuilding], plots: [(id: Int, building: Int?)], fixed: [Int]) {
        ordered = buildings
        self.buildings = Dictionary(buildings.map { ($0.id, $0) }, uniquingKeysWith: { $1 })
        var bp: [Int: Int] = [:]
        for p in plots { if let b = p.building { bp[b] = p.id } }
        buildingPlot = bp
        self.fixed = Set(fixed)
    }

    convenience init(sim: SimData) {
        self.init(buildings: sim.buildings.map(GrowthBuilding.init), plots: sim.plots.map { ($0.id, $0.building) }, fixed: sim.fixedBuildings)
    }

    /// `growth.set(data)`: the last `/city`.
    func set(plotOwners: [LivePlotOwner], projects ids: [String]) {
        owners = Dictionary(plotOwners.map { ($0.id, $0) }, uniquingKeysWith: { $1 })
        projects = Set(ids)
    }

    /// growth.js `hubScale(id)`: 1 when the hub has no factor.
    func hubScale(_ id: Int) -> Double { hubScales[id] ?? 1 }
    func hasHubScale(_ id: Int) -> Bool { hubScales[id] != nil }
    func setHubScale(_ id: Int, _ k: Double?) { if let k { hubScales[id] = k } else { hubScales[id] = nil } }

    /// growth.js `entry(id)`, reduced to the level: the owner's plot of this building, when it is a plain house (`kind` "b"),
    /// not reserved, and its project is known.
    private func level(_ id: Int) -> Int? {
        guard let plot = buildingPlot[id].flatMap({ owners[$0] }), !plot.reserved, buildings[id]?.kind == "b", projects.contains(plot.owner) else { return nil }
        return plot.level
    }

    /// The coefficient the GPU multiplies a vertex's base height with: `point(id, p) = (p.x, p.y - base(p) * lift)`.
    /// A hub's factor wins over the plot level, also on a building that carries a pad.
    func liftCoefficient(_ id: Int) -> Double {
        if let k = hubScales[id] { return k == 1 ? 0 : k - 1 }
        guard let level = level(id), !fixed.contains(id) else { return 0 }
        return Double(max(0, min(3, level))) * 0.09
    }

    /// growth.js `point(id, p)`.
    func point(_ id: Int, _ p: SIMD2<Double>) -> SIMD2<Double> {
        if let k = hubScales[id] { return k == 1 ? p : liftPoint(buildings[id]!, p, k - 1) }
        guard let level = level(id), !fixed.contains(id) else { return p }
        return liftPoint(buildings[id]!, p, Double(max(0, min(3, level))) * 0.09)
    }

    /// The building as `point` shows it now (hubs.js passes every vertex through growth.point).
    func grown(_ b: GrowthBuilding) -> GrowthBuilding {
        var out = b
        out.surfaces = b.surfaces.map { f in var g = f; g.points = f.points.map { point(b.id, $0) }; return g }
        return out
    }

    /// `SimFrame.lift`: the coefficient of every building (index = building id).
    func fillLift(_ lift: inout [Float]) {
        for b in ordered where b.id >= 0 && b.id < lift.count { lift[b.id] = Float(liftCoefficient(b.id)) }
    }
}

// ---- the hub height animation ---------------------------------------------------------------------------------------------
/// One placed, open hub as `live.draw` hands it to `gpu.hubHeights`.
struct HubHeightEntry { var building: Int; var ctx: Double; var open = true }

/// main.js `hubHeights` with its state (`hubState`, `hubLifts`, `clearK`, `hubIds`). The page also rebuilds meshes there;
/// here the GPU reads `lift[]`, so a rise costs one record, and the three things the page does next to it are callbacks:
/// `onClearance(id, k)` patches the flight obstacles (hubs.swift `raiseClearance`), `onWalls()` rebuilds the arrival walls
/// from `hubShape`, `onMoved(ids)` lets `HubLights.reset()` follow.
final class HubHeights {
    static let riseMs = 3000.0, minGapMs = 10000.0

    struct State { var k, from, to, start, changed: Double }

    let growth: GrowthModel
    let ownerHeight: Double
    private(set) var state: [Int: State] = [:]
    private(set) var order: [Int] = []
    private(set) var lifts: [Int: Double] = [:]
    private(set) var clearK: [Int: Double] = [:]
    private(set) var hubIds = Set<Int>()
    var onClearance: ((Int, Double) -> Void)?
    var onWalls: (() -> Void)?
    var onMoved: ((Set<Int>) -> Void)?

    init(growth: GrowthModel, ownerHeight: Double) { self.growth = growth; self.ownerHeight = ownerHeight }

    /// main.js `ownerHeight`: the wall height of the building nearest the tallest hero pad's roof (`buildingAt`).
    static func ownerHeight(pads: [SimScenePad], buildings: [GrowthBuilding]) -> Double {
        var hero: SimScenePad?
        for p in pads where p.kind == "hero" { if hero == nil || p.h > hero!.h { hero = p } }   // a stable sort keeps the first of equal heights
        guard let h = hero, var best = buildings.first else { return 0 }
        let x = h.g[0] * 0.75, y = h.g[1] * 0.75 - 40
        for b in buildings.dropFirst() where jsHypot(b.ground.x - x, b.ground.y - y) < jsHypot(best.ground.x - x, best.ground.y - y) { best = b }
        return best.wallHeight
    }

    /// The factor now (main.js `hubFactors`).
    var factors: [Int: Double] { state.mapValues { $0.k } }

    /// main.js `hubShape(b)`: the building at the height flights and arrival walls were last told about.
    func hubShape(_ b: GrowthBuilding) -> GrowthBuilding { clearK[b.id].map { scaledBuilding(b, $0) } ?? b }

    private func clearance(_ id: Int, _ k: Double) -> Bool { onClearance?(id, k); clearK[id] = k; return true }

    /// `list`: every placed, open hub; a building missing from it returns to 1.0. `reduceMotion`: `matchMedia` of the page.
    func update(_ list: [HubHeightEntry], now: Double, reduceMotion: Bool) {
        var targets: [Int: Double] = [:], targetOrder: [Int] = []
        for h in list {
            guard let b = growth.buildings[h.building], scalableHub(b) else { continue }
            let k = hubHeightFactor(h.ctx, open: h.open, height: b.wallHeight, ownerHeight: ownerHeight)
            if targets[b.id] == nil { targetOrder.append(b.id) }
            targets[b.id] = max(targets[b.id] ?? 1, k)
        }
        var moved: [Int] = [], movedSet = Set<Int>(), walls = false
        func move(_ id: Int) { if movedSet.insert(id).inserted { moved.append(id) } }
        // first sight (page load, a hub placed later): the current height at once, no rise
        let fresh = targetOrder.filter { state[$0] == nil && targets[$0] != 1 }
        for id in fresh {
            let k = targets[id]!
            hubIds.insert(id); state[id] = State(k: k, from: k, to: k, start: 0, changed: now); order.append(id); move(id)
            if k != 1 { walls = clearance(id, k) }
        }
        for id in fresh { growth.setHubScale(id, targets[id]!) }
        for id in order {
            var s = state[id]!
            let target = targets[id] ?? 1
            if target != s.to && now - s.changed >= HubHeights.minGapMs {
                s.from = s.k; s.to = target; s.changed = now
                if reduceMotion { s.k = target; s.start = 0; move(id); state[id] = s; walls = clearance(id, target) }
                else { s.start = now; state[id] = s; if target > (clearK[id] ?? 1) { walls = clearance(id, target) } }
            }
            s = state[id]!
            if s.start != 0 {
                let u = min(1, (now - s.start) / HubHeights.riseMs)
                s.k = s.from + (s.to - s.from) * growthSettle(u); move(id)
                if u >= 1 {
                    s.k = s.to; s.start = 0; state[id] = s
                    if (clearK[id] ?? 1) != s.to { walls = clearance(id, s.to) }
                }
                state[id] = s
            }
        }
        if walls { onWalls?() }
        if moved.isEmpty { return }
        for id in moved {
            let k = state[id]!.k
            growth.setHubScale(id, k)
            lifts[id] = growth.buildings[id]!.wallHeight * (k - 1)
        }
        onMoved?(movedSet)
    }
}
