// S5 parity, the Swift side (built into the saver's module by s5-sim-parity.mjs).
//   s5-dump func <input.json> <output.json>   flight / lighting / landing / V8 sort on the random inputs the JS side drew
//   s5-dump sim  <input.json> <output.json>   the fixture scenario: LiveState (S4) + Aquarium, 1/60 s steps, a recording painter
// S5_PERTURB=<name> changes one input to prove the checks fail (see s5-sim-parity.mjs).
import Foundation

func num(_ v: Double) -> Any {
    if v.isNaN { return "NaN" }
    if v.isInfinite { return v > 0 ? "Inf" : "-Inf" }
    return v
}
func pts(_ p: [SIMD2<Double>]) -> [Any] { p.flatMap { v -> [Any] in [num(v.x), num(v.y)] } }

/// The painter's call stream, as s5-sim-parity.mjs records painter.js calls: name and arguments, styles as numbers.
final class RecordingPainter: PainterExtras {
    var log: [[Any]]? = nil
    private func rec(_ a: Any...) { log?.append(a) }
    static func style(_ s: PaintStyle) -> [Any] {
        switch s {
        case .rgba(let c): return [num(c.r * 255), num(c.g * 255), num(c.b * 255), num(c.a)]
        case .css(let t): return ["css", t]
        case .gradient(let q): return ["grad", q.kind.rawValue] + q.stops.flatMap { [num($0.t)] + style($0.colour) }
        }
    }
    var depth = 0.0 { didSet { rec("depth", num(depth)) } }
    var fillStyle: PaintStyle = .css("#000") { didSet { log?.append(["fillStyle"] + Self.style(fillStyle)) } }
    var strokeStyle: PaintStyle = .css("#000") { didSet { log?.append(["strokeStyle"] + Self.style(strokeStyle)) } }
    var lineWidth = 1.0 { didSet { rec("lineWidth", num(lineWidth)) } }
    var globalAlpha = 1.0 { didSet { rec("alpha", num(globalAlpha)) } }
    var globalCompositeOperation: PaintComposite = .sourceOver { didSet { rec("gco", globalCompositeOperation == .lighter ? "lighter" : "source-over") } }
    var vertices: Int { 0 }
    var soft = PainterStream(), sharp = PainterStream()
    func reset() { rec("reset") }
    func save() { rec("save") }
    func restore() { rec("restore") }
    func translate(_ x: Double, _ y: Double) { rec("translate", num(x), num(y)) }
    func scale(_ x: Double, _ y: Double) { rec("scale", num(x), num(y)) }
    func rotate(_ a: Double) { rec("rotate", num(a)) }
    func beginPath() { rec("beginPath") }
    func moveTo(_ x: Double, _ y: Double) { rec("moveTo", num(x), num(y)) }
    func lineTo(_ x: Double, _ y: Double) { rec("lineTo", num(x), num(y)) }
    func closePath() { rec("closePath") }
    func arc(_ x: Double, _ y: Double, _ r: Double, _ a: Double, _ b: Double) { rec("arc", num(x), num(y), num(r), num(a), num(b)) }
    func ellipse(_ x: Double, _ y: Double, _ rx: Double, _ ry: Double, _ rot: Double, _ a: Double, _ b: Double) {
        rec("ellipse", num(x), num(y), num(rx), num(ry), num(rot), num(a), num(b))
    }
    func fill() { rec("fill") }
    func stroke() { rec("stroke", NSNull()) }
    func stroke(mode: Int) { rec("stroke", mode) }
    func fillRect(_ x: Double, _ y: Double, _ w: Double, _ h: Double) { rec("fillRect", num(x), num(y), num(w), num(h)) }
    func ribbon(_ points: [SIMD2<Double>], _ colour: PaintStyle, _ widths: [Double], _ alphas: [Double], mode: Int) {
        rec("ribbon", pts(points), Self.style(colour), widths.map(num), alphas.map(num), mode)
    }
    func trail(_ points: [SIMD2<Double>], _ colour: PaintStyle, _ width: Double) { rec("trail", pts(points), Self.style(colour), num(width)) }
    func uplight(_ points: [SIMD2<Double>], _ colour: SIMD3<Double>, _ gain: Double, _ gains: [Double]?) {
        rec("uplight", pts(points), [num(colour.x), num(colour.y), num(colour.z)], num(gain), gains.map { $0.map(num) as Any } ?? NSNull())
    }
    private var matrix = [1.0, 0, 0, 1, 0, 0]
    func createRadialGradient(_ x0: Double, _ y0: Double, _ r0: Double, _ x1: Double, _ y1: Double, _ r1: Double) -> PaintGradient {
        rec("radial", num(x0), num(y0), num(r0), num(x1), num(y1), num(r1))
        return PaintGradient(kind: .radial, x: x0, y: y0, r: r1, x1: x1, y1: y1, matrix: matrix)
    }
    func createLinearGradient(_ x0: Double, _ y0: Double, _ x1: Double, _ y1: Double) -> PaintGradient {
        rec("linear", num(x0), num(y0), num(x1), num(y1))
        return PaintGradient(kind: .linear, x: x0, y: y0, r: 0, x1: x1, y1: y1, matrix: matrix)
    }
    func drawImage(_ image: PaintImage, _ x: Double, _ y: Double, _ w: Double, _ h: Double) { rec("drawImage", image.name, num(x), num(y), num(w), num(h)) }
    func drawImageOutline(_ image: PaintImage, _ x: Double, _ y: Double, _ w: Double, _ h: Double, _ colour: PaintStyle) {
        log?.append(["outline", image.name, num(x), num(y), num(w), num(h)] + Self.style(colour))
    }
    func preload(_ image: PaintImage) {}
}

final class Clock { var perf = 0.0, wall = 0.0 }

@main
struct S5Dump {
    static func json(_ path: String) throws -> [String: Any] { try JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: path))) as! [String: Any] }
    static func write(_ o: Any, _ path: String) throws { try JSONSerialization.data(withJSONObject: o).write(to: URL(fileURLWithPath: path)) }
    static func p2(_ v: Any?) -> SIMD2<Double> { let a = v as! [NSNumber]; return SIMD2(a[0].doubleValue, a[1].doubleValue) }
    static func d(_ v: Any?) -> Double { (v as? NSNumber)?.doubleValue ?? .nan }

    static func main() throws {
        let args = CommandLine.arguments
        guard args.count >= 4 else { print("usage: s5-dump func|sim <input.json> <output.json>"); exit(2) }
        let perturb = ProcessInfo.processInfo.environment["S5_PERTURB"] ?? ""
        if args[1] == "func" { try functions(args[2], args[3], perturb) } else { try scenario(args[2], args[3], perturb) }
    }

    // ---- pure functions --------------------------------------------------------------------------------------------------
    static func route(_ r: FlightRoute) -> [String: Any] {
        ["points": r.points.map { [num($0.x), num($0.y)] }, "samples": r.samples.flatMap { [num($0.t), num($0.s)] }, "length": num(r.length),
         "altitude": num(r.altitude), "cost": num(r.cost), "from": num(r.from), "to": num(r.to), "climb": num(r.climb), "approach": num(r.approach),
         "duration": num(r.duration), "initialVelocity": num(r.initialVelocity)]
    }
    static func functions(_ inPath: String, _ outPath: String, _ perturb: String) throws {
        let I = try json(inPath)
        let sim = try JSONDecoder().decode(SimData.self, from: Data(contentsOf: URL(fileURLWithPath: I["sim"] as! String)))
        let planner = FlightPlanner(buildings: sim.buildings), walls = ArrivalWalls(buildings: sim.buildings)
        var out: [String: Any] = [:]
        out["plan"] = (I["plan"] as! [[String: Any]]).map { c -> [String: Any] in
            let r = planner.plan(p2(c["from"]), p2(c["to"]), height: d(c["height"]) + (perturb == "plan" ? 1e-6 : 0), targetHeight: d(c["targetHeight"]), speed: d(c["speed"]),
                                 heading: c["heading"] is NSNull ? nil : d(c["heading"]), initialSpeed: d(c["initialSpeed"]))
            let samples = (c["progress"] as! [NSNumber]).map { u -> [Any] in let s = Flight.sample(r, u.doubleValue); return [num(s.x), num(s.y), num(s.z), num(s.heading)] }
            return ["route": route(r), "sample": samples]
        }
        out["ceiling"] = (I["ceiling"] as! [[Any]]).map { c in num(planner.ceiling(p2(c[0]), clearance: c[1] is NSNull ? nil : d(c[1]))) }
        out["canLand"] = (I["canLand"] as! [[Any]]).map { c in planner.canLand(p2(c[0]), d(c[1])) }
        out["settle"] = (I["settle"] as! [NSNumber]).map { num(Flight.settle($0.doubleValue)) }
        out["traffic"] = (I["traffic"] as! [[String: Any]]).map { c -> [Any] in
            var v = (c["values"] as! [NSNumber]).map { $0.floatValue }
            Lighting.updateRoadTraffic(&v, (c["counts"] as! [NSNumber]).map { $0.intValue }, (c["lengths"] as! [NSNumber]).map { $0.doubleValue }, d(c["dt"]))
            return v.map { num(Double($0)) }
        }
        out["walls"] = (I["walls"] as! [NSNumber]).map { id -> [Any] in
            walls(sim.buildings[id.intValue]).map { [pts($0.points), num($0.layer), $0.gains.map(num), $0.buildingId] as [Any] }
        }
        func beams(_ list: [[String: Any]]) -> [ArrivalBeam] {
            list.map { b in
                let id = b["building"] as? NSNumber
                return ArrivalBeam(walls: (b["walls"] as! [[String: Any]]).map { ArrivalFace(points: [], layer: 0, gains: ($0["gains"] as! [NSNumber]).map { $0.doubleValue }, buildingId: ($0["buildingId"] as! NSNumber).intValue) },
                                   x: 0, top: 0, bot: 0, building: id.map { sim.buildings[$0.intValue] }, col: .zero, t: d(b["t"]),
                                   strength: b["strength"] is NSNull ? nil : d(b["strength"]), rise: b["rise"] is NSNull ? nil : d(b["rise"]), pulse: b["pulse"] as! Bool)
            }
        }
        out["arrival"] = (I["arrival"] as! [[String: Any]]).map { c -> [String: Any] in
            let list = beams(c["beams"] as! [[String: Any]])
            var frames: [Any] = []
            for now in c["now"] as! [NSNumber] {
                let m = Lighting.arrivalFrame(list, now.doubleValue + (perturb == "arrival" ? 1 : 0))
                frames.append(["scales": m.keys.sorted().map { [$0, num(m[$0]!)] as [Any] },
                               "beams": list.map { [num($0.gain), num($0.pulseU), num($0.wall), num($0.pulseLight)] }])
            }
            return ["frames": frames]
        }
        out["landing"] = (I["landing"] as! [[String: Any]]).map { c -> [Any] in
            var list: [LandingFX] = []
            var steps: [Any] = []
            for op in c["ops"] as! [[String: Any]] {
                let now = d(op["now"])
                if let kind = op["admit"] as? String {
                    let e = LandingFX(x: 0, y: 0, depth: 0, col: .zero, t: now, scale: Landing.scale(kind), kind: kind, calm: false, sp: [], crate: nil)
                    list = Landing.admit(list, e, now)
                }
                let k = Landing.frame(list, now)
                steps.append([num(k), list.map { [num($0.t), $0.kind, $0.fade.map(num) ?? NSNull(), num($0.env), num($0.k), num(Landing.envelope($0, now + 37))] as [Any] }])
            }
            return steps
        }
        // bit patterns both ways (hex of the IEEE double): Foundation's JSON parser can round a long decimal by an ulp
        func dn(_ v: Any) -> Double { Double(bitPattern: UInt64(v as! String, radix: 16)!) }
        func hex(_ v: Double) -> String { let h = String(v.bitPattern, radix: 16); return String(repeating: "0", count: 16 - h.count) + h }
        out["atan2"] = (I["atan2"] as! [[Any]]).map { c in hex(jsAtan2(dn(c[0]), dn(c[1]))) }
        out["patrol"] = (I["patrol"] as! [[String: Any]]).map { c -> Int in
            let L = (c["L"] as! [Any]).map(p2), H = (c["H"] as! [[Any]]).map { (g: p2($0[0]), t: d($0[1])) }, r = d(c["r"])
            return Aquarium.patrolPick(L, p2(c["m"]), H, d(c["now"]), { r })
        }
        out["sort"] = (I["sort"] as! [[NSNumber]]).map { c -> [Any] in
            let rng = Mulberry(c[0].uint32Value)
            var calls = 0, a = Array(0..<c[1].intValue)
            v8Sort(&a) { _, _ in calls += 1; return rng() - 0.5 }
            return [a, calls]
        }
        try write(out, outPath)
    }

    // ---- the fixture scenario ----------------------------------------------------------------------------------------------
    static func scenario(_ inPath: String, _ outPath: String, _ perturb: String) throws {
        var raw = try json(inPath)
        func decode<T: Decodable>(_ v: Any) throws -> T { try JSONDecoder().decode(T.self, from: JSONSerialization.data(withJSONObject: v)) }
        var events = raw["events"] as! [[String: Any]]
        switch perturb {
        case "line":    // the first journal line after the S4 part one frame later
            if let i = events.firstIndex(where: { $0["line"] != nil && ($0["frame"] as! NSNumber).intValue >= 1000 }) { events[i]["frame"] = (frameOf(events[i]) + 1) as NSNumber }
        case "sign", "": break   // sign: the alert icon a point larger on the signed hubs (below)
        default: print("unknown S5_PERTURB \(perturb)"); exit(2)
        }
        raw["events"] = events
        let viewport = raw["viewport"] as! [Double]
        let base = (raw["baseState"] as! [NSNumber]).map { $0.floatValue }
        let data = try LiveStatic.load(gl: URL(fileURLWithPath: raw["gl"] as! String))
        let sim = try JSONDecoder().decode(SimData.self, from: Data(contentsOf: URL(fileURLWithPath: raw["sim"] as! String)))
        let clock = Clock()
        clock.wall = d(raw["wallStart"])
        let live = LiveState(src: raw["src"] as! String, data: data, reduceMotion: (raw["reduceMotion"] as? Bool) ?? false)
        live.wall = { clock.wall }
        live.perf = { clock.perf }
        var aq: Aquarium!
        try live.prepare(baseState: base, width: viewport[0], height: viewport[1], aquarium: { aq = Aquarium(live: live, sim: sim) })
        live.dispatcher = aq
        aq.recordLandings = true
        live.applyCity(try decode(raw["city"]!) as CityData)
        live.applyState(try decode(raw["state0"]!) as State)
        live.initialize(history: (try decode(raw["history"]!) as History).lines ?? [])

        let painter = RecordingPainter()
        var ids: [Int: Int] = [:]   // by serial: a freed flyer's address can come back as a new flyer
        func id(_ f: AqFlyer) -> Int { if let i = ids[f.serial] { return i }; ids[f.serial] = ids.count; return ids.count - 1 }
        let lpIndex = Dictionary(uniqueKeysWithValues: aq.LP.enumerated().map { (ObjectIdentifier($0.element), $0.offset) })
        func slot(_ s: AqPad?) -> Any {
            guard let s else { return NSNull() }
            if let par = s.par, let i = lpIndex[ObjectIdentifier(par)] { return [i, s.part] }
            return "other"
        }
        let total = (raw["frames"] as! NSNumber).intValue, every = (raw["checkEvery"] as! NSNumber).intValue
        let offsets = Set((raw["checkOffsets"] as? [NSNumber])?.map { $0.intValue } ?? [0])
        let wallStart = clock.wall, dt = 1.0 / 60
        var frames: [Any] = [], streams: [Any] = []
        for f in 0..<total {
            clock.perf = Double(f) * 1000 / 60; clock.wall = wallStart + clock.perf
            for e in events where frameOf(e) == f {
                if let l = e["line"] { live.event(try decode(l) as Event) }
                else if let s = e["state"] { live.applyState(try decode(s) as State) }
                else if let c = e["city"] { live.applyCity(try decode(c) as CityData) }   // a new /city mid-run
                else if let c = e["cascade"] as? [NSNumber] {
                    live.cascade(district: c[0].intValue, now: clock.perf, x: c[1].doubleValue, y: c[2].doubleValue, radius: c[3].doubleValue, count: c[4].intValue)
                } else if let c = e["camera"] as? [String: Any] {
                    if let z = c["z"] as? NSNumber { live.camera.z = z.doubleValue }
                    live.camera.x += (c["dx"] as? NSNumber)?.doubleValue ?? 0
                    live.camera.y += (c["dy"] as? NSNumber)?.doubleValue ?? 0
                    live.clampCamera(sync: true)
                }
            }
            live.beginStep(now: clock.perf, dt: dt)
            aq.update(now: clock.perf, dt: dt)
            live.sweepLanded()
            // the hub signs (S4 HUD sets t.sign): the same synthetic rule on both sides, every other placed hub
            let v = live.cameraView(), px = max(viewport[0] / 1800, viewport[1] / 780) * v.z
            for (i, t) in live.towers.enumerated() {
                guard let lot = t.lot, i % 2 == 0 else { t.sign = nil; continue }
                t.sign = ((lot.pad.p.x - v.x) * px, (lot.pad.p.y - 40 - v.y) * px, 40 + 4 * Double(i % 3) + (perturb == "sign" ? 1 : 0))
            }
            let check = offsets.contains(f % every)
            painter.log = check ? [] : nil
            aq.draw(now: clock.perf, painter: painter)
            frames.append(["rand": live.randCalls, "overflow": live.overflow, "queue": aq.queue.count,
                           "fl": aq.fl.map { [id($0), $0.state, num($0.x), num($0.y), num($0.z), $0.cargo, slot($0.slot)] as [Any] }])
            if check { streams.append(["frame": f, "calls": painter.log!, "traffic": aq.traffic.map { num(Double($0)) }]) }
        }
        try write(["frames": frames, "streams": streams, "landings": aq.landingLog.map { [$0.kind, num($0.t), num($0.x), num($0.y)] as [Any] },
                   "longRandomSorts": aq.longRandomSorts], outPath)
    }
}

func frameOf(_ e: [String: Any]) -> Int { (e["frame"] as! NSNumber).intValue }
