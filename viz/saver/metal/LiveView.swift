// DelamainLiveView: the bundle's principal class (METAL-PORT.md, section 3.9). The `renderer` key picks the Metal renderer
// or the old Core Animation saver, which lives on as a child view and as the fallback when Metal cannot start.
import AppKit
import IOKit.pwr_mgt
import QuartzCore
import ScreenSaver

enum RendererChoice {
    case legacy, metal
    /// Only an explicit `metal` selects Metal; anything else keeps the old saver.
    static func resolve(_ preference: String?) -> RendererChoice { preference == "metal" ? .metal : .legacy }
}

@objc(DelamainLiveView)
final class DelamainLiveView: ScreenSaverView {
    private let prefs = Prefs()
    private let diagnostics: Bool, ignoreOcclusion: Bool, serverURL: URL
    private let runtime = CityRuntime.shared
    private static var made = 0
    private let instance: Int = { DelamainLiveView.made += 1; return DelamainLiveView.made }()

    private(set) var legacy: ScreenSaverView?
    private(set) var renderer: CityRenderer?
    private var pinger: Feed?   // one-shot pings when the fallback engages; the old view keeps its own Feed

    private var running = false
    private var displayAwake: IOPMAssertionID = 0
    private var link: AnyObject?
    private var lastLinkTick = 0.0
    private var observers: [NSObjectProtocol] = []

    override init?(frame: NSRect, isPreview: Bool) {
        diagnostics = prefs.bool("diagnostics") ?? false
        ignoreOcclusion = prefs.bool("ignoreOcclusion") ?? false
        serverURL = prefs.string("server").flatMap(URL.init(string:)) ?? URL(string: "http://127.0.0.1:8765")!
        super.init(frame: frame, isPreview: isPreview)
        animationTimeInterval = 1.0 / 30
        wantsLayer = true
        layer?.backgroundColor = CGColor(red: 6.0 / 255, green: 6.0 / 255, blue: 16.0 / 255, alpha: 1)
        switch RendererChoice.resolve(prefs.string("renderer")) {
        case .legacy: useLegacy(because: nil)
        case .metal: beginMetal()
        }
    }

    required init?(coder: NSCoder) { return nil }

    override var hasConfigureSheet: Bool { false }
    override var configureSheet: NSWindow? { nil }

    // ---- choosing the renderer ----------------------------------------------------------------------------------------
    private func beginMetal() {
        guard let resources = Bundle(for: DelamainLiveView.self).resourceURL else { useLegacy(because: "no bundle resources"); return }
        runtime.wantsStaticCity = prefs.string("scene") == "static"   // S2 opt-in; the S1 test card stays the default
        runtime.wantsLiveCity = prefs.string("scene") == "live"       // S8: the whole live city on the hub feed
        runtime.serverURL = serverURL
        runtime.prepare(resources: resources, sabotage: prefs.bool("testBreakShader") ?? false) { [weak self] failure in
            guard let self else { return }
            if let failure { self.useLegacy(because: failure) } else { self.attachRenderer() }
        }
    }

    private func attachRenderer() {
        guard legacy == nil, renderer == nil, let device = runtime.device, let queue = runtime.queue, let probe = runtime.probe, let root = layer else { return }
        let r = CityRenderer(instance: instance, runtime: runtime, device: device, queue: queue, probe: probe, diagnostics: diagnostics, isPreview: isPreview, scale: backing)
        r.install(in: root)
        renderer = r
        r.resize(bounds.size, scale: backing)
        if runtime.active.isEmpty, bounds.width > 0 { runtime.resizeLive(width: Double(bounds.width), height: Double(bounds.height)) }
        if diagnostics {
            runtime.useFeed(Feed(base: serverURL, quietSeconds: nil))
            r.onDumpWritten = { [weak self] path, counter, now in self?.reportDump(path, counter, now) }
        }
        if running && !enginePaused { start(r) }
    }

    private func useLegacy(because reason: String?) {
        if let r = renderer { stopDriving(r); r.uninstall(); renderer = nil }
        if let reason {
            NSLog("DelamainLive: Metal fallback to legacy: %@", reason)
            if diagnostics { ping("renderer=legacy&fallback=\(encoded(reason))") }
        }
        releaseDisplay()
        guard legacy == nil, let child = DelamainSaverView(frame: bounds, isPreview: isPreview) else { return }
        child.autoresizingMask = [.width, .height]
        addSubview(child)
        legacy = child
        if running && !enginePaused { child.startAnimation() }
    }

    // ---- lifecycle: the same tricks as the old view, section 3.9 ----------------------------------------------------------
    override func startAnimation() {
        super.startAnimation()
        guard !running else { return }
        running = true
        engineSeen = false; engineMisses = 0; enginePaused = false; lastEngineCheck = 0
        drawBackoffUntil = 0; slowDraws = 0; drawsSinceStart = 0
        watchEngine()
        startEngineTimer()
        if diagnostics {
            ping("life=start&preview=\(isPreview ? 1 : 0)&engine=\(engineSeen ? 1 : 0)&w=\(Int(bounds.width))&sw=\(Int(window?.screen?.frame.width ?? 0))")
        }
        if let legacy { legacy.startAnimation(); return }
        holdDisplay()
        // legacyScreenSaver may never call stopAnimation on macOS 14+, and old instances keep running: stop on the engine's word
        observers.append(DistributedNotificationCenter.default().addObserver(forName: NSNotification.Name("com.apple.screensaver.willstop"), object: nil, queue: .main) { [weak self] _ in
            if self?.diagnostics == true { self?.ping("life=willstop") }
            self?.halt()
        })
        if let r = renderer { start(r) }
    }

    // ---- the engine as the sign of a show ---------------------------------------------------------------------------------
    // On macOS 26 the host reports occlusionState hidden for views that are on screen, and willstop did not stop the views
    // after the show ended (S1 host run 2026-11-27). A full-screen Metal show lasts as long as ScreenSaverEngine runs: once
    // this process has seen it, two misses a second apart pause the view (no frames, no display assertion) and the engine's
    // return resumes it, so a false miss heals itself; a pause longer than 10 s halts the view, so views of a finished show do
    // not come back with the next one. A process that never sees the engine keeps the old behaviour (start ping engine=0).
    // The view's own 1 s timer drives the check: the host timer and the display link are not relied on. Legacy child as it was.
    private static let engineID = "com.apple.ScreenSaver.Engine"
    private static var engineEverSeen = false
    private static let pauseHaltMs = 10_000.0
    private var engineSeen = false, engineMisses = 0, enginePaused = false
    private var lastEngineCheck = 0.0, pausedAt = 0.0
    private var engineTimer: Timer?

    private func startEngineTimer() {
        guard !isPreview, legacy == nil, engineTimer == nil else { return }
        let t = Timer(timeInterval: 1, repeats: true) { [weak self] _ in self?.watchEngine() }
        RunLoop.main.add(t, forMode: .common)
        engineTimer = t
    }

    private func watchEngine() {
        guard running, !isPreview, legacy == nil else { return }
        let now = nowMs()
        guard now - lastEngineCheck >= 900 else { return }
        lastEngineCheck = now
        let alive = !NSRunningApplication.runningApplications(withBundleIdentifier: Self.engineID).isEmpty
        if alive {
            engineSeen = true; Self.engineEverSeen = true; engineMisses = 0
            if enginePaused { resumeForEngine() }
            return
        }
        guard engineSeen || Self.engineEverSeen else { return }
        if enginePaused {
            if now - pausedAt > Self.pauseHaltMs { if diagnostics { ping("life=engine-halt") }; halt() }
            return
        }
        engineMisses += 1
        if engineMisses >= 2 { pauseForEngine() }
    }

    private func pauseForEngine() {
        enginePaused = true
        pausedAt = nowMs()
        if diagnostics { ping("life=engine-gone") }
        releaseDisplay()
        if let r = renderer { stopDriving(r) }
    }

    private func resumeForEngine() {
        enginePaused = false
        drawBackoffUntil = 0; slowDraws = 0; drawsSinceStart = 0
        if diagnostics { ping("life=engine-back") }
        holdDisplay()
        if let r = renderer { start(r) }
    }

    private func start(_ r: CityRenderer) {
        runtime.attach(r)
        guard #available(macOS 14.0, *), link == nil else { return }
        let dl = displayLink(target: self, selector: #selector(linkTick(_:)))
        dl.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 30, preferred: 30)
        dl.add(to: .main, forMode: .common)
        link = dl
    }

    override func stopAnimation() {
        if diagnostics && running { ping("life=stop") }
        halt()
        super.stopAnimation()
    }

    private func halt() {
        probeTimer?.invalidate(); probeTimer = nil
        guard running else { return }
        running = false
        enginePaused = false
        engineTimer?.invalidate(); engineTimer = nil
        legacy?.stopAnimation()
        observers.forEach { DistributedNotificationCenter.default().removeObserver($0) }
        observers.removeAll()
        releaseDisplay()
        if let r = renderer { stopDriving(r) }
    }

    private func stopDriving(_ r: CityRenderer) {
        if #available(macOS 14.0, *) { (link as? CADisplayLink)?.invalidate() }
        link = nil
        runtime.detach(r)
        r.note(visible: false, occlusion: "none")
        r.releaseFrameResources()
    }

    private func holdDisplay() {
        guard !isPreview, displayAwake == 0 else { return }
        IOPMAssertionCreateWithName(kIOPMAssertionTypePreventUserIdleDisplaySleep as CFString, IOPMAssertionLevel(kIOPMAssertionLevelOn),
                                    "Delamain Live screen saver" as CFString, &displayAwake)
    }

    private func releaseDisplay() {
        if displayAwake != 0 { IOPMAssertionRelease(displayAwake); displayAwake = 0 }
    }

    deinit { if displayAwake != 0 { IOPMAssertionRelease(displayAwake) } }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { halt() }   // the host dropped the view without stopAnimation: do not keep the display awake
        relayout()
    }
    override func viewDidChangeBackingProperties() { super.viewDidChangeBackingProperties(); relayout() }
    override func setFrameSize(_ newSize: NSSize) { super.setFrameSize(newSize); relayout() }

    private var backing: CGFloat { window?.backingScaleFactor ?? 2 }
    private func relayout() {
        renderer?.resize(bounds.size, scale: backing)
        // the page refits its camera on a window resize (`fit`); the view that started the show sets the live city's camera
        if let r = renderer, runtime.active.first === r, bounds.width > 0 { runtime.resizeLive(width: Double(bounds.width), height: Double(bounds.height)) }
    }

    // ---- the frame ---------------------------------------------------------------------------------------------------------
    @available(macOS 14.0, *)
    @objc private func linkTick(_ l: CADisplayLink) {
        lastLinkTick = nowMs()
        step()
    }

    override func animateOneFrame() {
        watchEngine()   // also covers the legacy child, which has no step()
        // the display link drives frames when it runs; the host's timer is the fallback
        if nowMs() - lastLinkTick > 250 { step() }
    }

    private var occlusionText: String {
        guard let w = window else { return "nowin" }
        return w.occlusionState.contains(.visible) ? "vis" : "hid"
    }

    /// nextDrawable on a view the host has hidden can block the main thread for a second (section 3.1). The full-screen host
    /// reports visible views as hidden, so there the engine decides (watchEngine) and a slow drawable backs the view off;
    /// the preview window reports occlusion truthfully.
    private var drawBackoffUntil = 0.0, slowDraws = 0, drawsSinceStart = 0
    private static let slowDrawableMs = 250.0, backoffMs = 2000.0, warmupDraws = 3

    private var drawsFrames: Bool {
        guard running, !enginePaused, let w = window, bounds.width > 0, bounds.height > 0 else { return false }
        if ignoreOcclusion || w.occlusionState.contains(.visible) { return true }
        return !isPreview && nowMs() >= drawBackoffUntil
    }

    // ---- the live city's fallback (section 3.9, Q-METAL-007 default A) ------------------------------------------------------
    // CityRuntime.liveFallbackReason decides (15 s / 60 s); the old saver takes over (it shows the server is gone in its own
    // way); a probe asks /state every 5 s and the Metal city comes back when the server answers.
    static let probeSeconds = 5.0
    private var probeTimer: Timer?

    private func checkServer() {
        guard renderer != nil, let reason = runtime.liveFallbackReason() else { return }
        useLegacy(because: reason)
        let t = Timer(timeInterval: Self.probeSeconds, repeats: true) { [weak self] _ in self?.probeServer() }
        RunLoop.main.add(t, forMode: .common)
        probeTimer = t
    }

    private func probeServer() {
        guard running, legacy != nil else { probeTimer?.invalidate(); probeTimer = nil; return }
        let url = URL(string: serverURL.absoluteString.trimmingCharacters(in: ["/"]) + "/state")!
        URLSession.shared.dataTask(with: url) { [weak self] data, response, _ in
            let ok = (response as? HTTPURLResponse)?.statusCode == 200 && data.flatMap { try? JSONDecoder().decode(State.self, from: $0) } != nil
            guard ok else { return }
            DispatchQueue.main.async { self?.returnToMetal() }
        }.resume()
    }

    private func returnToMetal() {
        guard let child = legacy, probeTimer != nil else { return }
        probeTimer?.invalidate(); probeTimer = nil
        child.stopAnimation(); child.removeFromSuperview(); legacy = nil
        if diagnostics { ping("renderer=metal&fallback=back") }
        startEngineTimer()
        if running && !enginePaused { holdDisplay() }
        attachRenderer()
    }

    private func step() {
        watchEngine()
        guard running, !enginePaused, renderer != nil else { return }
        checkServer()
        guard let r = renderer else { return }
        let visible = drawsFrames
        r.note(visible: visible, occlusion: occlusionText)
        let frame = runtime.advance(to: runtime.nowMs())
        runtime.tickFeed()
        guard visible else { return }
        r.draw(frame, wall: Date().timeIntervalSince1970)
        drawsSinceStart += 1
        // two slow drawables in a row, past the first frames after a start: the screen is not taking frames
        guard !isPreview, drawsSinceStart > Self.warmupDraws else { return }
        slowDraws = r.lastWaitMs > Self.slowDrawableMs ? slowDraws + 1 : 0
        if slowDraws >= 2 {
            slowDraws = 0
            drawBackoffUntil = nowMs() + Self.backoffMs
            if diagnostics { ping("life=backoff&wait_ms=\(Int(min(r.lastWaitMs, 99999)))") }
        }
    }

    // ---- diagnostics ---------------------------------------------------------------------------------------------------------
    private func encoded(_ s: String) -> String { s.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? "" }

    private func ping(_ query: String) {
        if pinger == nil { pinger = Feed(base: serverURL, quietSeconds: nil) }
        pinger?.ping("/state?saver=metal&view=\(instance)&" + query)
    }

    private func reportDump(_ path: String, _ counter: UInt32, _ now: Double) {
        // time: the dumped frame's main.js time in seconds, full precision (the periodic ping rounds to 0.01 s)
        ping("renderer=metal&frame=written&path=\(encoded(path))&counter=\(counter)&time=\(String(format: "%.6f", now / 1000))")
    }
}
