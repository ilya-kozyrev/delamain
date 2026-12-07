// LiveState: the live city's meaning as the browser keeps it (METAL-PORT.md, sections 2.3, 2.4 and 3.7; slice S4):
// stages, hubs and cabs from /state, projects and places from /city, district heat and alerts from the journal, the camera
// that flies to each line, the rare windows. One per process; S5-S7 read it through `LiveWorld`.
// Ported value for value; deliberate differences are marked DEVIATION.
// PORTED_FROM viz/viz.html sha256:92284a497eb4894372e2373619e5359681320870c8a1957aa5d932928acf56e6 (applyState, ensureStage, ensureCab, cityProject, loadCity, resolve, worldOf, counts, sweepLanded)
// PORTED_FROM viz/assets/gl/live.js sha256:f2de5fc37925e06ff87242fca1b3c71e80f8ecd6962f171a5dc3b82fa34b5977 (GPUCityLive: prepare, placeHubs, district, hubProject, step)
// PORTED_FROM viz/assets/gl/runtime.js sha256:8690f6a7d295c7ac532b383c7f47da77276e5edfd8f0d3160e96a29aa6088650 (owner, mainPad)
// PORTED_FROM viz/assets/live/aquarium.js sha256:1672a4fca23a6b291660d5373c505686c04be5b29e798384b633101a0204dd48 (AquariumLiveCity: event, bumpHub, initialize, restoreAlerts)
// PORTED_FROM viz/assets/live/render.js sha256:f14b3d7a6c6c8b4c246a0b36fe490a3f6c757c1310efa83862e602fdac978187 (LiveCity: initialize)
// PORTED_FROM viz/assets/live/model.js sha256:b687aed42248c0c360b7f1b1afb9c6461f43a80e4176e82eaaa2e1720f48d3d5 (CityHeat)
// PORTED_FROM viz/assets/live/alerts.js sha256:42cd641497c4930fe692a974ff28b953b818db997a37a4426069660c2fd90bad (CityAlerts)
// PORTED_FROM viz/assets/map/mapcity.js sha256:254377f38daa6119bd737b3c82cfd3027e50c7476f3801d5e78eee0bf57fa9b5 (makeBox centre)
import Foundation

// ---- static data --------------------------------------------------------------------------------------------------------
/// What S4 reads of the static city: live-data.json, scene.json and the map pack's scale. In the saver this comes from S2's
/// sim.json; `load(gl:)` reads the source files directly (the parity tests, and the saver until sim.json carries these).
struct LiveStatic {
    struct Building { var id: Int; var ground: SIMD2<Double>; var sign: SIMD3<Double>? }   // sign: hubGeometry base x, y and spire
    var names: [String]
    var tints: [SIMD3<Double>]
    var pads: [LivePad]
    var wins: [[Double]]
    var kwinCount: Int
    var optionalDistricts: [Int]
    var baseWindowCount: Int
    var ox: Double, oy: Double
    var scale: Double
    var buildings: [Building]

    /// `gl` is viz/assets/gl; the pack's scale is read from ../map/pack.json beside it.
    static func load(gl: URL) throws -> LiveStatic {
        func json(_ url: URL) throws -> [String: Any] {
            guard let o = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any] else { throw ProbeError("\(url.lastPathComponent): not an object") }
            return o
        }
        func num(_ v: Any?) -> Double { (v as? NSNumber)?.doubleValue ?? 0 }
        func pair(_ v: Any?) -> SIMD2<Double> { let a = v as? [Any] ?? []; return SIMD2(num(a.first), num(a.count > 1 ? a[1] : nil)) }
        let live = try json(gl.appendingPathComponent("live-data.json"))
        let scene = try json(gl.appendingPathComponent("scene.json"))
        let pack = try json(gl.deletingLastPathComponent().appendingPathComponent("map/pack.json"))
        let projection = scene["projection"] as? [String: Any] ?? [:]
        let pads = (live["pads"] as? [[String: Any]] ?? []).map {
            LivePad(p: pair($0["p"]), g: pair($0["g"]), district: Int(num($0["d"])), height: num($0["h"]), kind: $0["k"] as? String ?? "",
                    kid: ($0["kid"] as? NSNumber)?.intValue)
        }
        let buildings: [Building] = (scene["buildings"] as? [[String: Any]] ?? []).map { b in
            let surfaces = (b["surfaces"] as? [[String: Any]] ?? []).map {
                GrowthSurface(kind: $0["kind"] as? String ?? "", points: ($0["points"] as? [Any] ?? []).map(pair), layer: num($0["layer"]))
            }
            let id = Int(num(b["id"])), ground = pair(b["ground"])
            return Building(id: id, ground: ground, sign: hubSign(GrowthBuilding(id: id, kind: b["kind"] as? String ?? "", ground: ground, surfaces: surfaces)))
        }
        return LiveStatic(
            names: live["names"] as? [String] ?? [],
            tints: (live["tints"] as? [[Any]] ?? []).map { SIMD3(num($0[0]), num($0[1]), num($0[2])) },
            pads: pads,
            wins: (live["wins"] as? [[Any]] ?? []).map { $0.map(num) },
            kwinCount: (live["kwins"] as? [Any])?.count ?? 0,
            optionalDistricts: (scene["optional"] as? [[Any]] ?? []).map { Int(num($0.count > 3 ? $0[3] : nil)) },
            baseWindowCount: (scene["windows"] as? [Any])?.count ?? 0,
            ox: num(projection["ox"]), oy: num(projection["oy"]),
            scale: num(pack["scale"]),
            buildings: buildings)
    }

    /// hubs.js `hubGeometry` reduced to the sign's anchor: the back corner of the largest roof and the spire's height. This is the
    /// building as scene.json has it; while a hub stands taller the anchor is `LiveState.signAnchor` (growth.point, S6).
    static func hubSign(_ b: GrowthBuilding) -> SIMD3<Double>? {
        hubGeometry(b).map { SIMD3($0.base.x, $0.base.y, $0.spire) }
    }

    /// main.js `buildingAt(x, y)`: the building whose ground point is nearest.
    func buildingAt(_ x: Double, _ y: Double) -> Int? {
        guard var best = buildings.first else { return nil }
        for b in buildings.dropFirst() where jsHypot(b.ground.x - x, b.ground.y - y) < jsHypot(best.ground.x - x, best.ground.y - y) { best = b }
        return best.id
    }
}

/// assets/live/config.json, the parts the live city reads.
struct LiveConfig {
    var halfLifeSeconds = 480.0, eventGain = 0.38, zeroThreshold = 0.001
    var systemTags = ["pace", "watchdog"]
    var maxFlights = 9
}

/// `Date.parse` for the journal's ISO times: integer milliseconds, nil when it does not parse.
/// The hub's own form (main.go `time.RFC3339`, whole seconds) is read by hand: ISO8601DateFormatter costs ~25 µs a call, and
/// `initialize` on a week's /history of 5k lines spent 0.5 s on main in it (review-metal-s8 F7). Any other form goes to Feed.date.
func jsDateParse(_ at: String) -> Double? {
    if let ms = rfc3339Ms(at) { return ms }
    return Feed.date(at).map { ($0.timeIntervalSince1970 * 1000).rounded() }
}

/// `YYYY-MM-DDTHH:MM:SS` + `Z` or `±HH:MM`, year ≥ 1900 (the formatter is Julian before 1582), day ≤ 28 (later days go to the
/// formatter, which knows the month lengths); else nil.
private func rfc3339Ms(_ s: String) -> Double? {
    var u = [UInt8](); u.reserveCapacity(25); u.append(contentsOf: s.utf8.prefix(26))
    guard u.count == 20 || u.count == 25, u[4] == 45, u[7] == 45, u[10] == 84, u[13] == 58, u[16] == 58 else { return nil }
    func num(_ a: Int, _ n: Int) -> Int? {
        var v = 0
        for i in a..<a + n { guard u[i] >= 48, u[i] <= 57 else { return nil }; v = v * 10 + Int(u[i]) - 48 }
        return v
    }
    guard let Y = num(0, 4), let M = num(5, 2), let D = num(8, 2), let h = num(11, 2), let m = num(14, 2), let sec = num(17, 2),
          Y >= 1900, (1...12).contains(M), (1...28).contains(D), h <= 23, m <= 59, sec <= 59 else { return nil }
    var offset = 0
    if u.count == 20 { guard u[19] == 90 else { return nil } }   // Z
    else {
        guard u[19] == 43 || u[19] == 45, u[22] == 58, let oh = num(20, 2), let om = num(23, 2), oh <= 23, om <= 59 else { return nil }
        offset = (oh * 60 + om) * (u[19] == 45 ? -1 : 1)
    }
    // days from 1970-01-01 of the proleptic Gregorian date (H. Hinnant, days_from_civil)
    let y = M <= 2 ? Y - 1 : Y, era = (y >= 0 ? y : y - 399) / 400, yoe = y - era * 400
    let doy = (153 * ((M + 9) % 12) + 2) / 5 + D - 1, doe = yoe * 365 + yoe / 4 - yoe / 100 + doy
    let days = era * 146_097 + doe - 719_468
    return Double(days * 86_400 + h * 3600 + m * 60 + sec - offset * 60) * 1000
}

// ---- model.js CityHeat ----------------------------------------------------------------------------------------------------
final class CityHeat {
    let ids: [String], config: LiveConfig
    private(set) var values: [String: Double] = [:], base: [String: Double] = [:], stamps: [String: Double] = [:]
    private(set) var at: Double?
    private(set) var count = 0, system = 0, peak = 0.0
    private(set) var ever = Set<String>()

    init(ids: [String], config: LiveConfig) { self.ids = ids; self.config = config; reset() }

    func reset() {
        values = Dictionary(uniqueKeysWithValues: ids.map { ($0, 0.0) }); base = values; stamps = values
        at = nil; count = 0; system = 0; ever = []; peak = 0
    }

    func decay(_ t: Double) {
        guard let last = at else { at = t; return }
        if t < last { return }
        for id in ids { values[id] = (base[id] ?? 0) * pow(2, -(t - (stamps[id] ?? 0)) / (config.halfLifeSeconds * 1000)) }
        at = t
    }

    func heat(_ id: String) -> Double { let v = values[id] ?? 0; return v < config.zeroThreshold ? 0 : v }

    func isSystem(_ ev: Event) -> Bool { config.systemTags.contains { ev.tag == $0 || (ev.from.count > 1 && ev.from[1] == $0) } }

    @discardableResult
    func ingest(_ id: String, _ ev: Event, _ t: Double) -> Bool {
        decay(t)
        if isSystem(ev) { system += 1; return false }
        let v = 1 - (1 - (values[id] ?? 0)) * (1 - config.eventGain)
        values[id] = v; base[id] = v; stamps[id] = t
        count += 1; ever.insert(id); peak = max(peak, v)
        return true
    }
}

// ---- alerts.js CityAlerts -----------------------------------------------------------------------------------------------
final class CityAlerts {
    struct Item { var role: String, kind: String, text: String, at: Double }
    struct Entry { var src: String, stage: String, d: Int, t0: Double, items: [Item] }
    private(set) var order: [String] = []                 // a JS Map's insertion order
    private(set) var entries: [String: Entry] = [:]

    private static let askOrBlock = try! NSRegularExpression(pattern: #"^(?:@\S+\s+)?(QUESTION|BLOCKED)\b"#)
    private static let failedExit = try! NSRegularExpression(pattern: #"^EXIT\b.*(code [1-9]|no result|died|killed)"#)
    private static let addressee = try! NSRegularExpression(pattern: #"^@(\S+)"#)

    static func kind(_ text: String) -> String? {
        let r = NSRange(text.startIndex..., in: text)
        if let m = askOrBlock.firstMatch(in: text, range: r), let k = Range(m.range(at: 1), in: text) { return String(text[k]) }
        return failedExit.firstMatch(in: text, range: r) != nil ? "STOP" : nil
    }

    func reset() { order.removeAll(); entries.removeAll() }

    func track(src: String, _ e: Event, d: Int, now: Double, wall: Double) {
        let role = (e.from.count > 1 && !e.from[1].isEmpty ? e.from[1] : nil) ?? (e.tag?.isEmpty == false ? e.tag! : "")
        let key = src + "|" + e.stage
        var entry = entries[key] ?? Entry(src: src, stage: e.stage, d: d, t0: now, items: [])
        let kind = Self.kind(e.text)
        let r = NSRange(e.text.startIndex..., in: e.text)
        let to = Self.addressee.firstMatch(in: e.text, range: r).flatMap { Range($0.range(at: 1), in: e.text) }.map { String(e.text[$0]) }
        entry.items = entry.items.filter { q in q.role != role && !(to != nil && q.role == to!) && !(role.hasPrefix("hub") && q.kind == "STOP") }
        if let kind { entry.items.append(Item(role: role, kind: kind, text: e.text, at: jsDateParse(e.at) ?? wall)) }
        if entry.items.isEmpty {
            if entries.removeValue(forKey: key) != nil { order.removeAll { $0 == key } }
        } else {
            if entries[key] == nil { order.append(key) }
            entries[key] = entry
        }
    }

    var ordered: [Entry] { order.compactMap { entries[$0] } }
}

// ---- the page's objects -------------------------------------------------------------------------------------------------
/// A hub's place: a pad of live-data (`lots[p.tower]`) or the project's main plot (a box made for it), with its building.
struct LiveLot {
    var x: Double, y: Double, lift: Double, size: Double
    var pad: LivePad
    var padIndex: Int?
    var district: String
    var building: Int?
}

final class LiveTower {
    let key: String, stage: String, machine: String
    var label: String
    var open: Bool?, title = "", ctx = 0, questions = 0
    var lot: LiveLot?
    var project: String?, district: String?
    var pulse = 0.0
    /// live.js hubSign `t.sign`: where an alerted hub's icon stands on its sign, in screen points (runtime.js drawAlerts, S5).
    var sign: (x: Double, top: Double, icon: Double)?
    init(key: String, stage: String, machine: String) { self.key = key; self.stage = stage; self.machine = machine; label = stage }
}

final class LiveCabEntity {
    let key: String, stage: String, machine: String, role: String
    var engine = "", model: String?, working: Bool?, title: String?
    var leaving = false, landed = false
    var alt = 0.0, phase = 0.0, x = 0.0, y = 0.0, z = 0.0
    var pulse = 0.0
    init(key: String, stage: String, machine: String, role: String) { self.key = key; self.stage = stage; self.machine = machine; self.role = role }
}

final class LiveStage {
    let name: String
    var open: Bool? = true
    var repo: String
    var gone = false
    var workers: [(role: String, cab: LiveCabEntity)] = []
    var hub: LiveTower?
    init(name: String, repo: String) { self.name = name; self.repo = repo }
    func worker(_ role: String?) -> LiveCabEntity? { guard let role else { return nil }; return workers.first { $0.role == role }?.cab }
}

/// What `aq.dispatch` receives besides the line (aquarium.js `event`): the district index, the writer's role and its cab.
struct LiveDispatchArgs { var district: Int; var role: String?; var cabKey: String? }

/// One ticker row: viz.html `tick()`.
struct LiveTickerRow { var event: Event; var replayed: Bool }

// ---- the state ----------------------------------------------------------------------------------------------------------
final class LiveState: LiveWorld {
    /// viz.html `DISTRICTS` ids, in the page's order: the heat model's keys.
    static let districtIDs = ["core", "foundry", "docks", "bazaar", "heights", "sprawl", "smelter", "riviera", "wastes"]

    let src: String
    let data: LiveStatic
    let config: LiveConfig
    let camera: LiveCamera
    let language: String
    /// The page's `still()` reads `matchMedia('(prefers-reduced-motion: reduce)')` on every call: read live, not fixed at init.
    /// S8 merge: the saver sets it to `{ NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }` (as Renderer reads it).
    var reducedMotion: () -> Bool
    var reduceMotion: Bool { reducedMotion() }
    var replaying: Bool { false }   // the saver shows the live city; replay is the page's `?replay` only
    /// `Date.now()` and `performance.now()`: the tests drive both.
    var wall: () -> Double = { Date().timeIntervalSince1970 * 1000 }
    var perf: () -> Double = { CityRuntime.shared.nowMs() }

    private let rng = Mulberry(14814)
    private(set) var randCalls = 0
    func rand() -> Double { randCalls += 1; return rng() }

    // machine and city
    private(set) var machineName: String
    private(set) var online = false
    private(set) var stages: [LiveStage] = []
    private(set) var towers: [LiveTower] = []        // insertion order, as the page's Map
    private(set) var cabMap: [LiveCabEntity] = []
    private(set) var cityData: CityData?
    /// Bumped by every `applyCity`: the page compares the `/city` object (`old.city === city`), the port this version.
    private(set) var cityVersion = 0
    private(set) var cityProjects: [LiveProject] = []
    /// S6's lights: the growth-aware geometry of the hubs (`signAnchor`). Set by `HubsModule`; nil in the S4 checks.
    var hubLights: HubLights?
    private var cityStages: [String: [LiveProject]] = [:]
    private(set) var liveCelebrations: [LiveCelebration] = []
    private(set) var loadCelebrations: Set<String>?

    // heat, alerts, ticker
    let model: CityHeat
    let book = CityAlerts()
    private(set) var hubHeat: [String: (h: Double, at: Double)] = [:]
    private(set) var clock = 0.0
    private(set) var all: [Event] = []
    private(set) var ticker: [LiveTickerRow] = []
    private(set) var lastDispatch: LiveDispatchArgs?

    // places
    private(set) var lots: [LiveLot] = []
    private(set) var ownerPad: LivePad?
    private(set) var ownerLot: LiveLot?
    private(set) var mainPad: [LivePad?] = []
    private(set) var windows: LiveWindows?

    weak var dispatcher: LineDispatcher?
    var overflow = 0

    init(src: String, data: LiveStatic, config: LiveConfig = LiveConfig(), language: String = "ru", reduceMotion: Bool = false) {
        self.src = src; self.data = data; self.config = config; self.language = language; self.reducedMotion = { reduceMotion }
        machineName = src
        camera = LiveCamera(scale: data.scale, ox: data.ox, oy: data.oy)
        model = CityHeat(ids: Self.districtIDs, config: config)
    }

    // ---- prepare: live.js GPUCityLive.prepare after createGPUCity ------------------------------------------------------------
    /// `aquarium` runs where the page builds `gpuAquarium` (S5): before the tower windows draw from `rand()`.
    /// Throws `LiveWindowsError` when `baseState` (S2's `winState0`) or the scene's window data are too short.
    func prepare(baseState: [Float], width: Double, height: Double, aquarium: (() -> Void)? = nil) throws {
        let byD = (0..<data.names.count).map { d in data.pads.filter { $0.district == d } }
        var ownerIndex: Int?
        for (i, p) in data.pads.enumerated() where ownerIndex == nil || p.height > data.pads[ownerIndex!].height { ownerIndex = i }
        let owner = ownerIndex.map { data.pads[$0] }
        ownerPad = owner
        mainPad = byD.enumerated().map { d, L -> LivePad? in
            if d == 0 { return owner }
            if let n = L.first(where: { $0.kind.hasPrefix("n:") && !["n:la", "n:sm", "n:in"].contains(where: $0.kind.hasPrefix) && $0.height > 3 }) { return n }
            guard let first = L.first else { return nil }
            return L.dropFirst().reduce(first) { $1.height > $0.height ? $1 : $0 }
        }
        aquarium?()
        lots = data.pads.enumerated().map { id, p in
            let w = camera.world(p.g.x, p.g.y), x = (w.x - LiveCamera.CX) * data.scale, y = (w.y - LiveCamera.CY) * data.scale
            let lift = (p.g.y - p.p.y) / LiveCamera.factor / data.scale
            let size = p.kind == "hero" ? 30.0 : p.kind.hasPrefix("n:") ? 38 : 14
            return box(x, y, size, lift: lift, pad: p, padIndex: id, district: data.names[p.district].lowercased())
        }
        ownerLot = ownerIndex.map { lots[$0] }
        windows = try LiveWindows(base: baseState, offset: data.baseWindowCount, wins: data.wins, kwinCount: data.kwinCount,
                              districts: data.optionalDistricts, tints: data.tints, now: perf(), rand: { [unowned self] in self.rand() })
        camera.fit(width: width, height: height, home: true)
    }

    /// mapcity.js `makeBox` reduced to what the live city reads: the centre in the iso world.
    private func box(_ x: Double, _ y: Double, _ size: Double, lift: Double, pad: LivePad, padIndex: Int?, district: String) -> LiveLot {
        let x0 = x - size / 2, x1 = x + size / 2, y0 = y - size / 2, y1 = y + size / 2
        return LiveLot(x: LiveCamera.CX + (x0 + x1) / 2 / data.scale, y: LiveCamera.CY + (y0 + y1) / 2 / data.scale, lift: lift,
                       size: max(x1 - x0, y1 - y0) / data.scale, pad: pad, padIndex: padIndex, district: district, building: nil)
    }

    func resize(width: Double, height: Double) { camera.fit(width: width, height: height, home: false) }

    // ---- /city: viz.html loadCity -------------------------------------------------------------------------------------------
    func applyCity(_ city: CityData) {
        cityData = city
        cityVersion += 1
        cityProjects = (city.projects ?? []).map(Self.project)
        cityStages = [:]
        var order: [String] = []
        for p in cityProjects { for s in p.stages { if cityStages[s] == nil { order.append(s) }; cityStages[s, default: []].append(p) } }
        for (s, list) in cityStages {
            cityStages[s] = list.enumerated().sorted { a, b in
                if a.element.area != b.element.area { return a.element.area > b.element.area }
                let c = a.element.id.compare(b.element.id, locale: Locale(identifier: "en"))
                return c != .orderedSame ? c == .orderedAscending : a.offset < b.offset
            }.map { $0.element }
        }
        placeHubs()
    }

    static func project(_ p: CityProject) -> LiveProject {
        LiveProject(id: p.id ?? "", stages: p.stages ?? [], tagPrefixes: p.tagPrefixes ?? [], zone: p.zone ?? "", tower: p.tower ?? -1,
                    mainPlot: p.mainPlot.map { LivePlot(id: $0.id ?? 0, x: $0.X ?? 0, y: $0.Y ?? 0, height: $0.h ?? 0) },
                    colour: p.colour ?? "", plots: p.plots ?? [], light: p.light ?? 1, closed: p.closed ?? false, area: p.area ?? 0)
    }

    /// viz.html `cityProject(src, stage, tag)`.
    func project(machine: String, stage: String, tag: String) -> LiveProject? {
        guard machine == src else { return nil }
        let list = cityStages[stage] ?? []
        if stage == "codex-backlog-20261023" && !tag.isEmpty, let p = list.first(where: { $0.tagPrefixes.contains { tag.hasPrefix($0) } }) { return p }
        return list.first
    }

    // ---- hubs: live.js placeHubs ----------------------------------------------------------------------------------------------
    private func placeHubs() { for t in towers { place(t) } }

    private func place(_ t: LiveTower) {
        guard let p = project(machine: t.machine, stage: t.stage, tag: ""), !p.closed, let b = p.mainPlot else { t.lot = nil; return }
        var lot: LiveLot
        if p.tower >= 0 && p.tower < lots.count { lot = lots[p.tower] } else {
            let gx = (data.ox + b.x - b.y) * LiveCamera.factor, gy = (data.oy + (b.x + b.y) / 2) * LiveCamera.factor - LiveCamera.cropTop
            let w = camera.world(gx, gy), x = (w.x - LiveCamera.CX) * data.scale, y = (w.y - LiveCamera.CY) * data.scale
            let lift = pow(b.height, 1.25) * 6.5
            let pad = LivePad(p: SIMD2(gx, gy - lift * LiveCamera.factor), g: SIMD2(gx, gy), district: data.names.firstIndex(of: p.zone.uppercased()) ?? -1,
                              height: b.height, kind: "b", kid: nil)
            lot = box(x, y, 14, lift: lift / data.scale, pad: pad, padIndex: nil, district: p.zone)
        }
        // the page throws 'Invalid city tower' here and drops the whole update; DEVIATION: only this hub stays unplaced
        if (lot.padIndex != nil && lot.padIndex == ownerLot?.padIndex) || lot.district != p.zone {
            NSLog("DelamainLive: invalid city tower %@", p.id); t.lot = nil; return
        }
        if lot.building == nil {   // live.js hubProject: `t.lot.hubBuilding ??= gpu.buildingAt(...pad.g)`
            lot.building = data.buildingAt(lot.pad.g.x, lot.pad.g.y)
            if let i = lot.padIndex { lots[i].building = lot.building }
        }
        t.lot = lot; t.project = p.id; t.district = p.zone
    }

    // ---- /state: viz.html applyState ------------------------------------------------------------------------------------------
    private func stage(_ name: String) -> LiveStage? { stages.first { $0.name == name } }

    @discardableResult
    private func ensureStage(_ name: String, repo: String?) -> LiveStage {
        let st: LiveStage
        if let s = stage(name) { st = s } else { st = LiveStage(name: name, repo: repo ?? ""); stages.append(st) }
        if let repo, !repo.isEmpty, st.repo.isEmpty { st.repo = repo; if st.hub != nil { st.hub?.lot = nil; placeHubs() } }
        if st.hub == nil {
            let k = "\(machineName)|\(name)|hub"
            let t = towers.first { $0.key == k } ?? LiveTower(key: k, stage: name, machine: src)
            if !towers.contains(where: { $0 === t }) { towers.append(t) }
            st.hub = t
            placeHubs()
        }
        return st
    }

    private func ensureCab(_ stageName: String, _ w: Worker) {
        let st = ensureStage(stageName, repo: nil)
        var c = st.worker(w.role)
        if c == nil {
            let k = w.role == "owner" ? "owner" : "\(machineName)|\(stageName)|\(w.role)", r = Mulberry(jsHash(k))
            let cab = LiveCabEntity(key: k, stage: stageName, machine: src, role: w.role)
            cab.alt = 8 + r() * 9; cab.phase = r() * 20
            // DEVIATION: the page throws when the hub has no place yet; here the cab starts at the origin
            let lx = st.hub?.lot?.x ?? 0, ly = st.hub?.lot?.y ?? 0
            cab.x = lx + (r() - 0.5) * 8; cab.y = ly + (r() - 0.5) * 8
            st.workers.append((w.role, cab)); cabMap.append(cab)
            c = cab
        }
        guard let cab = c else { return }
        if let e = w.engine, !e.isEmpty { cab.engine = e }
        cab.model = w.model; cab.working = w.working; cab.title = w.title
        cab.leaving = false
    }

    private func land(_ c: LiveCabEntity) { if !c.leaving { c.leaving = true } }

    func applyState(_ s: State) {
        machineName = s.machine
        online = true
        liveCelebrations = (s.celebrations ?? []).map { LiveCelebration(id: $0.id ?? "", kind: $0.kind ?? "", project: $0.project ?? "", ts: $0.ts ?? "") }
        if loadCelebrations == nil { loadCelebrations = Set(liveCelebrations.map { $0.id }) }
        var seen = Set<String>()
        for sv in s.stages ?? [] {
            let st = ensureStage(sv.name, repo: sv.repo)
            st.open = sv.open; seen.insert(sv.name)
            if let hub = st.hub {
                hub.title = (sv.hub?.title).flatMap { $0.isEmpty ? nil : $0 } ?? sv.goal ?? ""
                hub.open = sv.open; hub.ctx = sv.hub?.ctx ?? 0; hub.questions = sv.questions ?? 0
            }
            var roles = Set<String>()
            for w in sv.workers ?? [] where w.role != "hub" { ensureCab(sv.name, w); roles.insert(w.role) }
            st.gone = false
            for (role, c) in st.workers where !roles.contains(role) { land(c) }
        }
        for st in stages where !seen.contains(st.name) { st.gone = true; for (_, c) in st.workers { land(c) } }
    }

    /// The aquarium (S5) reports a leaving cab that touched down on its hub.
    func markLanded(_ key: String) { cabMap.first { $0.key == key }?.landed = true }

    /// The aquarium (S5) moves a cab: aquarium `update` writes `live.world(f.x, f.y, f.z)` into the worker.
    func moveCab(_ key: String, x: Double, y: Double, z: Double) {
        guard let c = cabMap.first(where: { $0.key == key }) else { return }
        c.x = x; c.y = y; c.z = z
    }

    /// viz.html `sweepLanded`: landed cabs leave; a stage that left the map goes once its cabs have landed.
    func sweepLanded() {
        for st in stages {
            for (_, c) in st.workers where c.landed { cabMap.removeAll { $0 === c } }
            st.workers.removeAll { $0.cab.landed }
            if st.gone && st.workers.isEmpty { if let h = st.hub { towers.removeAll { $0 === h } }; stages.removeAll { $0 === st } }
        }
    }

    /// viz.html `counts()`: open stages, live workers, busy ones.
    func counts() -> (stages: Int, workers: Int, busy: Int) {
        var s = 0, w = 0, b = 0
        for st in stages {
            if st.open == true { s += 1 }
            w += st.workers.count
            b += st.workers.filter { $0.cab.working == true }.count
        }
        return (s, w, b)
    }

    // ---- journal: aquarium.js event, bumpHub, initialize --------------------------------------------------------------------
    /// live.js `district(src, ev)`: the zone of the line's project, else the wastes.
    func district(_ ev: Event) -> String {
        let z = project(machine: src, stage: ev.stage, tag: ev.tag ?? "")?.zone ?? ""
        return z.isEmpty ? "wastes" : z
    }

    func districtIndex(_ id: String) -> Int { data.names.firstIndex(of: id.uppercased()) ?? -1 }

    private enum Who { case owner, hub(LiveTower), cab(LiveCabEntity) }

    /// viz.html `resolve(src, [stage, role])`.
    private func resolve(stage name: String?, role: String?) -> Who? {
        if role == "owner" { return .owner }
        guard let name, let st = stage(name), let hub = st.hub else { return nil }
        if role == "hub" { return .hub(hub) }
        if let c = st.worker(role) { return .cab(c) }
        return .hub(hub)
    }

    /// viz.html `worldOf(n)`; nil where the page would throw (a hub without a place).
    private func worldOf(_ who: Who) -> SIMD2<Double>? {
        switch who {
        case .owner: return ownerLot.map { SIMD2($0.x, $0.y) }
        case .hub(let t): return t.lot.map { SIMD2($0.x, $0.y) }
        case .cab(let c): return SIMD2(c.x, c.y)
        }
    }

    private func bumpHub(_ ev: Event, at: Double) {
        guard let hub = stage(ev.stage)?.hub, !model.isSystem(ev) else { return }
        let old = hubHeat[hub.key]
        let h = old.map { $0.h * pow(2, -max(0, at - $0.at) / (config.halfLifeSeconds * 1000)) } ?? 0
        hubHeat[hub.key] = (1 - (1 - h) * (1 - config.eventGain), at)
    }

    /// LiveCity.initialize + AquariumLiveCity.initialize: warm the heat from the history, restore open alerts and hub heat.
    func initialize(history: [Event]) {
        var timed: [(order: Int, at: Double, event: Event)] = []
        for (i, e) in history.enumerated() { if let t = jsDateParse(e.at) { timed.append((i, t, e)) } }
        timed.sort { a, b in a.at != b.at ? a.at < b.at : a.order < b.order }   // Array.sort is stable in V8
        all = timed.map { $0.event }
        let now = wall()
        for ev in all { model.ingest(district(ev), ev, jsDateParse(ev.at)!) }
        model.decay(now)
        clock = now
        book.reset()
        for e in all where jsDateParse(e.at)! <= clock && !model.isSystem(e) { book.track(src: src, e, d: districtIndex(district(e)), now: perf(), wall: wall()) }
        hubHeat.removeAll()
        for ev in all where jsDateParse(ev.at)! <= clock { bumpHub(ev, at: jsDateParse(ev.at)!) }
    }

    /// viz.html `onLine` in the live view: aquarium.js `event` then the ticker row.
    func event(_ ev: Event, replayed: Bool = false) {
        defer {
            ticker.append(LiveTickerRow(event: ev, replayed: replayed))
            if ticker.count > 6 { ticker.removeFirst(ticker.count - 6) }
        }
        let at = replayed ? (jsDateParse(ev.at) ?? .nan) : wall(), d = district(ev)
        guard model.ingest(d, ev, at) else { return }
        bumpHub(ev, at: at)
        book.track(src: src, ev, d: districtIndex(d), now: perf(), wall: wall())
        let from = ev.from.isEmpty ? [ev.stage, "hub"] : ev.from
        let who = resolve(stage: from.first, role: from.count > 1 ? from[1] : nil)
        if let who {
            switch who { case .hub(let t): t.pulse = 1; case .cab(let c): c.pulse = 1; case .owner: break }
            guard let p = worldOf(who) else { return }   // the page throws here: no dispatch
            camera.focus(p.x, p.y, now: perf())
        }
        var key: String?
        if case .cab(let c)? = who { key = c.key }
        lastDispatch = LiveDispatchArgs(district: districtIndex(d), role: from.count > 1 ? from[1] : nil, cabKey: key)
        dispatcher?.dispatch(ev, now: perf(), replayed: replayed)
    }

    // ---- the frame: viz.html frame -> moveCamera, GPUCityLive.step -----------------------------------------------------------
    /// moveCamera, then the start of `step`: clamp, the journal clock, the heat's decay.
    func beginStep(now: Double, dt: Double) {
        camera.move(now: now, dt: dt)
        camera.clamp(sync: false)
        clock = wall()
        model.decay(clock)
    }

    /// The aquarium's `heat` array: each district's heat in live-data's order.
    func heatByDistrict() -> [Double] { data.names.map { model.heat($0.lowercased()) } }

    func updateWindows(now: Double, dt: Double, heat: [Double]) { windows?.update(now: now, dt: dt, heat: heat) }

    /// A whole S4 frame without the aquarium (S5 calls beginStep, its update, then updateWindows itself).
    func step(now: Double, dt: Double) {
        beginStep(now: now, dt: dt)
        updateWindows(now: now, dt: dt, heat: heatByDistrict())
        sweepLanded()
    }

    // ---- LiveWorld ----------------------------------------------------------------------------------------------------------
    var hubs: [LiveHub] {
        towers.map { t in
            LiveHub(key: t.key, machine: t.machine, stage: t.stage, title: t.title, open: t.open != false, ctx: t.ctx, questions: t.questions,
                    district: t.district.map(districtIndex) ?? -1, building: t.lot?.building, pad: t.lot?.pad)
        }
    }

    var cabs: [LiveCab] {
        cabMap.map { LiveCab(key: $0.key, machine: $0.machine, stage: $0.stage, role: $0.role, engine: $0.engine, model: $0.model ?? "",
                             title: $0.title ?? "", working: $0.working == true, leaving: $0.leaving) }
    }

    var projects: [LiveProject] { cityProjects }
    var plotOwners: [LivePlotOwner] {
        (cityData?.plotOwners ?? []).map { LivePlotOwner(id: $0.id ?? 0, owner: $0.owner ?? "", dark: $0.dark ?? false, level: $0.level ?? 0, reserved: $0.reserved ?? false) }
    }
    var celebrations: [LiveCelebration] { liveCelebrations }
    var celebratedAtLoad: Set<String> { loadCelebrations ?? [] }
    var alerts: [LiveAlert] {
        book.ordered.map { e in LiveAlert(machine: e.src, stage: e.stage, district: e.d, t0: e.t0, items: e.items.map { .init(kind: $0.kind, role: $0.role, text: $0.text) }) }
    }

    func heat(district: String) -> Double { model.heat(district) }
    var baseWindowState: [Float] { windows?.base ?? [] }
    func cascade(district: Int, now: Double, x: Double, y: Double, radius: Double, count: Int) {
        windows?.cascade(district: district, now: now, x: x, y: y, radius: radius, count: count)
    }

    var unit: Double { camera.unit }
    var cityScale: Double { data.scale }
    var factor: Double { LiveCamera.factor }
    func world(_ x: Double, _ y: Double, _ z: Double) -> SIMD3<Double> { camera.world(x, y, z) }
    func screen(_ x: Double, _ y: Double) -> SIMD2<Double> { camera.screen(x, y) }
    func cameraView() -> CameraView { camera.view() }
    func clampCamera(sync: Bool) { camera.clamp(sync: sync) }

    /// live.js `hubSign`'s `G.base` and `G.spire`: `gpu.hubs.geometry(building)`, the hub as it stands now with its growth;
    /// the building of scene.json while no `HubsModule` is attached.
    /// MARKER (S6 review round 1): in the S6 build nothing attaches a `HubsModule`, so every HUD sign still uses the scene.json anchor
    /// and floats below a raised hub. The sign follows growth only once S8 registers `HubsModule` in the Runtime (S8 handoff).
    func signAnchor(building: Int) -> SIMD3<Double>? {
        if let lights = hubLights { return lights.signAnchor(building) }
        return data.buildings.first { $0.id == building }?.sign
    }

    /// live.js hubSign `alerted`: an open alert stands on this hub (its stage's hub is `t`).
    func alerted(_ t: LiveTower) -> Bool { book.ordered.contains { $0.src == src && stage($0.stage)?.hub === t } }

    /// live.js `hubProject(t)`: the project of an open, placed hub whose project is not closed.
    func hubProject(_ t: LiveTower) -> LiveProject? {
        guard t.lot != nil, t.open != false, let p = project(machine: t.machine, stage: t.stage, tag: ""), !p.closed else { return nil }
        return p
    }
}
