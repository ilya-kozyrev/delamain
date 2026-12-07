// S4 HUD check without a window or a host: LiveState on the fixture, LiveHUD over the S1 test card through the S1 path
// (CityRuntime.makeHUD -> CityRenderer.draw -> hud.update inside the presenting transaction -> blit dump + overlay).
// Arguments: <viz dir> <dump dir>. Writes s4-hud-overview.png and s4-hud-focus.png; prints PASS/FAIL lines.
import AppKit
import Metal
import QuartzCore

var failures = 0
func check(_ name: String, _ ok: Bool, _ detail: @autoclosure () -> String = "") {
    print((ok ? "PASS " : "FAIL ") + name + (detail().isEmpty ? "" : "  [\(detail())]"))
    if !ok { failures += 1 }
}
func pump(until done: () -> Bool, seconds: Double = 20) -> Bool {
    let end = Date().addingTimeInterval(seconds)
    while !done() && Date() < end { RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.01)) }
    return done()
}

@main
struct S4HUD {
    static func main() throws {
        let args = CommandLine.arguments
        guard args.count >= 3 else { print("usage: s4-hud <viz dir> <dump dir>"); exit(2) }
        let viz = URL(fileURLWithPath: args[1]), out = args[2]
        let fixtures = viz.appendingPathComponent("saver/tests/fixtures")
        func fixture<T: Decodable>(_ name: String) throws -> T { try JSONDecoder().decode(T.self, from: Data(contentsOf: fixtures.appendingPathComponent(name))) }
        Strings.current = Strings.ru

        // ---- the live state on the recorded fixture, two journal lines later --------------------------------------------
        let data = try LiveStatic.load(gl: viz.appendingPathComponent("assets/gl"))
        var perf = 0.0
        let wall0 = jsDateParse("2026-11-27T16:12:30+03:00")!
        let live = LiveState(src: "http://fixture", data: data)
        live.perf = { perf }
        live.wall = { wall0 + perf }
        try live.prepare(baseState: [Float](repeating: 0, count: CityCounts.windows * 4), width: 1728, height: 1117)
        // a window state shorter than the scene (S2's winState0 out of step) is an error, not a trap
        do {
            try LiveState(src: "http://fixture", data: data).prepare(baseState: [Float](repeating: 0, count: 8), width: 1728, height: 1117)
            check("a short window state throws", false, "prepare accepted 8 floats")
        } catch { check("a short window state throws", "\(error)".contains("window state has 8 floats"), "\(error)") }
        live.applyCity(try fixture("city.json") as CityData)
        var state: State = try fixture("state.json")
        state.stages?[5].hub?.ctx = 175_000; state.stages?[5].questions = 2   // a hub with context and an owner question
        state.stages?[4].open = false                                          // a closed stage keeps a plain plate
        live.applyState(state)
        live.initialize(history: (try fixture("history.json") as History).lines ?? [])
        let iso = ISO8601DateFormatter()
        func line(_ stage: String, _ role: String, _ text: String, to: [[String]]? = nil) -> Event {
            Event(stage: stage, repo: nil, tag: role, text: text, at: iso.string(from: Date(timeIntervalSince1970: (wall0 + perf) / 1000)),
                  from: [stage, role], engine: "claude", to: to)
        }
        live.event(line("fixture-2", "sport", "QUESTION which skyline palette for the docks?", to: [["fixture-2", "hub"]]))
        live.event(line("fixture-3", "limo", "BLOCKED waiting for the deploy key"))

        // ---- the S1 path ------------------------------------------------------------------------------------------------------
        let rt = CityRuntime()
        var hud: LiveHUD?
        rt.makeHUD = { let h = LiveHUD(live: live); hud = h; return h }
        var ready = false, failure: String?
        rt.prepare(resources: viz.appendingPathComponent("saver/metal"), sabotage: false) { failure = $0; ready = true }
        _ = pump(until: { ready })
        guard failure == nil, let dev = rt.device, let queue = rt.queue, let probe = rt.probe else { check("runtime ready", false, failure ?? "timeout"); exit(1) }
        let renderer = CityRenderer(instance: 4, runtime: rt, device: dev, queue: queue, probe: probe, diagnostics: true, isPreview: false, scale: 2)
        renderer.resize(CGSize(width: 1728, height: 1117), scale: 2)
        rt.attach(renderer)
        renderer.note(visible: true, occlusion: "vis")
        var written: [String] = []
        renderer.onDumpWritten = { p, _, _ in written.append(p) }
        check("CityRuntime.makeHUD gives the renderer a LiveHUD", hud != nil)

        /// No two visible texts overlap and none is cut by the view's edge.
        func geometry(_ name: String) {
            guard let h = hud else { return }
            let frames = h.textFrames(), view = CGRect(x: 0, y: 0, width: 1728, height: 1117)
            var problems: [String] = []
            for f in frames where !view.insetBy(dx: -0.5, dy: -0.5).contains(f.frame) { problems.append("\(f.role) clipped \(f.frame.integral)") }
            for i in frames.indices { for j in frames.indices where j > i {
                let a = frames[i].frame.insetBy(dx: 0.5, dy: 0.5), b = frames[j].frame.insetBy(dx: 0.5, dy: 0.5)
                if a.intersects(b) { problems.append("\(frames[i].role) x \(frames[j].role)") }
            } }
            check("\(name): no two of \(frames.count) visible texts overlap, none is clipped by the view", problems.isEmpty, problems.joined(separator: "; "))
        }

        func run(frames: Int, dump: String?) {
            for i in 0..<frames {
                perf += 1000 / 30
                live.step(now: perf, dt: 1.0 / 30)
                let frame = rt.advance(to: rt.nowMs() + 34)
                frame.camera = live.cameraView()
                if i == frames - 1, let dump { renderer.requestDump(path: "\(out)/\(dump)") }
                renderer.draw(frame, wall: 1000)
                RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.002))
            }
        }
        // the overview: the camera came back from the two lines' focus
        run(frames: 300, dump: "s4-hud-overview.png")
        let overview = hud?.visibleTexts() ?? [:]
        geometry("overview")
        // the S1 dump renders the overlay when the GPU has finished, so the next line waits for it
        _ = pump(until: { written.count == 1 })
        let v0 = live.cameraView()
        for t in live.towers {
            let sign = t.lot?.building.flatMap { b in live.data.buildings.first { $0.id == b }?.sign }
            print("INFO hub \(t.stage): placed \(t.lot != nil) open-project \(live.hubProject(t) != nil) building \(t.lot?.building ?? -1) anchor " +
                  (sign.map { String(format: "%.0f,%.0f", ($0.x - v0.x) * max(1728 / 1800, 1117 / 780.0) * v0.z, ($0.y - $0.z * 0.45 - v0.y) * max(1728 / 1800, 1117 / 780.0) * v0.z) } ?? "none"))
        }
        // live.js hubSign: an alerted hub on the screen reserves its icon's place above the plate and records t.sign
        // (x, top, icon = max(40, 52 k)); a hub without an alert, or without a place on the screen, has none
        let k0 = max(1728 / 1800, 1117 / 780.0) * v0.z, icon0 = max(40, 52 * k0)
        var signs: [String] = [], wrong: [String] = []
        for t in live.towers where live.hubProject(t) != nil {
            let alerted = live.alerted(t), on = (overview["plates"] ?? []).contains(t.label)
            signs.append("\(t.label):\(alerted ? "alert" : "-"):\(t.sign.map { String(format: "icon %.3f", $0.icon) } ?? "nil")")
            if alerted && on { if t.sign == nil || abs(t.sign!.icon - icon0) > 1e-9 { wrong.append(t.label) } }
            else if t.sign != nil { wrong.append(t.label) }
        }
        check("alert slot: alerted hubs on the screen carry t.sign with icon max(40, 52k), the others none",
              // the scene's two lines: fixture-3 BLOCKED (its sign on the screen), fixture-2 QUESTION (its anchor off the screen)
              wrong.isEmpty && live.towers.contains { $0.label == "fixture-3" && live.alerted($0) && $0.sign != nil }
                && live.towers.contains { $0.label == "fixture-2" && live.alerted($0) && $0.sign == nil }
                && live.towers.contains { $0.label == "fixture-1" && !live.alerted($0) && $0.sign == nil },
              "icon \(String(format: "%.3f", icon0)); alerts \(live.alerts.map { $0.stage + "/" + ($0.items.map { $0.kind }.joined(separator: "+")) }); wrong \(wrong); " + signs.joined(separator: ", "))
        // a line on fixture-6 flies the camera to its hub
        live.event(line("fixture-6", "hub", "@limo approved, go ahead", to: [["fixture-6", "limo"]]))
        run(frames: 75, dump: "s4-hud-focus.png")
        let focus = hud?.visibleTexts() ?? [:]
        geometry("focus")
        _ = pump(until: { written.count == 2 })
        check("both dumps written", written.count == 2, written.joined(separator: ", "))

        // ---- every listed text is on screen ----------------------------------------------------------------------------------
        let all = overview.values.flatMap { $0 }.joined(separator: "\n")
        print("INFO overview texts: \(overview.mapValues { $0.map { $0.replacingOccurrences(of: "\n", with: " | ") } })")
        check("brand DELAMAIN", overview["brand"] == ["DELAMAIN"])
        check("machine line: name and counts", overview["sub"]?.first?.contains("MacBook-Pro") == true && overview["sub"]?.first?.contains("5 хабов · 30 такси") == true,
              overview["sub"]?.first ?? "")
        check("LIVE", overview["mode"] == ["LIVE"])
        check("legend: hub, claude, codex, owner", ["хаб", "claude", "codex", "владелец"].allSatisfy { overview["legend"]?.first?.contains($0) == true })
        let roster = overview["roster"]?.first ?? ""
        check("roster: owner, hubs with ctx and questions, cabs with models",
              ["ХАБЫ И ТАКСИ", "владелец", "fixture-1", "fixture-6", "ctx 175k", "?2", "?1", "sport", "opus", "haiku", "sol 6"].allSatisfy { roster.contains($0) }, roster.replacingOccurrences(of: "\n", with: " | "))
        let ticker = overview["ticker"] ?? []
        check("ticker: the journal's last lines", ticker.count == 2 && ticker[0].contains("fixture-2") && ticker[0].contains("QUESTION") && ticker[1].contains("BLOCKED"), ticker.joined(separator: " | "))
        let districts = overview["districts"] ?? []
        // a name with no free spot beside the panels and signs is left out (HUD.swift worldLabels), at most two here
        let all8 = ["DOCKS", "SPRAWL", "FOUNDRY", "RIVIERA", "WASTES", "BAZAAR", "HEIGHTS", "SMELTER"]
        check("district names: at least six, each once, the rest left out for lack of room", districts.count >= 6 && Set(districts).count == districts.count && districts.allSatisfy(all8.contains),
              districts.joined(separator: ",") + "; left out: " + all8.filter { !districts.contains($0) }.joined(separator: ","))
        let plates = overview["plates"] ?? []
        check("hub signs: every open placed hub on the screen", ["fixture-1", "fixture-3", "fixture-4", "fixture-6"].allSatisfy(plates.contains), plates.joined(separator: ","))
        check("a hub whose anchor is off the screen gets no sign, as labelPosition returns null", !plates.contains("fixture-2"))
        check("owner plate", plates.contains("владелец"))
        check("closed hub keeps a plain plate", plates.contains("fixture-5"))
        check("focus: the camera zoomed in", live.cameraView().z > 1.5, String(format: "z %.2f", live.cameraView().z))
        check("focus: the newest line is in the ticker", focus["ticker"]?.last?.contains("approved") == true)
        _ = all
        for p in written { print("INFO dump \(p)") }
        print(failures == 0 ? "S4 HUD: ALL PASS" : "S4 HUD: \(failures) FAILED")
        exit(failures == 0 ? 0 : 1)
    }
}
