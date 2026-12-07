// s7-dump: the Swift side of tests/s7-parity.mjs. Reads the baked resources (sim.json, city.bin) and the harness's input,
// runs the same pure-function cases and the same scenario through Celebrations.swift and DistrictWork.swift with a
// recording painter, and writes the same JSON shape the harness builds from the page's modules.
// Build: swiftc ... saver/*.swift saver/metal/*.swift saver/tests/s7-dump.swift -o s7-dump (see s7-offscreen.sh)
// Usage: s7-dump <resources> <input.json> <output.json>
import Foundation

// ---- JSON out: numbers as %.17g, NaN as null, as JSON.stringify writes them ---------------------------------------------
indirect enum J {
    case n(Double), s(String), a([J]), o([(String, J)]), null
    func write(_ out: inout String) {
        switch self {
        case .n(let v): out += v.isFinite ? (v == v.rounded() && abs(v) < 1e15 ? String(Int64(v)) : String(format: "%.17g", v)) : "null"
        case .s(let v):
            out += "\""
            for u in v.unicodeScalars {
                switch u {
                case "\"": out += "\\\""
                case "\\": out += "\\\\"
                case _ where u.value < 0x20: out += String(format: "\\u%04x", u.value)
                default: out.unicodeScalars.append(u)
                }
            }
            out += "\""
        case .a(let v): out += "["; for (i, x) in v.enumerated() { if i > 0 { out += "," }; x.write(&out) }; out += "]"
        case .o(let v): out += "{"; for (i, (k, x)) in v.enumerated() { if i > 0 { out += "," }; J.s(k).write(&out); out += ":"; x.write(&out) }; out += "}"
        case .null: out += "null"
        }
    }
}
func nums(_ v: [Double]) -> J { .a(v.map { .n($0) }) }

// ---- the recording painter: the same flat call records as the harness's JS recorder ---------------------------------------
final class RecordingPainter: PainterAPI {
    private(set) var calls: [J] = []
    private var gradients: [ObjectIdentifier: [Double]] = [:]
    private func rec(_ name: String, _ rest: [J] = []) { calls.append(.a([.s(name)] + rest)) }
    private func style(_ s: PaintStyle) -> [J] {
        switch s {
        case .rgba(let c): return [.s("rgba"), .n(c.r), .n(c.g), .n(c.b), .n(c.a)]
        case .css(let c): return [.s("css"), .s(c)]
        case .gradient(let g):
            return [.s("grad"), .n(Double(g.kind.rawValue))] + (gradients[ObjectIdentifier(g)] ?? []).map { .n($0) }
                + [.n(Double(g.stops.count))] + g.stops.flatMap { [J.n($0.t)] + style($0.colour) }
        }
    }
    private func pts(_ p: [SIMD2<Double>]) -> [J] { [.n(Double(p.count))] + p.flatMap { [J.n($0.x), .n($0.y)] } }
    func take() -> [J] { defer { calls = []; gradients = [:] }; return calls }

    var depth: Double = -0.97 { didSet { rec("depth", [.n(depth)]) } }
    var fillStyle: PaintStyle = .css("#000") { didSet { rec("fillStyle", style(fillStyle)) } }
    var strokeStyle: PaintStyle = .css("#000") { didSet { rec("strokeStyle", style(strokeStyle)) } }
    var lineWidth: Double = 1 { didSet { rec("lineWidth", [.n(lineWidth)]) } }
    var globalAlpha: Double = 1 { didSet { rec("globalAlpha", [.n(globalAlpha)]) } }
    var globalCompositeOperation: PaintComposite = .sourceOver {
        didSet { rec("globalCompositeOperation", [.s(globalCompositeOperation == .lighter ? "lighter" : "source-over")]) }
    }
    var vertices: Int { 0 }
    var soft = PainterStream(), sharp = PainterStream()

    func reset() {}
    func save() { rec("save") }
    func restore() { rec("restore") }
    func translate(_ x: Double, _ y: Double) { rec("translate", [.n(x), .n(y)]) }
    func scale(_ x: Double, _ y: Double) { rec("scale", [.n(x), .n(y)]) }
    func rotate(_ a: Double) { rec("rotate", [.n(a)]) }
    func beginPath() { rec("beginPath") }
    func moveTo(_ x: Double, _ y: Double) { rec("moveTo", [.n(x), .n(y)]) }
    func lineTo(_ x: Double, _ y: Double) { rec("lineTo", [.n(x), .n(y)]) }
    func closePath() { rec("closePath") }
    func arc(_ x: Double, _ y: Double, _ r: Double, _ a: Double, _ b: Double) { rec("arc", [x, y, r, a, b].map { .n($0) }) }
    func ellipse(_ x: Double, _ y: Double, _ rx: Double, _ ry: Double, _ rot: Double, _ a: Double, _ b: Double) { rec("ellipse", [x, y, rx, ry, rot, a, b].map { .n($0) }) }
    func fill() { rec("fill") }
    func stroke() { rec("stroke") }
    func fillRect(_ x: Double, _ y: Double, _ w: Double, _ h: Double) { rec("fillRect", [x, y, w, h].map { .n($0) }) }
    func ribbon(_ points: [SIMD2<Double>], _ colour: PaintStyle, _ widths: [Double], _ alphas: [Double], mode: Int) {
        rec("ribbon", pts(points) + style(colour) + widths.map { .n($0) } + alphas.map { .n($0) } + [.n(Double(mode))])
    }
    func trail(_ points: [SIMD2<Double>], _ colour: PaintStyle, _ width: Double) { rec("trail", pts(points) + style(colour) + [.n(width)]) }
    func uplight(_ points: [SIMD2<Double>], _ colour: SIMD3<Double>, _ gain: Double, _ gains: [Double]?) {
        rec("uplight", pts(points) + [.n(colour.x), .n(colour.y), .n(colour.z), .n(gain), .s(gains == nil ? "null" : "gains")])
    }
    func createRadialGradient(_ x0: Double, _ y0: Double, _ r0: Double, _ x1: Double, _ y1: Double, _ r1: Double) -> PaintGradient {
        let g = PaintGradient(kind: .radial, x: x1, y: y1, r: r1, x1: x0, y1: y0, matrix: [1, 0, 0, 1, 0, 0])
        gradients[ObjectIdentifier(g)] = [x0, y0, r0, x1, y1, r1]
        return g
    }
    func createLinearGradient(_ x0: Double, _ y0: Double, _ x1: Double, _ y1: Double) -> PaintGradient {
        let g = PaintGradient(kind: .linear, x: x0, y: y0, r: 0, x1: x1, y1: y1, matrix: [1, 0, 0, 1, 0, 0])
        gradients[ObjectIdentifier(g)] = [x0, y0, x1, y1]
        return g
    }
    func drawImage(_ image: PaintImage, _ x: Double, _ y: Double, _ w: Double, _ h: Double) { rec("drawImage", [.s(image.name), .n(x), .n(y), .n(w), .n(h)]) }
    func preload(_ image: PaintImage) {}
}

// ---- input helpers ---------------------------------------------------------------------------------------------------------
func dbl(_ v: Any?) -> Double? { (v as? NSNumber)?.doubleValue }
func str(_ v: Any?) -> String { v as? String ?? "" }
func arr(_ v: Any?) -> [Any] { v as? [Any] ?? [] }
func obj(_ v: Any?) -> [String: Any] { v as? [String: Any] ?? [:] }

func project(_ p: [String: Any]) -> LiveProject {
    let m = p["mainPlot"] as? [String: Any]
    return LiveProject(id: str(p["id"]), stages: arr(p["stages"]).map(str), tagPrefixes: arr(p["tagPrefixes"]).map(str), zone: str(p["zone"]),
                       tower: Int(dbl(p["tower"]) ?? -1), mainPlot: m.map { LivePlot(id: Int(dbl($0["id"]) ?? -1), x: dbl($0["X"]) ?? 0, y: dbl($0["Y"]) ?? 0, height: dbl($0["h"]) ?? 0) },
                       colour: str(p["colour"]), plots: arr(p["plots"]).compactMap { dbl($0).map(Int.init) }, light: dbl(p["light"]) ?? 0,
                       closed: (p["closed"] as? Bool) ?? false, area: dbl(p["area"]) ?? 0)
}
func city(_ raw: [String: Any], closing: String? = nil) -> WorkCity {
    var projects = arr(raw["projects"]).map { project(obj($0)) }
    if let closing { for i in projects.indices where projects[i].id == closing { projects[i].closed = true } }
    let owners = arr(raw["plotOwners"]).map { o -> LivePlotOwner in
        let o = obj(o)
        return LivePlotOwner(id: Int(dbl(o["id"]) ?? -1), owner: str(o["owner"]), dark: (o["dark"] as? Bool) ?? false, level: Int(dbl(o["level"]) ?? 0),
                             reserved: (o["reserved"] as? Bool) ?? false)
    }
    return WorkCity(projects: projects, plotOwners: owners)
}

func sched(_ s: CelebrationMath.Scheduled) -> [J] {
    [.s(s.type), .n(s.launch), .n(s.burst), s.lean.map { .n($0) } ?? .null, s.rise.map { .n($0) } ?? .null, s.tint.map { .n(Double($0)) } ?? .null, .n(s.finale ? 1 : 0)]
}
func water(_ w: CelebrationShell.Water?) -> J { w.map { nums([$0.y, $0.span, $0.q]) } ?? .null }
func event(_ e: CelebrationEvent) -> J {
    .o([("id", .s(e.id)), ("kind", .s(e.kind)), ("colour", nums([e.colour.x, e.colour.y, e.colour.z])), ("anchor", nums([e.anchor.x, e.anchor.y])),
        ("ground", nums([e.ground.x, e.ground.y])), ("sky", .n(e.sky)), ("reach", .n(e.reach)), ("waveAt", .n(e.waveAt)), ("duration", .n(e.duration)),
        ("count", .n(Double(e.count))), ("windows", nums(e.windows.map(Double.init))), ("water", water(e.water)),
        ("buildings", nums(e.buildings.flatMap { [Double($0.b.id), $0.d, $0.main ? 1 : 0] })),
        ("shells", .a(e.shells.map { s in
            .a(sched(s.sched) + [.n(s.R), .n(s.from.x), .n(s.from.y), .n(s.at.x), .n(s.at.y), water(s.water), .n(Double(s.particles.count))]
               + s.particles.flatMap { p in [p.v.x, p.v.y, p.colour.x, p.colour.y, p.colour.z, p.life].map { J.n($0) } })
        }))])
}

@main
enum S7Dump {
    static func main() throws {
        let a = CommandLine.arguments
        guard a.count == 4 else { FileHandle.standardError.write("usage: s7-dump <resources> <input.json> <output.json>\n".data(using: .utf8)!); exit(2) }
        let res = URL(fileURLWithPath: a[1])
        let sim = try SimData.load(from: res)
        let base = try CityBin(url: res.appendingPathComponent("city.bin")).bytes("winState0", as: Float.self)
        let input = obj(try JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: a[2]))))
        let pure = obj(input["pure"]), rawCity = obj(input["city"]), sc = obj(input["scenario"])
        let ground0 = EffectsGround(sim: sim)
        let city0 = city(rawCity)

        // ---- pure functions
        var P: [(String, J)] = []
        P.append(("schedule", .a(arr(pure["schedule"]).map { c in
            let c = obj(c), seq = arr(c["seq"]).compactMap(dbl)
            var i = 0
            let out = CelebrationMath.schedule(str(c["kind"])) { defer { i += 1 }; return i < seq.count ? seq[i] : .nan }
            return .a([.n(Double(i))] + out.map { .a(sched($0)) })
        })))
        P.append(("passGain", nums(arr(pure["passGain"]).map { c in let c = arr(c); return CelebrationMath.passGain(str(c[0]), dbl(c[1])!, dbl(c[2])!, dbl(c[3])!) })))
        P.append(("durationOf", nums(arr(pure["durationOf"]).map { c in let c = arr(c); return CelebrationMath.durationOf(str(c[0]), dbl(c[1])!, dbl(c[2])!) })))
        P.append(("centralPlots", .a(arr(pure["centralPlots"]).map { c in
            let c = obj(c)
            return .a(CelebrationMath.centralPlots(str(c["kind"]), mainPlot: Int(dbl(c["mainPlot"])!), project: str(c["project"]), owners: city0.plotOwners,
                                                    groundOf: { ground0.plots[$0].map { SIMD2($0.ground[0], $0.ground[1]) } })
                .map { nums([Double($0.id), $0.d, $0.main ? 1 : 0]) })
        })))
        P.append(("levelOf", nums(arr(pure["levelOf"]).map { Double(DistrictWorkMath.levelOf(dbl($0))) })))
        let tables: [String: [Double]] = ["share": DistrictGlow.share, "road": DistrictGlow.road, "cover": DistrictGlow.cover, "core": DistrictGlow.core,
                                          "twinkles": DistrictGlow.twinkles, "speed": DistrictBlink.speed]
        P.append(("at", nums(arr(pure["at"]).map { c in let c = arr(c); return DistrictWorkMath.at(tables[str(c[0])]!, dbl(c[1])!) })))
        P.append(("pick", .a(arr(pure["pick"]).map { c in
            let c = arr(c)
            return nums(DistrictWorkMath.pick(str(c[0]), arr(c[1]).compactMap { dbl($0).map(Int.init) }, Int(dbl(c[2])!)).map(Double.init))
        })))
        P.append(("stream", .a(arr(pure["stream"]).map { c in
            let c = arr(c)
            return nums(DistrictWorkMath.stream(dbl(c[0])!, dbl(c[1])!, dbl(c[2])!, dbl(c[3])!).flatMap { [Double($0.i), $0.age] })
        })))
        P.append(("facadeWalls", .a(arr(pure["facadeWalls"]).map { w in
            let pts = arr(w).map { p -> SIMD2<Double> in let p = arr(p); return SIMD2(dbl(p[0])!, dbl(p[1])!) }
            return nums(DistrictWorkMath.facadeWindows(pts).flatMap { [$0.0.x, $0.0.y, $0.1.x, $0.1.y, $0.2.x, $0.2.y] })
        })))
        P.append(("displayColour", .a(arr(pure["displayColour"]).map { .s(FX.displayColour(str($0))) })))

        // ---- the scenario, per phase
        let steps = Int(dbl(sc["steps"])!), sampleEvery = Int(dbl(sc["sampleEvery"])!), drawEvery = Int(dbl(sc["drawEvery"])!)
        let wall0 = dbl(sc["wall0"])!, reloadStep = Int((dbl(sc["reloadAt"])! * 60 / 1000).rounded()), closing = sc["closeOnReload"] as? String
        let celebrationTimeline = arr(sc["celebrations"]).map { c -> (at: Double, items: [LiveCelebration]) in
            let c = obj(c)
            return (dbl(c["at"])!, arr(c["items"]).map { i in let i = obj(i); return LiveCelebration(id: str(i["id"]), kind: str(i["kind"]), project: str(i["project"]), ts: str(i["ts"])) })
        }
        let workTimeline = arr(sc["working"]).map { w -> (at: Double, ids: [String]) in let w = obj(w); return (dbl(w["at"])!, arr(w["ids"]).map(str)) }

        var phases: [J] = []
        for ph in arr(input["phases"]).map(obj) {
            let reduce = (ph["reduce"] as? Bool) ?? false, lift = dbl(ph["lift"]) ?? 0
            let ground = EffectsGround(sim: sim)
            ground.baseState = base
            var current = city(rawCity), wall = wall0
            var feedNow: [LiveCelebration] = [], working: [String] = []
            ground.snapshot = { current }
            if lift != 0 { ground.point = { id, p in SIMD2(p.x, p.y - Double(id % 5) * lift) } }
            let cel = Celebrations(ground: ground, feed: { [CelebrationSource(src: "fx", celebrations: feedNow, projects: current.projects)] },
                                   reduce: { reduce }, replaying: { false }, wall: { wall })
            let dw = DistrictWork(ground: ground, feed: { [(city: current, working: working)] }, reduce: { reduce })
            let painter = RecordingPainter()
            var events: [J] = [], samples: [J] = [], sets: [J] = [], draws: [J] = []
            var started = Set<String>()
            for step in 0...steps {
                let now = Double(step) * 1000 / 60
                wall = wall0 + now
                if step == reloadStep { current = city(rawCity, closing: closing) }
                feedNow = celebrationTimeline.filter { $0.at <= now }.flatMap { $0.items }
                working = workTimeline.last { $0.at <= now }?.ids ?? []
                ground.windowState = base
                let serial = ground.workSerial
                dw.update(now: now, dt: 1.0 / 60)
                if ground.workSerial != serial { sets.append(.o([("step", .n(Double(step))), ("inst", nums(ground.workInstances.map(Double.init)))])) }
                cel.update(now: now, dt: 1.0 / 60)
                for e in cel.events where !started.contains(e.id) { started.insert(e.id); events.append(event(e)) }
                if step % sampleEvery == 0 {
                    var diff: [Double] = [], ws: [Double] = []
                    for i in 0..<ground.windowState.count where ground.windowState[i] != base[i] || ground.windowState[i].isNaN { diff += [Double(i), Double(ground.windowState[i])] }
                    if ground.workCount > 0 { for (j, v) in ground.workStates.enumerated() where v != 0 { ws += [Double(j), Double(v)] } }
                    samples.append(.o([("step", .n(Double(step))), ("state", nums(diff)), ("work", nums(ws)), ("count", .n(Double(ground.workCount))),
                                       ("lit", .n(Double(dw.litWindows))), ("live", .n(Double(cel.events.count)))]))
                }
                if step % drawEvery == 0 {
                    _ = painter.take()
                    dw.draw(now: now, painter: painter)
                    cel.draw(now: now, painter: painter)
                    draws.append(.o([("step", .n(Double(step))), ("calls", .a(painter.take())), ("particles", .n(Double(cel.stats.particles))),
                                     ("budget", .n(Double(cel.events.reduce(0) { $0 + $1.count })))]))
                }
            }
            let st = cel.stats
            phases.append(.o([("name", .s(str(ph["name"]))), ("events", .a(events)), ("samples", .a(samples)), ("sets", .a(sets)), ("draws", .a(draws)),
                              ("stats", .o([("queued", .n(Double(st.queued))), ("started", .n(Double(st.started))), ("skipped", .n(Double(st.skipped))),
                                            ("maxLive", .n(Double(st.maxLive))), ("maxParticles", .n(Double(st.maxParticles)))]))]))
        }
        var out = ""
        J.o([("pure", .o(P)), ("phases", .a(phases)), ("baseState", nums(base.map(Double.init)))]).write(&out)
        try out.write(to: URL(fileURLWithPath: a[3]), atomically: true, encoding: .utf8)
    }
}
