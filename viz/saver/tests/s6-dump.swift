// S6 parity, the Swift side: runs Growth.swift and Hubs.swift over the inputs s6-parity.mjs wrote and writes the same
// results the page's modules gave. Built into the saver's module by s6-offscreen.sh.
// Usage: s6-dump <Resources dir with sim.json> <input.json> <output.json>
// S6_PERTURB=factor|lift|heights|clearance|draw|colour changes one input on this side to prove the check fails.
import Foundation

/// A painter that records its calls in the shape s6-parity.mjs's recorder writes.
final class RecordingPainter: PainterAPI {
    var events: [[Any]] = []
    private var gradients = 0
    var depth = 0.0 { didSet { events.append(["depth", depth]) } }
    var fillStyle = PaintStyle.rgba(PaintColor(0, 0, 0)) { didSet { record("fillStyle", fillStyle) } }
    var strokeStyle = PaintStyle.rgba(PaintColor(0, 0, 0)) { didSet { record("strokeStyle", strokeStyle) } }
    var lineWidth = 1.0 { didSet { events.append(["lineWidth", lineWidth]) } }
    var globalAlpha = 1.0 { didSet { events.append(["globalAlpha", globalAlpha]) } }
    var globalCompositeOperation = PaintComposite.sourceOver { didSet { events.append(["globalCompositeOperation", globalCompositeOperation == .lighter ? "lighter" : "source-over"]) } }
    var vertices: Int { 0 }
    var soft: PainterStream { PainterStream() }
    var sharp: PainterStream { PainterStream() }
    private var ids: [ObjectIdentifier: Int] = [:]
    private var keep: [PaintGradient] = []   // a freed gradient's address would be reused, and with it its identifier

    /// The page's recorder logs a gradient's stops when they are added, which is between its creation and its use; a gradient here
    /// keeps them, so they are written when the gradient is first used (the code between the two never draws).
    private var stopped = Set<ObjectIdentifier>()
    private func record(_ name: String, _ s: PaintStyle) {
        if case .gradient(let g) = s, stopped.insert(ObjectIdentifier(g)).inserted {
            for st in g.stops { if case .rgba(let k) = st.colour { events.append(["stop", ids[ObjectIdentifier(g)] ?? -1, st.t, k.r, k.g, k.b, k.a]) } }
        }
        events.append([name] + style(s))
    }
    private func style(_ s: PaintStyle) -> [Any] {
        switch s {
        case .rgba(let c): return ["rgba", c.r, c.g, c.b, c.a]
        case .gradient(let g): return ["grad", ids[ObjectIdentifier(g)] ?? -1]
        case .css(let c): return ["css", c]
        }
    }
    func reset() {}
    func save() { events.append(["save"]) }
    func restore() { events.append(["restore"]) }
    func translate(_ x: Double, _ y: Double) {}
    func scale(_ x: Double, _ y: Double) {}
    func rotate(_ a: Double) {}
    func beginPath() { events.append(["beginPath"]) }
    func moveTo(_ x: Double, _ y: Double) { events.append(["moveTo", x, y]) }
    func lineTo(_ x: Double, _ y: Double) { events.append(["lineTo", x, y]) }
    func closePath() { events.append(["closePath"]) }
    func arc(_ x: Double, _ y: Double, _ r: Double, _ a: Double, _ b: Double) {}
    func ellipse(_ x: Double, _ y: Double, _ rx: Double, _ ry: Double, _ rot: Double, _ a: Double, _ b: Double) { events.append(["ellipse", x, y, rx, ry, rot, a, b]) }
    func fill() { events.append(["fill"]) }
    func stroke() { events.append(["stroke"]) }
    func fillRect(_ x: Double, _ y: Double, _ w: Double, _ h: Double) { events.append(["fillRect", x, y, w, h]) }
    func ribbon(_ points: [SIMD2<Double>], _ colour: PaintStyle, _ widths: [Double], _ alphas: [Double], mode: Int) {}
    func trail(_ points: [SIMD2<Double>], _ colour: PaintStyle, _ width: Double) {}
    func uplight(_ points: [SIMD2<Double>], _ colour: SIMD3<Double>, _ gain: Double, _ gains: [Double]?) {
        events.append(["uplight", points.flatMap { [$0.x, $0.y] }, [colour.x, colour.y, colour.z], gain, gains ?? NSNull()])
    }
    func createRadialGradient(_ x0: Double, _ y0: Double, _ r0: Double, _ x1: Double, _ y1: Double, _ r1: Double) -> PaintGradient {
        let g = PaintGradient(kind: .radial, x: x0, y: y0, r: r0, x1: x1, y1: y1, matrix: [1, 0, 0, 1, 0, 0])
        keep.append(g); ids[ObjectIdentifier(g)] = gradients; events.append(["createRadial", gradients, x0, y0, r0, x1, y1, r1]); gradients += 1
        return g
    }
    func createLinearGradient(_ x0: Double, _ y0: Double, _ x1: Double, _ y1: Double) -> PaintGradient {
        let g = PaintGradient(kind: .linear, x: x0, y: y0, r: 0, x1: x1, y1: y1, matrix: [1, 0, 0, 1, 0, 0])
        keep.append(g); ids[ObjectIdentifier(g)] = gradients; events.append(["createLinear", gradients, x0, y0, x1, y1]); gradients += 1
        return g
    }
    func drawImage(_ image: PaintImage, _ x: Double, _ y: Double, _ w: Double, _ h: Double) {}
    func preload(_ image: PaintImage) {}
}

func num(_ v: Any?) -> Double { (v as? NSNumber)?.doubleValue ?? 0 }
func int(_ v: Any?) -> Int { (v as? NSNumber)?.intValue ?? 0 }
func pair(_ v: Any?) -> [Double] { (v as? [Any] ?? []).map(num) }

func flat(_ p: [SIMD2<Double>]) -> [Double] { p.flatMap { [$0.x, $0.y] } }
func geom(_ g: HubGeometry?) -> Any {
    guard let G = g else { return NSNull() }
    return [G.id, G.height, G.layer, flat(G.roof), [G.centre.x, G.centre.y], G.width, [G.base.x, G.base.y], [G.tip.x, G.tip.y], G.spire, G.column,
            G.walls.map { [$0.layer, flat($0.points)] as [Any] }, [G.ground.x, G.ground.y], G.radius] as [Any]
}

@main
struct S6Dump {
    static func main() throws {
        let args = CommandLine.arguments
        guard args.count >= 4 else { print("usage: s6-dump <Resources> <input.json> <output.json>"); exit(2) }
        let perturb = ProcessInfo.processInfo.environment["S6_PERTURB"] ?? ""
        let input = try JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: args[2]))) as! [String: Any]
        let sim = try SimData.load(from: URL(fileURLWithPath: args[1]))
        let buildings = sim.buildings.map(GrowthBuilding.init)
        let byId = Dictionary(buildings.map { ($0.id, $0) }, uniquingKeysWith: { $1 })
        var out: [String: Any] = [:]

        // ---- pure functions ---------------------------------------------------------------------------------------------
        out["factor"] = (input["factor"] as! [[String: Any]]).map { c -> Double in
            let owner = (c["owner"] as? NSNumber)?.doubleValue ?? .infinity
            return hubHeightFactor(num(c["ctx"]) + (perturb == "factor" ? 5000 : 0), open: (c["open"] as! NSNumber).boolValue, height: num(c["height"]), ownerHeight: owner)
        }
        out["signal"] = (input["signal"] as! [[String: Any]]).map { c -> [Double] in
            let s = hubSignal(questions: int(c["q"]), now: num(c["now"]), reduced: (c["reduced"] as! NSNumber).boolValue)
            return [s.gold ? 1 : 0, s.k]
        }
        out["colour"] = (input["colour"] as! [String]).map { displayColourHex($0 == "#8bb0b4" && perturb == "colour" ? "#8bb0b5" : $0) }
        out["ownerHeight"] = HubHeights.ownerHeight(pads: sim.pads, buildings: buildings)
        out["scalable"] = buildings.filter(scalableHub).map { $0.id }
        out["geometry"] = buildings.map { geom(hubGeometry($0)) }
        out["liftPoints"] = (input["liftPoints"] as! [[String: Any]]).map { c -> [Double] in
            let p = pair(c["p"]), r = liftPoint(byId[int(c["b"])]!, SIMD2(p[0], p[1]), num(c["lift"]))
            return [r.x, r.y]
        }
        out["scaled"] = (input["scaled"] as! [[String: Any]]).map { c in
            scaledBuilding(byId[int(c["b"])]!, num(c["k"])).surfaces.map { flat($0.points) }
        }
        do {
            let obstacles = flightObstacles(buildings)
            func snap() -> [Any] { obstacles.map { [$0.id, $0.height, flat($0.polygon)] as [Any] } }
            let before = snap()
            let counts = (input["clearance"] as! [[String: Any]]).enumerated().map { i, c in
                raiseClearance(obstacles, byId[int(c["b"])]!, num(c["k"]) + (perturb == "clearance" && i == 49 ? 0.1 : 0))
            }
            out["clearance"] = ["before": before, "counts": counts, "after": snap()] as [String: Any]
        }

        // ---- lift[] ------------------------------------------------------------------------------------------------------
        func owners(_ v: Any?) -> [LivePlotOwner] {
            (v as! [[String: Any]]).enumerated().map { i, o in
                LivePlotOwner(id: int(o["id"]), owner: o["owner"] as? String ?? "", dark: (o["dark"] as? NSNumber)?.boolValue ?? false,
                              level: int(o["level"]) + (perturb == "lift" && i % 10 == 1 ? 1 : 0), reserved: (o["reserved"] as? NSNumber)?.boolValue ?? false)
            }
        }
        out["lifts"] = (input["lifts"] as! [[String: Any]]).map { c -> [String: Any] in
            let g = GrowthModel(sim: sim)
            g.set(plotOwners: owners(c["plotOwners"]), projects: c["projects"] as! [String])
            for kv in c["hubScales"] as! [[Any]] { g.setHubScale(int(kv[0]), num(kv[1])) }
            var lift = [Float](repeating: 0, count: CityCounts.buildings)
            g.fillLift(&lift)
            var consistent = true
            let points = buildings.map { b -> [[Double]] in
                let coefficient = g.liftCoefficient(b.id)
                if lift[b.id] != Float(coefficient) { consistent = false }
                // the GPU's formula: p.y - base * lift; liftPoint(b, p, c) is that with the building's own base
                return b.surfaces.map { f in flat(f.points.map { liftPoint(b, $0, coefficient) }) }
            }
            // growth.point itself must give the same points as the coefficient does
            for b in buildings where g.hasHubScale(b.id) || g.liftCoefficient(b.id) != 0 {
                for f in b.surfaces { for p in f.points where g.point(b.id, p) != liftPoint(b, p, g.liftCoefficient(b.id)) { consistent = false } }
            }
            return ["points": points, "consistent": consistent]
        }

        // ---- hubHeights --------------------------------------------------------------------------------------------------
        out["heights"] = (input["heights"] as! [[String: Any]]).map { spec -> [Any] in
            let growth = GrowthModel(sim: sim)
            let heights = HubHeights(growth: growth, ownerHeight: HubHeights.ownerHeight(pads: sim.pads, buildings: buildings))
            let obstacles = flightObstacles(buildings)
            var clr: [[Any]] = [], walls = 0, moved = 0
            heights.onClearance = { id, k in clr.append([id, k]); raiseClearance(obstacles, byId[id]!, k) }
            heights.onWalls = { walls = 1 }
            heights.onMoved = { _ in moved = 1 }
            let t0 = num(spec["t0"]), dtMs = num(spec["dtMs"]), steps = int(spec["steps"]), reduced = (spec["reduced"] as! NSNumber).boolValue
            let events = (spec["events"] as! [[Any]]).map { (from: int($0[0]), list: ($0[1] as! [[String: Any]]).map {
                HubHeightEntry(building: int($0["building"]), ctx: num($0["ctx"]), open: ($0["open"] as! NSNumber).boolValue) }) }
            var list: [HubHeightEntry] = [], rows: [Any] = []
            for n in 0..<steps {
                for e in events where e.from == n { list = e.list }
                clr = []; walls = 0; moved = 0
                heights.update(list, now: t0 + Double(n) * dtMs + (perturb == "heights" ? 1 : 0), reduceMotion: reduced)
                rows.append([
                    "s": heights.order.map { id -> [Double] in let s = heights.state[id]!; return [Double(id), s.k, s.from, s.to, s.start, s.changed] },
                    "l": heights.lifts.keys.sorted().map { [Double($0), heights.lifts[$0]!] },
                    "c": heights.clearK.keys.sorted().map { [Double($0), heights.clearK[$0]!] },
                    "clr": clr, "w": walls, "m": moved,
                    "hs": heights.order.map { growth.hubScale($0) },
                ] as [String: Any])
            }
            return rows
        }

        // ---- HubLights.draw ----------------------------------------------------------------------------------------------
        out["draw"] = (input["draw"] as! [[String: Any]]).map { c -> [String: Any] in
            let growth = GrowthModel(sim: sim)
            for kv in c["hubScales"] as! [[Any]] { growth.setHubScale(int(kv[0]), num(kv[1])) }
            let reduced = (c["reduced"] as! NSNumber).boolValue != (perturb == "draw")
            let lights = HubLights(growth: growth, depth: { sim.depth($0) }, reduced: { reduced })
            let hubs = (c["hubs"] as! [[String: Any]]).map { HubLights.Entry(building: int($0["building"]), colour: $0["colour"] as! String, questions: int($0["questions"])) }
            lights.set(hubs)
            let painter = RecordingPainter()
            lights.draw(painter: painter, now: num(c["now"]))
            return ["events": painter.events, "signs": hubs.map { geom(lights.geometry($0.building)) }]
        }

        // ---- HubsModule on the LiveState fixture --------------------------------------------------------------------------
        // The module as S8 will run it: a LiveState from the S4 fixtures, `update` each step with the page's clock. What it hands to the
        // lights and to hubHeights is compared with live.js (s4-state-parity.mjs does that for the list); here the heights it reaches
        // and the sign anchors the HUD reads (`signAnchor`, the growth path) are compared with the page's growth and hubs.js.
        if let m = input["module"] as? [String: Any] {
            func decode<T: Decodable>(_ v: Any) throws -> T { try JSONDecoder().decode(T.self, from: JSONSerialization.data(withJSONObject: v)) }
            let data = try LiveStatic.load(gl: URL(fileURLWithPath: m["gl"] as! String))
            let live = LiveState(src: m["src"] as! String, data: data)
            var perf = 0.0
            live.wall = { 1_800_000_000_000 }
            live.perf = { perf }
            let vp = pair(m["viewport"])
            try live.prepare(baseState: [Float](repeating: 0, count: 1 << 21), width: vp[0], height: vp[1])
            live.applyCity(try decode(m["city"]!) as CityData)
            live.applyState(try decode(m["state"]!) as State)
            live.initialize(history: [])
            let module = HubsModule(live: live, sim: sim)
            let t0 = num(m["t0"]), dt = num(m["dtMs"])
            for n in 0..<int(m["steps"]) { perf = t0 + Double(n) * dt; module.update(now: perf, dt: dt / 1000) }
            let list = HubsModule.listing(live)
            func anchor(_ a: SIMD3<Double>?) -> Any { a.map { [$0.x, $0.y, $0.z] } ?? NSNull() }
            out["module"] = [
                "set": list.lights.map { ["building": $0.building, "colour": $0.colour, "questions": $0.questions] as [String: Any] },
                "heights": list.heights.map { ["building": $0.building, "ctx": $0.ctx, "open": $0.open] as [String: Any] },
                "lights": module.lights.hubs.map { ["building": $0.building, "colour": $0.colour, "questions": $0.questions] as [String: Any] },
                "factors": module.heights.factors.sorted { $0.key < $1.key }.map { [Double($0.key), $0.value] },
                "anchors": list.lights.map { anchor(live.signAnchor(building: $0.building)) },
                "sceneAnchors": list.lights.map { l in anchor(data.buildings.first { $0.id == l.building }?.sign) },
            ] as [String: Any]
        }

        let data = try JSONSerialization.data(withJSONObject: out)
        try data.write(to: URL(fileURLWithPath: args[3]))
    }
}
