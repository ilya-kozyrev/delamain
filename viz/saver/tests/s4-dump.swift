// S4 parity, the Swift side: runs LiveState over the scenario s4-state-parity.mjs resolved and writes the same snapshot
// the JS side takes. Built into the saver's module by s4-state-parity.mjs.
// Usage: s4-dump <input.json> <output.json>; S4_PERTURB=state|heat|windows|camera|alerts|project changes one input to prove the check fails.
import Foundation

final class Recorder: LineDispatcher {
    weak var live: LiveState?
    var calls: [[Any]] = []
    func dispatch(_ line: Event, now: Double, replayed: Bool) {
        guard let a = live?.lastDispatch else { return }
        calls.append([a.district, a.role ?? NSNull(), a.cabKey ?? NSNull()])
    }
}

final class Clock { var perf = 0.0, wall = 0.0 }

@main
struct S4Dump {
    static func main() throws {
        let args = CommandLine.arguments
        guard args.count >= 3 else { print("usage: s4-dump <input.json> <output.json>"); exit(2) }
        var raw = try JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: args[1]))) as! [String: Any]
        func decode<T: Decodable>(_ v: Any) throws -> T { try JSONDecoder().decode(T.self, from: JSONSerialization.data(withJSONObject: v)) }
        let perturb = ProcessInfo.processInfo.environment["S4_PERTURB"] ?? ""

        // ---- one perturbed input per check (section "Technical verification" of the S4 brief) ----------------------------
        var viewport = raw["viewport"] as! [Double]
        var base = (raw["baseState"] as! [NSNumber]).map { $0.floatValue }
        switch perturb {
        case "camera": viewport[1] += 0.001                                       // a viewport a thousandth of a point taller
        case "alerts":                                                            // the first QUESTION misspelt: no alert
            var ev = raw["events"] as! [[String: Any]], line = ev[0]["line"] as! [String: Any]
            line["text"] = (line["text"] as! String).replacingOccurrences(of: "QUESTION", with: "QUESTIONS"); ev[0]["line"] = line; raw["events"] = ev
        case "project":                                                           // the alpha backlog project's tag prefix
            var city = raw["city"] as! [String: Any], projects = city["projects"] as! [[String: Any]]
            if let i = projects.firstIndex(where: { ($0["id"] as? String) == "/fixture/backlog-alpha" }) { projects[i]["tagPrefixes"] = ["alpha_"] }
            city["projects"] = projects; raw["city"] = city
        case "windows": base[0] += 0.01                                           // one static window's red channel
        case "state":                                                             // one worker's role renamed
            var st = raw["state0"] as! [String: Any], stages = st["stages"] as! [[String: Any]], w = stages[0]["workers"] as! [[String: Any]]
            w[0]["role"] = (w[0]["role"] as! String) + "-renamed"; stages[0]["workers"] = w; st["stages"] = stages; raw["state0"] = st
        case "heat":                                                              // the first history line one second later
            var h = raw["history"] as! [String: Any], lines = h["lines"] as! [[String: Any]]
            let at = jsDateParse(lines[0]["at"] as! String)! + 1000
            lines[0]["at"] = ISO8601DateFormatter().string(from: Date(timeIntervalSince1970: at / 1000)); h["lines"] = lines; raw["history"] = h
        case "": break
        default: print("unknown S4_PERTURB \(perturb)"); exit(2)
        }

        let data = try LiveStatic.load(gl: URL(fileURLWithPath: raw["gl"] as! String))
        let clock = Clock()
        clock.wall = (raw["wallStart"] as! NSNumber).doubleValue
        let live = LiveState(src: raw["src"] as! String, data: data)
        live.wall = { clock.wall }
        live.perf = { clock.perf }
        let recorder = Recorder()
        recorder.live = live
        live.dispatcher = recorder

        try live.prepare(baseState: base, width: viewport[0], height: viewport[1])
        live.applyCity(try decode(raw["city"]!) as CityData)
        live.applyState(try decode(raw["state0"]!) as State)
        live.initialize(history: (try decode(raw["history"]!) as History).lines ?? [])

        let probes = [("codex-backlog-20261023", ""), ("codex-backlog-20261023", "alpha-scan"), ("codex-backlog-20261023", "beta-fix"),
                      ("codex-backlog-20261023", "gamma"), ("fixture-1", "alpha-scan"), ("nowhere", "")]
        func num(_ v: Double) -> Any { v.isFinite ? v : "\(v)" }
        func pad(_ p: LivePad) -> [String: Any] { ["p": [p.p.x, p.p.y], "g": [p.g.x, p.g.y], "d": p.district, "k": p.kind, "h": p.height] }
        func snap(_ f: Int) -> [String: Any] {
            let n = live.counts()
            return [
                "frame": f, "rand": live.randCalls,
                "stages": live.stages.map { ["name": $0.name, "open": $0.open.map { $0 as Any } ?? NSNull(), "repo": $0.repo, "gone": $0.gone, "workers": $0.workers.map { $0.role }] },
                "hubs": live.towers.map { t -> [String: Any] in
                    ["key": t.key, "stage": t.stage, "open": t.open.map { $0 as Any } ?? NSNull(), "title": t.title, "ctx": t.ctx, "questions": t.questions,
                     "project": t.lot != nil ? t.project ?? NSNull() as Any : NSNull(), "district": t.lot != nil ? t.district ?? NSNull() as Any : NSNull(),
                     "building": t.lot?.building ?? NSNull() as Any,
                     "lot": t.lot.map { ["x": $0.x, "y": $0.y, "lift": $0.lift, "pad": pad($0.pad)] as [String: Any] } ?? NSNull() as Any] },
                "hubDraw": { () -> [String: Any] in   // S6: what live.js draw() hands to hubs.set and hubHeights (HubsModule.listing)
                    let l = HubsModule.listing(live)
                    return ["set": l.lights.map { ["building": $0.building, "colour": $0.colour, "questions": $0.questions] as [String: Any] },
                            "heights": l.heights.map { ["building": $0.building, "ctx": $0.ctx, "open": $0.open] as [String: Any] }]
                }(),
                "cabs": live.cabMap.map { ["key": $0.key, "role": $0.role, "engine": $0.engine, "model": $0.model ?? NSNull() as Any,
                                           "working": $0.working.map { $0 as Any } ?? NSNull(), "leaving": $0.leaving, "x": num($0.x), "y": num($0.y)] },
                "heat": Dictionary(uniqueKeysWithValues: LiveState.districtIDs.map { ($0, live.model.heat($0)) }),
                "hubHeat": Dictionary(uniqueKeysWithValues: live.hubHeat.map { ($0.key, [$0.value.h, $0.value.at]) }),
                "alerts": live.book.ordered.map { e in ["src": e.src, "stage": e.stage, "d": e.d, "t0": e.t0,
                                                        "items": e.items.map { ["role": $0.role, "kind": $0.kind, "text": $0.text, "at": $0.at] }] },
                "counts": ["stages": n.stages, "workers": n.workers, "busy": n.busy],
                "projects": probes.map { live.project(machine: live.src, stage: $0.0, tag: $0.1)?.id ?? NSNull() as Any },
                "dispatches": recorder.calls,
                "celebrations": live.celebrations.map { $0.id }, "atLoad": live.celebratedAtLoad.sorted(),
                "view": { let v = live.cameraView(); return ["z": v.z, "x": v.x, "y": v.y] }(),
                "K": live.camera.K, "base": [live.camera.baseX, live.camera.baseY],
                "pulses": live.windows?.pulses.count ?? 0,
                "windows": (live.windows?.state ?? []).map { Double($0) },
            ]
        }

        let events = raw["events"] as! [[String: Any]]
        var frames: [[String: Any]] = [snap(-1)], cams: [[Double]] = []
        recorder.calls.removeAll()
        let total = (raw["frames"] as! NSNumber).intValue, every = (raw["checkEvery"] as! NSNumber).intValue
        let wallStart = clock.wall, dt = 1.0 / 60
        for f in 0..<total {
            clock.perf = Double(f) * 1000 / 60; clock.wall = wallStart + clock.perf
            for e in events where (e["frame"] as! NSNumber).intValue == f {
                if let l = e["line"] { live.event(try decode(l) as Event) }
                else if let s = e["state"] { live.applyState(try decode(s) as State) }
                else if let c = e["cascade"] as? [NSNumber] {
                    live.cascade(district: c[0].intValue, now: clock.perf, x: c[1].doubleValue, y: c[2].doubleValue, radius: c[3].doubleValue, count: c[4].intValue)
                } else if let c = e["camera"] as? [String: Any] {   // a hand gesture, as viz.html zoom/panBy: move, then clampCam()
                    if let z = c["z"] as? NSNumber { live.camera.z = z.doubleValue }
                    live.camera.x += (c["dx"] as? NSNumber)?.doubleValue ?? 0
                    live.camera.y += (c["dy"] as? NSNumber)?.doubleValue ?? 0
                    live.clampCamera(sync: true)
                }
            }
            live.step(now: clock.perf, dt: dt)
            let c = live.camera
            cams.append([c.x, c.y, c.z, c.tx, c.ty, c.tz, c.until])
            if f % every == 0 || f == total - 1 { frames.append(snap(f)); recorder.calls.removeAll() }
        }
        let out: [String: Any] = ["frames": frames, "cams": cams]
        try JSONSerialization.data(withJSONObject: out).write(to: URL(fileURLWithPath: args[2]))
    }
}
