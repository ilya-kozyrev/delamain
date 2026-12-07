// s8-runtime: CityRuntime's live wiring offscreen, with a stand-in feed and a driven clock (no network, no view):
// review-metal-s8 F2/F3, D-METAL-014. Checks the legacy fallback timing of Q-METAL-007 A (no /state in the first 15 s,
// none for 60 s while running) and that the live city's camera fits the view that starts the show and follows its resize
// (the page's `fit` on window resize), as LiveView drives it: resizeLive before attach, resizeLive on relayout.
// Build: swiftc ... saver/*.swift saver/metal/*.swift saver/tests/s8-runtime.swift -o s8-runtime (see s8-offscreen.sh)
// Usage: s8-runtime <resources> <fixtures dir: city.json, state.json>
import AppKit
import Foundation
import Metal

final class StandInFeed: HubFeed {
    var onState: ((State) -> Void)?
    var onLine: ((Event, Bool) -> Void)?
    var diagnostics: (() -> String)?
    let cityData: CityData
    init(city: CityData) { cityData = city }
    func start() {}
    func stop() {}
    func tick(_ now: Double) {}
    func city(_ done: @escaping (CityData?) -> Void) { done(cityData) }
    func history(hours: Int, _ done: @escaping ([Event]?) -> Void) { done([]) }
}

@main
enum S8Runtime {
    static var fails = 0
    static func check(_ name: String, _ ok: Bool, _ detail: @autoclosure () -> String = "") {
        print((ok ? "PASS " : "FAIL ") + name + (ok ? "" : ": " + detail()))
        if !ok { fails += 1 }
    }

    static func main() {
        let args = CommandLine.arguments
        guard args.count == 3 else { print("usage: s8-runtime <resources> <fixtures dir>"); exit(2) }
        let fixtures = URL(fileURLWithPath: args[2])
        guard let city = try? JSONDecoder().decode(CityData.self, from: Data(contentsOf: fixtures.appendingPathComponent("city.json"))),
              let state = try? JSONDecoder().decode(State.self, from: Data(contentsOf: fixtures.appendingPathComponent("state.json")))
        else { print("FAIL fixtures: city.json or state.json do not decode"); exit(1) }

        var t = 1000.0   // seconds on the stand-in clock
        let feed = StandInFeed(city: city)
        let runtime = CityRuntime()
        runtime.wantsLiveCity = true
        runtime.serverURL = URL(string: "http://stand-in.invalid")!
        runtime.makeFeed = { _ in feed }
        runtime.clock = { t }
        var prepared: String??
        runtime.prepare(resources: URL(fileURLWithPath: args[1]), sabotage: false) { prepared = .some($0) }
        let until = Date().addingTimeInterval(120)
        while prepared == nil, Date() < until { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
        guard case .some(nil) = prepared, let device = runtime.device, let queue = runtime.queue, let probe = runtime.probe
        else { print("FAIL prepare: \(String(describing: prepared))"); exit(1) }
        check("prepare does not build the live city (it is built once, on attach)", runtime.liveCity == nil)

        // the page's camera for a window of w × h: LiveCamera.fit as live.fit does
        func fitted(_ w: Double, _ h: Double) -> (K: Double, baseX: Double, baseY: Double) {
            let c = runtime.liveCity!.live.camera
            let ref = LiveCamera(scale: c.scale, ox: c.ox, oy: c.oy)
            ref.fit(width: w, height: h, home: true)
            return (ref.K, ref.baseX, ref.baseY)
        }
        func cameraIs(_ w: Double, _ h: Double) -> (Bool, String) {
            let c = runtime.liveCity!.live.camera, f = fitted(w, h)
            let ok = c.W == w && c.H == h && abs(c.K - f.K) < 1e-9 && abs(c.baseX - f.baseX) < 1e-9 && abs(c.baseY - f.baseY) < 1e-9
            return (ok, "camera W×H \(c.W)×\(c.H) K \(c.K) base (\(c.baseX), \(c.baseY)); the view's fit K \(f.K) base (\(f.baseX), \(f.baseY))")
        }

        // show 1: a square view (another aspect than any Mac screen); no /state ever arrives
        let renderer = CityRenderer(instance: 0, runtime: runtime, device: device, queue: queue, probe: probe, diagnostics: false, isPreview: false, scale: 2)
        runtime.resizeLive(width: 1000, height: 1000)   // LiveView.attachRenderer, before start
        runtime.attach(renderer)
        let screen = NSScreen.main?.frame.size ?? CGSize(width: 1728, height: 1117)
        check("the test view's aspect differs from the main screen's", abs(screen.width / screen.height - 1) > 0.05, "\(screen)")
        let generation = runtime.liveGeneration
        var r = cameraIs(1000, 1000)
        check("attach: the live camera fits the 1000×1000 view, not the screen", r.0, r.1)
        _ = runtime.advance(to: runtime.nowMs())
        r = cameraIs(1000, 1000)
        check("a simulation step keeps the live camera fitted to the view", r.0, r.1)
        runtime.resizeLive(width: 1600, height: 900)   // LiveView.relayout on setFrameSize
        r = cameraIs(1600, 900)
        check("resize: the live camera refits to 1600×900 (the page's fit on window resize)", r.0, r.1)
        check("feed started on attach", runtime.feedStartedMs == 0, "feedStartedMs \(runtime.feedStartedMs)")

        t += 14.9
        check("no /state, 14.9 s: still Metal", runtime.liveFallbackReason() == nil, runtime.liveFallbackReason() ?? "")
        t += 0.2
        check("no /state, 15.1 s: fallback 'no /state in the first 15 s'", runtime.liveFallbackReason() == "no /state in the first 15 s",
              runtime.liveFallbackReason() ?? "nil")

        // show 2: the host starts the saver again; /state arrives, then the server goes away
        runtime.detach(renderer)
        t += 100
        runtime.attach(renderer)
        check("a new show builds a fresh city (generation \(generation) → \(runtime.liveGeneration))", runtime.liveGeneration == generation + 1)
        r = cameraIs(1600, 900)
        check("a new show keeps the view's size (1600×900)", r.0, r.1)
        t += 1
        feed.onState?(state)
        t += 29
        feed.onState?(state)
        check("/state at 1 s and 30 s: recorded at 30 s", runtime.lastStateMs.map { abs($0 - 30_000) < 1e-6 } ?? false, "\(String(describing: runtime.lastStateMs))")
        t += 15
        check("45 s (15 s after the last /state): still Metal", runtime.liveFallbackReason() == nil, runtime.liveFallbackReason() ?? "")
        t += 44.9
        check("89.9 s (59.9 s without /state): still Metal", runtime.liveFallbackReason() == nil, runtime.liveFallbackReason() ?? "")
        t += 0.2
        check("90.1 s (60.1 s without /state): fallback 'no /state for 60 s'", runtime.liveFallbackReason() == "no /state for 60 s",
              runtime.liveFallbackReason() ?? "nil")
        runtime.detach(renderer)

        print(fails == 0 ? "S8 RUNTIME: ALL PASS" : "S8 RUNTIME: \(fails) FAILED")
        exit(fails == 0 ? 0 : 1)
    }
}
