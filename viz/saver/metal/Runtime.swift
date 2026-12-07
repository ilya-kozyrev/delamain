// CityRuntime: what all views of one host process share (METAL-PORT.md, section 3.1): the device, the compiled shaders,
// the clock, the fixed-step simulation and the /state poll carrying diagnostics. S1 is the skeleton: no city yet, the
// resources are the probe's, and the frame's arrays are zero-filled at their real sizes so that copying them costs what it will.
import AppKit
import Foundation
import Metal
import QuartzCore

/// The S1 mesh size: two layers of 62 658 quads, 250 632 triangles, about what the static city draws.
enum ProbeMesh {
    static let columns = 354, rows = 177, layers = 2
    static var vertexCount: Int { columns * rows * 6 * layers }

    /// pos3 col3, 24 bytes per vertex, in the city's 1800x780 scene coordinates. Back layer first: real overdraw.
    static func build() -> [Float] {
        var v = [Float](); v.reserveCapacity(vertexCount * 6)
        let dx = 1800.0 / Double(columns), dy = 780.0 / Double(rows)
        for layer in 0..<layers {
            let z = Float(layer == 0 ? 0.5 : 0.2)
            for j in 0..<rows { for i in 0..<columns {
                let x0 = Float(Double(i) * dx), x1 = Float(Double(i + 1) * dx), y0 = Float(Double(j) * dy), y1 = Float(Double(j + 1) * dy)
                let u = Float(i) / Float(columns), w = Float(j) / Float(rows), wobble = (i ^ j) & 1 == 0 ? Float(0.012) : 0
                let r = 0.03 + 0.14 * u + wobble, g = 0.03 + 0.05 * w + wobble, b = 0.12 + 0.2 * (1 - w) + wobble
                for (x, y) in [(x0, y0), (x1, y0), (x1, y1), (x0, y0), (x1, y1), (x0, y1)] { v += [x, y, z, r, g, b] }
            } }
        }
        return v
    }
}

/// Everything the probe's passes need, built once per process.
final class ProbeAssets {
    let meshGlow, meshMain, squareGlow, squareMain, card, digits, blur, combine: MTLRenderPipelineState
    let depthWrite, depthOff: MTLDepthStencilState
    let sampler: MTLSamplerState
    let mesh: MTLBuffer

    init(shaders: ShaderLibraries) throws {
        let device = shaders.device, lib = try shaders.library("Probe")
        func fn(_ name: String) throws -> MTLFunction {
            guard let f = lib.makeFunction(name: name) else { throw ProbeError("no shader function \(name)") }
            return f
        }
        let mv = MTLVertexDescriptor()
        mv.attributes[0].format = .float3; mv.attributes[0].offset = 0; mv.attributes[0].bufferIndex = 0
        mv.attributes[1].format = .float3; mv.attributes[1].offset = 12; mv.attributes[1].bufferIndex = 0
        mv.layouts[0].stride = 24

        enum Blend { case none, add, alpha }
        func pipe(_ vs: String, _ fs: String, _ t: PassTarget, _ blend: Blend = .none, vertex: MTLVertexDescriptor? = nil) throws -> MTLRenderPipelineState {
            let d = MTLRenderPipelineDescriptor()
            d.vertexFunction = try fn(vs); d.fragmentFunction = try fn(fs)
            d.vertexDescriptor = vertex
            d.rasterSampleCount = t.sampleCount
            d.depthAttachmentPixelFormat = t.depth
            let c = d.colorAttachments[0]!
            c.pixelFormat = t.color
            if blend != .none {
                c.isBlendingEnabled = true
                c.sourceRGBBlendFactor = blend == .add ? .one : .sourceAlpha
                c.destinationRGBBlendFactor = blend == .add ? .one : .oneMinusSourceAlpha
                c.sourceAlphaBlendFactor = c.sourceRGBBlendFactor
                c.destinationAlphaBlendFactor = c.destinationRGBBlendFactor
            }
            return try device.makeRenderPipelineState(descriptor: d)
        }
        meshGlow = try pipe("probe_mesh_vs", "probe_mesh_fs", .glow, vertex: mv)
        meshMain = try pipe("probe_mesh_vs", "probe_mesh_fs", .main, vertex: mv)
        squareGlow = try pipe("probe_square_vs", "probe_solid_fs", .glow)
        squareMain = try pipe("probe_square_vs", "probe_solid_fs", .main)
        card = try pipe("probe_fullscreen_vs", "probe_card_fs", .main, .add)
        digits = try pipe("probe_fullscreen_vs", "probe_digits_fs", .main, .alpha)
        blur = try pipe("probe_fullscreen_vs", "probe_blur_fs", .blur)
        combine = try pipe("probe_fullscreen_vs", "probe_combine_fs", .main, .add)

        func depth(_ write: Bool) throws -> MTLDepthStencilState {
            let d = MTLDepthStencilDescriptor()
            d.depthCompareFunction = write ? .lessEqual : .always
            d.isDepthWriteEnabled = write
            guard let s = device.makeDepthStencilState(descriptor: d) else { throw ProbeError("no depth state") }
            return s
        }
        depthWrite = try depth(true); depthOff = try depth(false)

        let sd = MTLSamplerDescriptor()
        sd.minFilter = .linear; sd.magFilter = .linear; sd.sAddressMode = .clampToEdge; sd.tAddressMode = .clampToEdge
        guard let s = device.makeSamplerState(descriptor: sd) else { throw ProbeError("no sampler") }
        sampler = s

        let vertices = ProbeMesh.build()
        guard let b = device.makeBuffer(bytes: vertices, length: vertices.count * MemoryLayout<Float>.stride, options: .storageModeShared) else {
            throw ProbeError("no mesh buffer")
        }
        mesh = b
    }
}

struct ProbeError: Error, CustomStringConvertible {
    let description: String
    init(_ d: String) { description = d }
}

/// Compiles metal/<name>.metal at run time with Common.metal in front (METAL-PORT.md, sections 3.4 and 3.11).
final class ShaderCompiler: ShaderLibraries {
    let device: MTLDevice
    private let resources: URL
    private let sabotage: Bool   // the testBreakShader key: proves the fallback without a broken build

    init(device: MTLDevice, resources: URL, sabotage: Bool) { self.device = device; self.resources = resources; self.sabotage = sabotage }

    func library(_ name: String) throws -> MTLLibrary {
        func source(_ file: String) throws -> String {
            try String(contentsOf: resources.appendingPathComponent(file + ".metal"), encoding: .utf8)
        }
        var text = try source("Common") + "\n" + (try source(name))
        if sabotage { text += "\nthis line is the testBreakShader key and does not compile\n" }
        let options = MTLCompileOptions()
        if #available(macOS 15.0, *) { options.mathMode = .safe } else { options.fastMathEnabled = false }   // section 3.5, rule 4
        return try device.makeLibrary(source: text, options: options)
    }
}

/// What the live city reads from the hub: `Feed`, or a test's stand-in without network (s8-runtime.swift).
protocol HubFeed: AnyObject {
    var onState: ((State) -> Void)? { get set }
    var onLine: ((Event, Bool) -> Void)? { get set }
    var diagnostics: (() -> String)? { get set }
    func start()
    func stop()
    func tick(_ now: Double)
    func city(_ done: @escaping (CityData?) -> Void)
    func history(hours: Int, _ done: @escaping ([Event]?) -> Void)
}
extension HubFeed { func history(_ done: @escaping ([Event]?) -> Void) { history(hours: 168, done) } }
extension Feed: HubFeed {}

final class CityRuntime {
    static let shared = CityRuntime()

    /// Filled by the slices that come later; nil means the probe's own HUD and no painter.
    var painterPass: PainterPass?
    var makeHUD: (() -> HUDProvider)?

    /// S2 opt-in (`scene` = `static`): load the baked city and draw it instead of the S1 test card. Set before `prepare`.
    var wantsStaticCity = false
    private(set) var staticScene: StaticScene?

    /// S8 (`scene` = `live`): the whole live city on the hub feed. Set before `prepare`; `serverURL` is the feed's base.
    var wantsLiveCity = false
    var serverURL = URL(string: "http://127.0.0.1:8765")!
    private(set) var liveCity: LiveCity?
    /// The size of the view that started the show (points): the page's camera fits its window (`live.fit`), so the city does.
    private var liveSize: CGSize?
    /// The feed the live city starts (tests pass one without network) and the clock in seconds (tests drive their own).
    var makeFeed: (URL) -> HubFeed = { Feed(base: $0, quietSeconds: nil) }
    var clock: () -> Double = CACurrentMediaTime
    private var liveInputs: (data: LiveStatic, sim: SimData, base: [Float])?
    /// Bumped when the live city is rebuilt (a new show restarts the clock): renderers rebuild their HUD on it.
    private(set) var liveGeneration = 0
    /// The live feed's last /state on the runtime clock (ms) and when the feed started: the legacy fallback reads them (Q-METAL-007).
    private(set) var lastStateMs: Double?
    private(set) var feedStartedMs = 0.0
    private var cityLoading = false

    private enum Load { case idle, loading, ready, failed(String) }
    private var load = Load.idle
    private var waiters: [(String?) -> Void] = []
    private let makeDevice: () -> MTLDevice?

    private(set) var device: MTLDevice?
    private(set) var queue: MTLCommandQueue?
    private(set) var probe: ProbeAssets?

    init(makeDevice: @escaping () -> MTLDevice? = MTLCreateSystemDefaultDevice) { self.makeDevice = makeDevice }

    // ---- loading -------------------------------------------------------------------------------------------------------
    /// Loads once per process, off the main thread. `done` runs on the main thread with nil, or with the reason it failed.
    func prepare(resources: URL, sabotage: Bool, _ done: @escaping (String?) -> Void) {
        switch load {
        case .ready: done(nil); return
        case .failed(let why): done(why); return
        case .loading: waiters.append(done); return
        case .idle: break
        }
        load = .loading
        waiters.append(done)
        DispatchQueue.global(qos: .userInitiated).async { [self] in
            var assets: (MTLDevice, MTLCommandQueue, ProbeAssets)?
            var city: StaticScene?
            var inputs: (data: LiveStatic, sim: SimData, base: [Float])?
            var why: String?
            do {
                guard let dev = makeDevice() else { throw ProbeError("no Metal device") }
                guard let q = dev.makeCommandQueue() else { throw ProbeError("no command queue") }
                let shaders = ShaderCompiler(device: dev, resources: resources, sabotage: sabotage)
                if wantsLiveCity && painterPass == nil { painterPass = PainterRenderer(resources: resources) }
                let p = try ProbeAssets(shaders: shaders)
                try painterPass?.prepare(shaders: shaders)
                if wantsStaticCity || wantsLiveCity { city = try StaticScene(shaders: shaders, resources: resources) }   // no city.bin, a shader error: legacy
                if wantsLiveCity, let c = city {
                    // ponytail: LiveStatic reads scene.json (5.7 MB) beside sim.json; derive it from sim.json if the start is too slow
                    inputs = (try LiveStatic.load(gl: resources.appendingPathComponent("live/gl")), try SimData.load(from: resources), c.city.baseWindowState)
                }
                assets = (dev, q, p)
            } catch {
                why = "\(error)"
            }
            DispatchQueue.main.async { [self] in
                if let assets {
                    device = assets.0; queue = assets.1; probe = assets.2; load = .ready
                    if let city { useStaticCity(city) }
                    if let inputs { liveInputs = inputs }   // the city is built on attach, with the view's size (review-metal-s8 F2)
                }
                else { load = .failed(why ?? "unknown") }
                let pending = waiters
                waiters.removeAll()
                pending.forEach { $0(why) }
            }
        }
    }

    /// The static frame of S2: the baked window state, no traffic, no lift, no painter streams (not the probe's calibration load).
    private func useStaticCity(_ city: StaticScene) {
        staticScene = city
        let f = SimFrame()
        f.windowState = city.city.baseWindowState
        frame = f
    }

    // ---- the clock: section 3.1. It restarts when a show starts, so the shader's float `time` stays small ------------------
    private var origin = CACurrentMediaTime()
    func nowMs() -> Double { (clock() - origin) * 1000 }

    private(set) var active: [CityRenderer] = []

    func attach(_ r: CityRenderer) {
        if active.isEmpty {
            restartClock()
            if liveInputs != nil { buildLiveCity() }   // the clock restarted: a fresh city, as a reloaded page
        }
        active.append(r)
        if liveCity != nil { startLiveFeed() } else if let f = feed { f.start() }
    }

    func detach(_ r: CityRenderer) {
        active.removeAll { $0 === r }
        if active.isEmpty { feed?.stop(); feedRunning = false }
    }

    // ---- S8: the live city and its feed ----------------------------------------------------------------------------------
    private func buildLiveCity() {
        guard let inputs = liveInputs else { return }
        let size = liveSize ?? NSScreen.main?.frame.size ?? CGSize(width: 1728, height: 1117)   // the view's size: LiveView sets it before attach
        do {
            let city = try LiveCity(data: inputs.data, sim: inputs.sim, baseState: inputs.base, src: serverURL.absoluteString.trimmingCharacters(in: ["/"]),
                                    width: Double(size.width), height: Double(size.height),
                                    reduceMotion: { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }, perf: { [unowned self] in self.nowMs() })
            liveCity = city
            modules = [city]
            if painter == nil { painter = Painter() }
            makeHUD = { LiveHUD(live: city.live) }
            liveGeneration += 1
            lastStateMs = nil; feedRunning = false
            frame = SimFrame()
            city.fill(frame)
        } catch {
            NSLog("DelamainLive: live city failed: %@", "\(error)")
        }
    }

    /// The view's size in points: the page's camera fits the window (`live.fit`), on start and on every resize.
    func resizeLive(width: Double, height: Double) {
        liveSize = CGSize(width: width, height: height)
        liveCity?.live.resize(width: width, height: height)
    }

    // ---- the live city's fallback (section 3.9, Q-METAL-007 default A) ------------------------------------------------------
    // No /state within 15 s of the feed's start, or none for 60 s while running: the old saver takes over.
    static let firstStateMs = 15_000.0, lostStateMs = 60_000.0

    /// Why the live city gives way to the legacy saver now, or nil (LiveView asks on every frame).
    func liveFallbackReason() -> String? {
        guard liveCity != nil else { return nil }
        let now = nowMs()
        if let last = lastStateMs { return now - last > Self.lostStateMs ? "no /state for 60 s" : nil }
        return now - feedStartedMs > Self.firstStateMs ? "no /state in the first 15 s" : nil
    }

    private var feedRunning = false
    /// viz.html `connect`: /city, then /state and the event stream; /history warms the heat and restores the alerts.
    private func startLiveFeed() {
        guard let city = liveCity, !feedRunning else { return }
        feedRunning = true
        if feed == nil { feed = makeFeed(serverURL) }
        guard let f = feed else { return }
        feedStartedMs = nowMs()
        let generation = liveGeneration
        f.onState = { [weak self] st in
            guard let self, self.liveGeneration == generation else { return }
            self.lastStateMs = self.nowMs()
            // viz.html: a stage no project of /city knows sends the page back to /city
            if (st.stages ?? []).contains(where: { city.live.project(machine: city.live.src, stage: $0.name, tag: "") == nil }) { self.loadCity(f, city) }
            city.live.applyState(st)
        }
        f.onLine = { [weak self] ev, replayed in
            guard let self, self.liveGeneration == generation else { return }
            city.live.event(ev, replayed: replayed)
        }
        f.city { [weak self] data in
            guard let self, self.liveGeneration == generation, self.feedRunning else { return }
            if let data { city.live.applyCity(data) }
            f.start()
            f.history { lines in
                guard self.liveGeneration == generation else { return }
                city.live.initialize(history: lines ?? [])
            }
        }
    }

    private func loadCity(_ f: HubFeed, _ city: LiveCity) {
        guard !cityLoading else { return }
        cityLoading = true
        f.city { [weak self] data in
            self?.cityLoading = false
            if let data { city.live.applyCity(data) }
        }
    }

    func restartClock() {
        origin = clock()
        simulated = 0
        frame.serial = 0; frame.now = 0; frame.time = 0
    }

    // ---- the fixed-step simulation -------------------------------------------------------------------------------------
    static let stepsPerSecond = 60.0, maxStepsPerTick = 6
    var modules: [SimModule] = []
    var painter: PainterAPI?
    private(set) var frame = CityRuntime.calibrationFrame()
    private var simulated = 0.0
    private var advanceMs = 0.0, advances = 0

    private static func calibrationFrame() -> SimFrame {
        let f = SimFrame()
        f.sharp.vertices = [Float](repeating: 0, count: 120_000 * 10)   // the top of painter's usual range (section 1.9)
        return f
    }

    /// The first view to tick steps the simulation to `now`; a view arriving within the same 1/60 s gets the same frame.
    @discardableResult
    func advance(to now: Double) -> SimFrame {
        let t0 = CACurrentMediaTime()
        defer { advanceMs += (CACurrentMediaTime() - t0) * 1000; advances += 1 }
        let stepMs = 1000 / CityRuntime.stepsPerSecond
        var steps = Int((now - simulated) / stepMs)
        guard steps > 0 else { return frame }
        if steps > CityRuntime.maxStepsPerTick {   // after a stall the simulation drops time instead of racing to catch up
            simulated = now - Double(CityRuntime.maxStepsPerTick) * stepMs
            steps = CityRuntime.maxStepsPerTick
        }
        for _ in 0..<steps {
            simulated += stepMs
            for m in modules { m.update(now: simulated, dt: 1 / CityRuntime.stepsPerSecond) }
        }
        if let painter {
            painter.reset()
            for m in modules { m.draw(now: simulated, painter: painter) }
            frame.soft = painter.soft; frame.sharp = painter.sharp
        }
        liveCity?.fill(frame)
        frame.serial += 1
        frame.now = simulated
        frame.time = Float(simulated / 1000)
        return frame
    }

    // ---- diagnostics: the query of the /state poll (section 3.9) -----------------------------------------------------------
    private(set) var feed: HubFeed?

    func useFeed(_ f: HubFeed) {
        guard feed == nil else { return }
        feed = f
        f.diagnostics = { [weak self] in self?.diagnosticsQuery() ?? "saver=metal" }
    }

    func tickFeed() { feed?.tick(ProcessInfo.processInfo.systemUptime * 1000) }   // Feed keeps its own uptime clock

    func diagnosticsQuery() -> String {
        func f(_ v: Double) -> String { String(format: "%.2f", v) }
        var reports = active.map { $0.takeStats() }
        reports.sort { $0.instance < $1.instance }
        let shown = reports.filter { $0.visible }
        let waits = shown.flatMap { $0.waits }.sorted()
        let cpu = advances > 0 ? advanceMs / Double(advances) : 0
        advanceMs = 0; advances = 0
        let per = reports.map { "\($0.instance):\($0.occlusion):\(f($0.fps)):\($0.drawable)" }.joined(separator: ",")
        var q = "saver=metal&renderer=metal"
        q += "&fps=\(f(shown.map { $0.fps }.min() ?? 0))"
        q += "&cpu_ms=\(f(cpu))&enc_ms=\(f(shown.map { $0.encodeMs }.max() ?? 0))&gpu_ms=\(f(shown.map { $0.gpuMs }.max() ?? 0))"
        q += "&verts=\(shown.map { $0.vertices }.max() ?? 0)"
        q += "&views=\(reports.count)&views_visible=\(shown.count)"
        q += "&drawable=\(shown.first?.drawable ?? "0x0")"
        q += "&occl=\(reports.map { $0.occlusion }.joined(separator: ","))"
        q += "&drawable_wait_p95=\(f(waits.isEmpty ? 0 : waits[min(waits.count - 1, Int(Double(waits.count) * 0.95))]))"
        q += "&drawable_wait_max=\(f(waits.last ?? 0))"
        q += "&time=\(f(Double(frame.time)))&frames=\(reports.map { $0.frames }.max() ?? 0)"
        q += "&dropped=\(reports.map { $0.dropped }.reduce(0, +))&gpu_errors=\(reports.map { $0.gpuErrors }.reduce(0, +))"
        q += "&perview=\(per)"
        q += "&scene=\(liveCity != nil ? "live" : staticScene == nil ? "card" : "static")"
        if let city = liveCity {
            q += "&flyers=\(city.aquarium.fl.count)&painter_verts=\(frame.soft.vertexCount + frame.sharp.vertexCount)"
            q += "&state_age_ms=\(lastStateMs.map { String(Int(nowMs() - $0)) } ?? "none")"
        }
        return q
    }
}

// ---- S8: the whole live city ------------------------------------------------------------------------------------------------
/// The live city as one simulation module, in the page's frame order (METAL-PORT.md, sections 3.1 and 3.7):
/// `GPUCityLive.step` (S4 state, then runtime.js `update`: taxis, traffic, `updateWindows`, `celebrations.update`,
/// `districtWork.update`), `GPUCityLive.draw` (`hubs.set` + `hubHeights`, S6), viz.html `sweepLanded`; once per frame the
/// draw: runtime.js `draw` (taxis, pads, rings, beams, landings, alerts), `celebrations.draw`, `districtWork.draw`, then
/// main.js `frame` lights the hubs (`hubLights.draw`). `fill` hands the frame's arrays to the renderer.
final class LiveCity: SimModule {
    let live: LiveState
    let sim: SimData
    let aquarium: Aquarium
    let hubs: HubsModule
    let ground: EffectsGround
    let celebrations: Celebrations
    let work: DistrictWork
    /// growth.js `snapshot`: the /city growth was set with (`syncCity`); read by district work's feed and celebrations.
    private final class Snapshot { var city: WorkCity? }
    private let snapshot: Snapshot
    private var cityVersion = -1

    /// - baseState: city.bin `winState0`. width, height: the view in points, as the page's window.
    /// - perf: `performance.now()` (the runtime clock, ms); wall: `Date.now()`.
    init(data: LiveStatic, sim: SimData, baseState: [Float], src: String, width: Double, height: Double,
         reduceMotion: @escaping () -> Bool, perf: @escaping () -> Double, wall: @escaping () -> Double = { Date().timeIntervalSince1970 * 1000 }) throws {
        let live = LiveState(src: src, data: data)
        live.reducedMotion = reduceMotion
        live.perf = perf; live.wall = wall
        var aq: Aquarium!
        try live.prepare(baseState: baseState, width: width, height: height, aquarium: { aq = Aquarium(live: live, sim: sim) })
        live.dispatcher = aq
        let hubs = HubsModule(live: live, sim: sim)   // sets live.hubLights: HUD signs follow growth
        // main.js hubClearance / wallsFn / hubShape / hubLifts: S6's heights drive S5's planner, walls and roofs
        hubs.heights.onClearance = { [unowned aq, unowned hubs] id, k in
            if let b = hubs.growth.buildings[id] { raiseClearance(aq!.planner.obstacles, b, k) }
        }
        hubs.heights.onWalls = { [unowned aq] in aq!.rebuildArrivalWalls() }
        aq.hubShape = { [unowned hubs] b in hubs.heights.clearK[b.id] == nil ? b : SimBuilding(hubs.heights.hubShape(GrowthBuilding(b))) }
        aq.hubLifts = { [unowned hubs] in hubs.heights.lifts.map { (id: $0.key, dz: $0.value) } }
        let ground = EffectsGround(sim: sim)
        ground.baseState = baseState
        ground.point = { [unowned hubs] id, p in hubs.growth.point(id, p) }
        ground.hubScale = { [unowned hubs] id in hubs.growth.hubScale(id) }
        let snapshot = Snapshot()
        ground.snapshot = { snapshot.city }
        self.snapshot = snapshot
        self.live = live; self.sim = sim; aquarium = aq; self.hubs = hubs; self.ground = ground
        celebrations = Celebrations(ground: ground, feed: { [unowned live] in
            [CelebrationSource(src: live.src, celebrations: live.celebrations, projects: live.projects, atLoad: Array(live.celebratedAtLoad))]
        }, reduce: reduceMotion, replaying: { [unowned live] in live.replaying }, wall: wall)
        work = DistrictWork(ground: ground, feed: { [unowned live] in
            // viz.html: the source's /city and the projects of its working, not leaving cabs
            [(city: snapshot.city, working: live.cabs.filter { $0.working && !$0.leaving }.compactMap { live.project(machine: live.src, stage: $0.stage, tag: "")?.id })]
        }, reduce: reduceMotion)
    }

    /// viz.html `loadCity` -> `city-growth-state` -> growth.js `sync` -> main.js `setGrowth(city, false, false)`.
    private func syncCity() {
        guard live.cityVersion != cityVersion else { return }
        cityVersion = live.cityVersion
        snapshot.city = live.cityData == nil ? nil : WorkCity(projects: live.projects, plotOwners: live.plotOwners)
        hubs.citySnapshot(plotOwners: live.plotOwners, projects: live.projects)
    }

    func update(now: Double, dt: Double) {
        syncCity()
        live.beginStep(now: now, dt: dt)
        aquarium.update(now: now, dt: dt)            // ends with live.updateWindows
        ground.windowState = live.windows?.state ?? ground.windowState
        celebrations.update(now: now, dt: dt)
        work.update(now: now, dt: dt)
        hubs.update(now: now, dt: dt)                 // GPUCityLive.draw: hubs.set, hubHeights
        live.sweepLanded()
    }

    func draw(now: Double, painter: PainterAPI) {
        aquarium.draw(now: now, painter: painter)     // resets the painter, as runtime.js draw does
        celebrations.draw(now: now, painter: painter)
        work.draw(now: now, painter: painter)
        hubs.draw(now: now, painter: painter)         // main.js frame: hubLights.draw after the runtime's calls
    }

    /// The frame's per-step arrays: windows (with the effects' writes), traffic, lift, the working districts' windows, camera.
    func fill(_ frame: SimFrame) {
        frame.windowState = ground.windowState
        frame.traffic = aquarium.traffic
        hubs.fillLift(frame)
        ground.fill(frame)
        frame.camera = live.cameraView()
    }
}
