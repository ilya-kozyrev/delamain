// Taxis, road traffic, landing pads and arrival effects (METAL-PORT.md, sections 1.6, 2.4 and 3.7; slice S5): runtime.js
// `gpuAquarium` module to module, with the page changes of section 4.4 (alert icon on the hub sign, banking and turning
// taxis, DRONE colours, halo, outline, CARGO_PX, cargo in the taxi's transform, LANDING_GAIN, weaker beams).
// Left out, as the saver has no use for them: the demo stand (`demo*`), the capture response (`response`, districts view
// only), the demo glide (`glideTo`/`stepGlide`), `names` (S4 HUD draws them), `clear` (replay only).
// Celebrations and district work are separate modules (S7): their update/draw follow this module's in S8's step.
// Same calls of `live.rand()` in the same order as the page; Double arithmetic in the page's order; `jsHypot` for
// `Math.hypot`; page `undefined` numbers are NaN here where the page computes with them.
// PORTED_FROM viz/assets/gl/runtime.js sha256:8690f6a7d295c7ac532b383c7f47da77276e5edfd8f0d3160e96a29aa6088650
import Foundation

/// painter.js members the page started to use after PainterAPI froze (section 4.4): `stroke(mode)` (e08262a) and the
/// flying taxi's outline `drawImageOutline` (mode 6, 7c518d0). S3's `Painter` adopts this protocol (S8 merge); a painter
/// without them strokes in its default mode and draws no outline.
protocol PainterExtras: PainterAPI {
    func stroke(mode: Int)
    func drawImageOutline(_ image: PaintImage, _ x: Double, _ y: Double, _ w: Double, _ h: Double, _ colour: PaintStyle)
}

/// `Math.round`: halves go up.
@inline(__always) func jsRound(_ x: Double) -> Double { let f = floor(x); return x - f >= 0.5 ? f + 1 : f }

/// Chrome's Array.prototype.sort (V8 array-sort.tq), matched call for call against Chrome 158 (s8 sort check): below 16
/// elements a binary insertion sort from the second element; from 16 TimSort — natural runs, binary insertion up to the
/// minimum run, run lengths split evenly (`minrun_next`), powersort's merge policy, galloping merges. Needed where the page
/// sorts with `() => live.rand() - .5`: the number and order of comparator calls move the shared `live.rand()`.
/// S8: S5's version (one natural run then insertion, a stable sort from 64) drifted from Chrome's rand stream.
/// Returns false at 64 or more elements: there Node's V8, which s5-sim-parity runs the page in, merges runs differently.
@discardableResult
func v8Sort<T>(_ a: inout [T], _ compare: (T, T) -> Double) -> Bool {
    let length = a.count
    if length < 2 { return true }
    func order(_ x: T, _ y: T) -> Double { let v = compare(x, y); return v.isNaN ? 0 : v }
    var w = a, minGallop = 7
    let minGallopWins = 7
    var runBase: [Int] = [], runLength: [Int] = [], runPower: [Int] = []

    func countAndMakeRun(_ lowArg: Int, _ high: Int) -> Int {
        let low = lowArg + 1
        if low == high { return 1 }
        var run = 2, previous = w[low]
        let descending = order(w[low], w[low - 1]) < 0
        var i = low + 1
        while i < high {
            let o = order(w[i], previous)
            if descending ? o >= 0 : o < 0 { break }
            previous = w[i]; run += 1; i += 1
        }
        if descending { w[lowArg..<(lowArg + run)].reverse() }
        return run
    }
    func binaryInsertionSort(_ low: Int, _ startArg: Int, _ high: Int) {
        var start = low == startArg ? startArg + 1 : startArg
        while start < high {
            var left = low, right = start
            let pivot = w[start]
            while left < right { let mid = left + ((right - left) >> 1); if order(pivot, w[mid]) < 0 { right = mid } else { left = mid + 1 } }
            var p = start
            while p > left { w[p] = w[p - 1]; p -= 1 }
            w[left] = pivot
            start += 1
        }
    }
    // GallopLeft / GallopRight over `arr` (the work array or the merge's temp copy), as array-sort.tq.
    func gallopLeft(_ arr: [T], _ key: T, _ base: Int, _ length: Int, _ hint: Int) -> Int {
        var lastOfs = 0, offset = 1
        if order(arr[base + hint], key) < 0 {
            let maxOfs = length - hint
            while offset < maxOfs {
                if order(arr[base + hint + offset], key) >= 0 { break }
                lastOfs = offset; offset = (offset << 1) + 1
            }
            if offset > maxOfs { offset = maxOfs }
            lastOfs += hint; offset += hint
        } else {
            let maxOfs = hint + 1
            while offset < maxOfs {
                if order(arr[base + hint - offset], key) < 0 { break }
                lastOfs = offset; offset = (offset << 1) + 1
            }
            if offset > maxOfs { offset = maxOfs }
            let tmp = lastOfs
            lastOfs = hint - offset; offset = hint - tmp
        }
        lastOfs += 1
        while lastOfs < offset {
            let m = lastOfs + ((offset - lastOfs) >> 1)
            if order(arr[base + m], key) < 0 { lastOfs = m + 1 } else { offset = m }
        }
        return offset
    }
    func gallopRight(_ arr: [T], _ key: T, _ base: Int, _ length: Int, _ hint: Int) -> Int {
        var lastOfs = 0, offset = 1
        if order(key, arr[base + hint]) < 0 {
            let maxOfs = hint + 1
            while offset < maxOfs {
                if order(key, arr[base + hint - offset]) >= 0 { break }
                lastOfs = offset; offset = (offset << 1) + 1
            }
            if offset > maxOfs { offset = maxOfs }
            let tmp = lastOfs
            lastOfs = hint - offset; offset = hint - tmp
        } else {
            let maxOfs = length - hint
            while offset < maxOfs {
                if order(key, arr[base + hint + offset]) < 0 { break }
                lastOfs = offset; offset = (offset << 1) + 1
            }
            if offset > maxOfs { offset = maxOfs }
            lastOfs += hint; offset += hint
        }
        lastOfs += 1
        while lastOfs < offset {
            let m = lastOfs + ((offset - lastOfs) >> 1)
            if order(key, arr[base + m]) < 0 { offset = m } else { lastOfs = m + 1 }
        }
        return offset
    }
    func mergeLow(_ baseA: Int, _ lengthAArg: Int, _ baseB: Int, _ lengthBArg: Int) {
        var lengthA = lengthAArg, lengthB = lengthBArg
        let temp = Array(w[baseA..<(baseA + lengthA)])
        var dest = baseA, cursorTemp = 0, cursorB = baseB
        w[dest] = w[cursorB]; dest += 1; cursorB += 1
        func succeed() { if lengthA > 0 { for i in 0..<lengthA { w[dest + i] = temp[cursorTemp + i] } } }
        func copyB() { for i in 0..<lengthB { w[dest + i] = w[cursorB + i] }; w[dest + lengthB] = temp[cursorTemp] }
        lengthB -= 1
        if lengthB == 0 { return succeed() }
        if lengthA == 1 { return copyB() }
        var mg = minGallop
        while true {
            var winsA = 0, winsB = 0
            while true {
                if order(w[cursorB], temp[cursorTemp]) < 0 {
                    w[dest] = w[cursorB]; dest += 1; cursorB += 1
                    winsB += 1; lengthB -= 1; winsA = 0
                    if lengthB == 0 { return succeed() }
                    if winsB >= mg { break }
                } else {
                    w[dest] = temp[cursorTemp]; dest += 1; cursorTemp += 1
                    winsA += 1; lengthA -= 1; winsB = 0
                    if lengthA == 1 { return copyB() }
                    if winsA >= mg { break }
                }
            }
            mg += 1
            var first = true
            while winsA >= minGallopWins || winsB >= minGallopWins || first {
                first = false
                mg = max(1, mg - 1); minGallop = mg
                winsA = gallopRight(temp, w[cursorB], cursorTemp, lengthA, 0)
                if winsA > 0 {
                    for i in 0..<winsA { w[dest + i] = temp[cursorTemp + i] }
                    dest += winsA; cursorTemp += winsA; lengthA -= winsA
                    if lengthA == 1 { return copyB() }
                    if lengthA == 0 { return succeed() }
                }
                w[dest] = w[cursorB]; dest += 1; cursorB += 1
                lengthB -= 1
                if lengthB == 0 { return succeed() }
                winsB = gallopLeft(w, temp[cursorTemp], cursorB, lengthB, 0)
                if winsB > 0 {
                    for i in 0..<winsB { w[dest + i] = w[cursorB + i] }
                    dest += winsB; cursorB += winsB; lengthB -= winsB
                    if lengthB == 0 { return succeed() }
                }
                w[dest] = temp[cursorTemp]; dest += 1; cursorTemp += 1
                lengthA -= 1
                if lengthA == 1 { return copyB() }
            }
            mg += 1; minGallop = mg
        }
    }
    func mergeHigh(_ baseA: Int, _ lengthAArg: Int, _ baseB: Int, _ lengthBArg: Int) {
        var lengthA = lengthAArg, lengthB = lengthBArg
        let temp = Array(w[baseB..<(baseB + lengthB)])
        var dest = baseB + lengthB - 1, cursorTemp = lengthB - 1, cursorA = baseA + lengthA - 1
        w[dest] = w[cursorA]; dest -= 1; cursorA -= 1
        func succeed() { if lengthB > 0 { for i in 0..<lengthB { w[dest - (lengthB - 1) + i] = temp[i] } } }
        func copyA() {
            dest -= lengthA; cursorA -= lengthA
            for i in stride(from: lengthA - 1, through: 0, by: -1) { w[dest + 1 + i] = w[cursorA + 1 + i] }
            w[dest] = temp[cursorTemp]
        }
        lengthA -= 1
        if lengthA == 0 { return succeed() }
        if lengthB == 1 { return copyA() }
        var mg = minGallop
        while true {
            var winsA = 0, winsB = 0
            while true {
                if order(temp[cursorTemp], w[cursorA]) < 0 {
                    w[dest] = w[cursorA]; dest -= 1; cursorA -= 1
                    winsA += 1; lengthA -= 1; winsB = 0
                    if lengthA == 0 { return succeed() }
                    if winsA >= mg { break }
                } else {
                    w[dest] = temp[cursorTemp]; dest -= 1; cursorTemp -= 1
                    winsB += 1; lengthB -= 1; winsA = 0
                    if lengthB == 1 { return copyA() }
                    if winsB >= mg { break }
                }
            }
            mg += 1
            var first = true
            while winsA >= minGallopWins || winsB >= minGallopWins || first {
                first = false
                mg = max(1, mg - 1); minGallop = mg
                var k = gallopRight(w, temp[cursorTemp], baseA, lengthA, lengthA - 1)
                winsA = lengthA - k
                if winsA > 0 {
                    dest -= winsA; cursorA -= winsA
                    for i in stride(from: winsA - 1, through: 0, by: -1) { w[dest + 1 + i] = w[cursorA + 1 + i] }
                    lengthA -= winsA
                    if lengthA == 0 { return succeed() }
                }
                w[dest] = temp[cursorTemp]; dest -= 1; cursorTemp -= 1
                lengthB -= 1
                if lengthB == 1 { return copyA() }
                k = gallopLeft(temp, w[cursorA], 0, lengthB, lengthB - 1)
                winsB = lengthB - k
                if winsB > 0 {
                    dest -= winsB; cursorTemp -= winsB
                    for i in 0..<winsB { w[dest + 1 + i] = temp[cursorTemp + 1 + i] }
                    lengthB -= winsB
                    if lengthB == 1 { return copyA() }
                    if lengthB == 0 { return succeed() }
                }
                w[dest] = w[cursorA]; dest -= 1; cursorA -= 1
                lengthA -= 1
                if lengthA == 0 { return succeed() }
            }
            mg += 1; minGallop = mg
        }
    }
    func mergeAt(_ i: Int) {
        var baseA = runBase[i], lengthA = runLength[i]
        let baseB = runBase[i + 1]
        var lengthB = runLength[i + 1]
        runLength[i] = lengthA + lengthB
        runBase.remove(at: i + 1); runLength.remove(at: i + 1); runPower.remove(at: i + 1)
        let k = gallopRight(w, w[baseB], baseA, lengthA, 0)
        baseA += k; lengthA -= k
        if lengthA == 0 { return }
        lengthB = gallopLeft(w, w[baseA + lengthA - 1], baseB, lengthB, lengthB - 1)
        if lengthB == 0 { return }
        if lengthA <= lengthB { mergeLow(baseA, lengthA, baseB, lengthB) } else { mergeHigh(baseA, lengthA, baseB, lengthB) }
    }

    if length < 16 { binaryInsertionSort(0, 0, length); a = w; return true }
    // minimum runs: the boundaries floor(i * length / 2^r), r halvings bring length under 64
    var r = 0, m = length
    while m >= 64 { m >>= 1; r += 1 }
    let mask = (1 << r) - 1
    var minRunAcc = 0
    func minRunNext() -> Int { minRunAcc += length; let v = minRunAcc >> r; minRunAcc &= mask; return v }
    // powersort: the node power of the boundary between the last run and the new one
    func power(_ s1: Int, _ n1: Int, _ n2: Int) -> Int {
        var result = 0, x = 2 * s1 + n1, y = x + n1 + n2
        while true {
            result += 1
            if x >= length { x -= length; y -= length } else if y >= length { break }
            x <<= 1; y <<= 1
        }
        return result
    }
    var low = 0, remaining = length
    while remaining != 0 {
        let minRun = minRunNext()
        var current = countAndMakeRun(low, low + remaining)
        if current < minRun {
            let forced = min(minRun, remaining)
            binaryInsertionSort(low, low + current, low + forced)
            current = forced
        }
        if let last = runBase.indices.last {
            let p = power(runBase[last], runLength[last], current)
            while runLength.count > 1 && runPower[runLength.count - 2] > p { mergeAt(runLength.count - 2) }
            runPower[runLength.count - 1] = p
        }
        runBase.append(low); runLength.append(current); runPower.append(0)
        low += current; remaining -= current
    }
    while runLength.count > 1 {
        var n = runLength.count - 2
        if n > 0 && runLength[n - 1] < runLength[n + 1] { n -= 1 }
        mergeAt(n)
    }
    a = w
    return length < 64
}

/// A stable sort by a numeric comparator: what V8's sort gives for a consistent comparator.
func jsSorted<T>(_ a: [T], _ compare: (T, T) -> Double) -> [T] {
    a.enumerated().sorted { let c = compare($0.element, $1.element); return c < 0 || !(c > 0) && $0.offset < $1.offset }.map { $0.element }
}

/// A pad object of the page: a `live-data.pads` entry (`plain`), a landing slot of `makePad` (`full`), one of a D pad's
/// halves (`half`), or a territory's main point. Identity matters (slot use, `beamAt`, homes), so this is a class.
final class AqPad {
    enum Kind { case plain, full, half, main }
    let kind: Kind
    let type: String                // "S", "M", "D" for slots
    var w: [Double]                 // the roof: 8 corner coordinates and the district
    let e1: Double, e2: Double
    var p: SIMD2<Double>, g: SIMD2<Double>
    let d: Int, h: Double, k: String
    let part: Int                   // -1 = 'all', 0 / 1 = a half
    weak var parent: AqPad?
    var halves: [AqPad] = []
    var use: [Int: Int] = [:]           // flyer serial -> part; by serial, as an address can be reused once a flyer is freed
    var depth: Double?
    var plot: Int??
    var par: AqPad? { kind == .full ? self : kind == .half ? parent : nil }
    init(kind: Kind, type: String = "", w: [Double] = [], e1: Double = 0, e2: Double = 0, p: SIMD2<Double>, g: SIMD2<Double>,
         d: Int, h: Double = 0, k: String = "", part: Int = -1) {
        self.kind = kind; self.type = type; self.w = w; self.e1 = e1; self.e2 = e2; self.p = p; self.g = g; self.d = d; self.h = h; self.k = k; self.part = part
    }
    var target: AqTarget { AqTarget(d: d, g: g, pads: nil) }
}

/// A flight target as `slotFor` reads it: a district and, optionally, the ordered slots to try.
struct AqTarget { var d: Int; var g: SIMD2<Double>; var pads: [AqPad]? }

/// `territory(src, p)`: a project's landing slots (on its own plots), its home slots and its main point.
final class AqTerritory {
    let id: String, src: String, p: LiveProject, slots: [AqPad], home: [AqPad], main: AqPad, generation: Int
    init(id: String, src: String, p: LiveProject, slots: [AqPad], home: [AqPad], main: AqPad, generation: Int) {
        self.id = id; self.src = src; self.p = p; self.slots = slots; self.home = home; self.main = main; self.generation = generation
    }
}

/// `addressee` / `j.to`: where a trip goes.
struct AqDest { var pad: AqPad; var T: AqTerritory?; var owner: Bool }

struct AqJob { var kind: String, d: Int, role: String?, key: String?, src: String?, stage: String?, T: AqTerritory?, to: AqDest?, owner: Bool, t: Double }

/// A taxi (`mkRaw`): ground x, y, height z; the page's undefined numbers start as NaN.
final class AqFlyer {
    let serial: Int
    var d: Int, at: AqPad, state = "park", until = 0.0, kind: Int, size = 32.0, cargo = 0
    var x: Double, y: Double, z: Double, h: Double, sp = 0.0, ph: Double
    var trail: [SIMD3<Double>] = [], bank = 0.0, dir = 1.0, t = 0.0
    var slot: AqPad?, to: AqPad?, waiting = false
    var fast = false, vmax = Double.nan, route: FlightRoute?, cz = Double.nan, phase = Double.nan, startZ = Double.nan
    var riseDuration = Double.nan, descentDuration = Double.nan
    var pendingFlight: (to: AqTarget, fast: Bool)?
    var face: Double?, tt = 0.0
    var T: AqTerritory?, machine: String?, stage: String?, work = false, leave = false, gone = false, temp = false, real = false
    var worker: String?, key: String?, role: String?
    var homePad: AqPad?, dest: AqPad?, want: AqTarget?, trip = "", home: Int?, unloaded = 0.0
    init(serial: Int, d: Int, at: AqPad, kind: Int, z: Double, h: Double, ph: Double) {
        self.serial = serial; self.d = d; self.at = at; self.kind = kind; x = at.g.x; y = at.g.y; self.z = z; self.h = h; self.ph = ph
    }
}

final class Aquarium: SimModule, LineDispatcher {
    // engine flame tips on each sprite, as a share of the frame from its centre
    static let thrust: [[SIMD2<Double>]] = [[SIMD2(-0.136, 0.039), SIMD2(0.042, 0.109), SIMD2(0.137, 0.049)],
        [SIMD2(-0.274, 0.021), SIMD2(0.142, 0.193), SIMD2(0.273, 0.115)], [SIMD2(-0.43, -0.062), SIMD2(0.314, 0.255), SIMD2(0.428, 0.19)],
        [SIMD2(-0.092, 0.062), SIMD2(-0.001, 0.099), SIMD2(0.086, 0.06)], [SIMD2(-0.219, 0.049), SIMD2(-0.074, 0.099), SIMD2(0.084, 0.172), SIMD2(0.224, 0.109)],
        [SIMD2(-0.377, 0.026), SIMD2(-0.193, 0.091), SIMD2(-0.012, 0.156), SIMD2(0.179, 0.227), SIMD2(0.4, 0.198)]]
    // The main colour of each sprite (kind = engine x size): its trail, halo and outline take it.
    static let drone: [SIMD3<Double>] = [SIMD3(255, 160, 30), SIMD3(20, 205, 230), SIMD3(245, 140, 30), SIMD3(255, 30, 170), SIMD3(20, 250, 250), SIMD3(140, 50, 255)]
    static let cargoPx = [26.0, 31, 35], projectCap = 3, landingGain = 0.5, white = SIMD3<Double>(255, 250, 235)
    static let images = ["a", "b"].flatMap { kind in ["s", "m", "l"].map { PaintImage(name: "c-\(kind)-\($0)", width: 256, height: 256) } }

    let live: LiveState
    let sim: SimData
    let planner: FlightPlanner
    /// main.js `wallsFn`: rebuilt from every building's `hubShape` when a hub's clearance changes (`rebuildArrivalWalls`).
    private(set) var arrivalWalls: ArrivalWalls
    /// main.js `hubShape(b)` (S6 `HubHeights.hubShape`): a raised hub's building at the height flights and walls were last
    /// told about. The identity until the runtime wires S6's hub heights, which is what the page gives while no hub is raised.
    var hubShape: (SimBuilding) -> SimBuilding = { $0 }
    let names: [String], tint: [SIMD3<Double>], N: Int, W: Double, H: Double
    /// main.js `hubLifts` (S6 `HubHeights.lifts`): building id -> roof rise in scene units; the runtime wires it.
    var hubLifts: () -> [(id: Int, dz: Double)] = { [] }
    /// Landing calls in order (kind, time, pad roof): the parity's landing moments, recorded only when a test sets `recordLandings`.
    var recordLandings = false
    private(set) var landingLog: [(kind: String, t: Double, x: Double, y: Double)] = []
    /// How many random-comparator sorts had 64 or more elements (V8 would merge runs there; see v8Sort).
    private(set) var longRandomSorts = 0

    private(set) var plain: [AqPad] = []
    private(set) var byD: [[AqPad]] = []
    private(set) var owner: AqPad
    private(set) var mainPad: [AqPad?] = []
    private(set) var LPD: [[AqPad]] = []
    private(set) var LP: [AqPad] = []
    private(set) var fl: [AqFlyer] = []
    private(set) var queue: [AqJob] = []
    private(set) var heat: [Double]
    private(set) var traffic = [Float](repeating: 0, count: CityCounts.roads)
    private(set) var flare = 0.0, fired = 0
    private(set) var rings: [(x: Double, y: Double, d: Int, t: Double, big: Bool, depth: Double?)] = []
    private(set) var sparks: [(d: Int, x: Double, y: Double, r: Double, t: Double, life: Double)] = []
    private(set) var beams: [ArrivalBeam] = []
    private(set) var landings: [LandingFX] = []

    private struct Road { let gpuId: Int, c: Int?, p: [SIMD2<Double>], len: Double, cum: [Double] }
    private struct Car { var r: Int, s: Double, dir: Double, v: Double }
    private final class Roof { let i: Int, p: [Double], d: Int, x: Double, y: Double; var depth: Double?
        init(i: Int, p: [Double]) { self.i = i; self.p = p; d = Int(p[8]); x = (p[0] + p[4]) / 2; y = (p[1] + p[5]) / 2 } }
    private struct Bolt { let r: Roof, t: Double, col: SIMD3<Double>, dur: Double, hold: Double, st: Int; var fired = false }
    private var RD: [Road] = [], ends: [String: [(Int, Int)]] = [:], cars: [Car] = []
    private var RF: [Roof] = [], RB: [String: [Roof]] = [:], bolts: [Bolt] = []
    private var terr: [String: AqTerritory] = [:], hot: [String: [(g: SIMD2<Double>, t: Double)]] = [:]
    private var synthetic: [String: AqPad] = [:]
    private var cabFlyer: [String: AqFlyer] = [:]
    /// Keeps its pad alive, as the page's Map does: a freed pad's address must not match a new pad.
    private var beamAt: [ObjectIdentifier: (pad: AqPad, t: Double, s: Double)] = [:]
    private var hubRoof: [Int: [(o: AqPad, y: Double, w: [Double]?)]] = [:], hubLift: [Int: Double] = [:]
    private var buildingPlots: [Int: Int] = [:], plotGround: [Int: SIMD2<Double>] = [:]
    private var fxSeed = 7.0
    private var serials = 0
    private var g: PainterAPI!

    init(live: LiveState, sim: SimData) {
        self.live = live; self.sim = sim
        planner = FlightPlanner(buildings: sim.buildings)
        arrivalWalls = ArrivalWalls(buildings: sim.buildings)
        names = live.data.names; tint = live.data.tints; N = names.count; W = sim.w; H = sim.h
        heat = Array(repeating: 0, count: names.count)
        for p in sim.plots where p.building != nil { buildingPlots[p.building!] = p.id }
        for p in sim.plots { plotGround[p.id] = SIMD2(p.ground[0], p.ground[1]) }
        let plain = live.data.pads.map { AqPad(kind: .plain, p: $0.p, g: $0.g, d: $0.district, h: $0.height, k: $0.kind) }
        let byD = (0..<live.data.names.count).map { d in plain.filter { $0.d == d } }
        let owner = plain.dropFirst().reduce(plain[0]) { $1.h > $0.h ? $1 : $0 }
        self.plain = plain; self.byD = byD; self.owner = owner
        mainPad = byD.enumerated().map { d, L in
            if d == 0 { return owner }
            if let n = L.first(where: { $0.k.hasPrefix("n:") && !["n:la", "n:sm", "n:in"].contains(where: $0.k.hasPrefix) && $0.h > 3 }) { return n }
            guard let first = L.first else { return nil }
            return L.dropFirst().reduce(first) { $1.h > $0.h ? $1 : $0 }
        }
        // ROOFP: each prototype roof with its nearest pad of the district (within 9).
        struct RoofPad { let w: [Double], cx: Double, cy: Double, e1: Double, e2: Double, L: Double, S: Double, src: AqPad }
        let roofp: [RoofPad] = sim.prototypeRoofs.compactMap { w in
            let cx = (w[0] + w[2] + w[4] + w[6]) / 4, cy = (w[1] + w[3] + w[5] + w[7]) / 4
            let e1 = jsHypot(w[2] - w[0], w[3] - w[1]), e2 = jsHypot(w[4] - w[2], w[5] - w[3])
            var best: AqPad?, bd = 9.0
            let d = Int(w[8])
            for p in d >= 0 && d < byD.count ? byD[d] : [] { let e = jsHypot(p.p.x - cx, p.p.y - cy); if e < bd { bd = e; best = p } }
            return best.map { RoofPad(w: w, cx: cx, cy: cy, e1: e1, e2: e2, L: jsMax(e1, e2), S: jsMin(e1, e2), src: $0) }
        }
        func makePad(_ r: RoofPad, _ type: String) -> AqPad {
            let s = r.src, rz = s.g.y - s.p.y
            let P = AqPad(kind: .full, type: type, w: r.w, e1: r.e1, e2: r.e2, p: SIMD2(r.cx, r.cy), g: SIMD2(r.cx, r.cy + rz), d: s.d, h: s.h, k: s.k)
            if type == "D" {
                let w = r.w, ux = (r.e1 >= r.e2 ? w[2] - w[0] : w[6] - w[0]) / 4, uy = (r.e1 >= r.e2 ? w[3] - w[1] : w[7] - w[1]) / 4
                P.halves = [-1.0, 1].enumerated().map { i, k in
                    let h = AqPad(kind: .half, p: SIMD2(r.cx + ux * k, r.cy + uy * k), g: SIMD2(r.cx + ux * k, r.cy + uy * k + rz), d: s.d, h: s.h, k: s.k, part: i)
                    h.parent = P
                    return h
                }
            }
            return P
        }
        LPD = (0..<N).map { d in
            let R = jsSorted(roofp.filter { Int($0.w[8]) == d }) { a, b in b.L * b.S - a.L * a.S }
            var out: [AqPad] = []
            func far(_ r: RoofPad, _ m: Double) -> Bool { out.allSatisfy { jsHypot($0.p.x - r.cx, ($0.p.y - r.cy) * 2) > m } }
            func take(_ ok: (RoofPad) -> Bool, _ type: String, _ n: Int, _ m: Double) -> Int {
                var c = 0
                for r in R { if c >= n { break }; if ok(r) && far(r, m) { out.append(makePad(r, type)); c += 1 } }
                return c
            }
            if take({ $0.L >= 18 && $0.S >= 10 }, "D", d == 0 ? 3 : 2, 50) == 0, let first = R.first { out.append(makePad(first, "D")) }
            _ = take({ $0.L >= 12 && $0.S >= 8 }, "M", 3, 45)
            _ = take({ $0.L >= 8 && $0.S >= 6 }, "S", d == 0 ? 5 : 3, 40)
            return out
        }
        LP = LPD.flatMap { $0 }
        for p in LP { p.depth = roofDepth(p.p.x, p.p.y); for h in p.halves { h.depth = p.depth } }
        // traffic on visible roads only
        RD = sim.roadPaths.map { r in
            let p = r.p.map { SIMD2($0[0], $0[1]) }
            var c = [0.0]
            for i in 1..<max(1, p.count) { c.append(c[i - 1] + jsHypot(p[i].x - p[i - 1].x, p[i].y - p[i - 1].y)) }
            return Road(gpuId: r.gpuId, c: r.c, p: p, len: c[c.count - 1], cum: c)
        }.filter { $0.len > 4 }
        for (i, r) in RD.enumerated() { for (q, e) in [(r.p[0], 0), (r.p[r.p.count - 1], 1)] { ends[Self.endKey(q), default: []].append((i, e)) } }
        cars = (0..<230).map { _ in
            let r = Int(live.rand() * Double(RD.count)), s = live.rand() * RD[r].len, dir = live.rand() < 0.5 ? 1.0 : -1.0
            return Car(r: r, s: s, dir: dir, v: rnd(20, 44))
        }
        // lightning: roofs bucketed on 60 units
        RF = sim.prototypeRoofs.enumerated().map { Roof(i: $0.offset, p: $0.element) }
        for r in RF { RB[Self.rk(r.x, r.y), default: []].append(r) }
    }

    // ---- small helpers of the page ---------------------------------------------------------------------------------------
    private func rnd(_ a: Double, _ b: Double) -> Double { a + live.rand() * (b - a) }
    private var still: Bool { live.reduceMotion }
    static func hexRgb(_ h: String?) -> SIMD3<Double>? {
        guard let h, h.count == 7, h.first == "#", h.dropFirst().allSatisfy(\.isHexDigit) else { return nil }
        let v = Array(h.dropFirst()).map { String($0) }
        return SIMD3(Double(Int(v[0] + v[1], radix: 16)!), Double(Int(v[2] + v[3], radix: 16)!), Double(Int(v[4] + v[5], radix: 16)!))
    }
    static func lift(_ c: SIMD3<Double>, _ k: Double) -> SIMD3<Double> { SIMD3(jsRound(c.x + (255 - c.x) * k), jsRound(c.y + (255 - c.y) * k), jsRound(c.z + (255 - c.z) * k)) }
    private static func endKey(_ q: SIMD2<Double>) -> String { "\(Int(jsRound(q.x / 6))),\(Int(jsRound(q.y / 6)))" }
    private static func rk(_ x: Double, _ y: Double) -> String { "\(Int((x / 60).rounded(.towardZero))),\(Int((y / 60).rounded(.towardZero)))" }
    private func rgb(_ c: SIMD3<Double>, _ a: Double) -> PaintStyle { .rgba(PaintColor(c.x / 255, c.y / 255, c.z / 255, a)) }
    private func sm(_ t: Double) -> Double { let t = jsMax(0, jsMin(1, t)); return t * t * (3 - 2 * t) }
    private func roofZ(_ p: AqPad) -> Double { jsMax(0, p.g.y - p.p.y) }
    private func D2(_ a: SIMD2<Double>, _ b: SIMD2<Double>) -> Double { jsHypot(a.x - b.x, (a.y - b.y) * 2) }
    private func byNear(_ L: [AqPad], _ g: SIMD2<Double>) -> [AqPad] { jsSorted(L) { D2($0.g, g) - D2($1.g, g) } }
    private func dedupe(_ L: [AqPad]) -> [AqPad] { var seen = Set<ObjectIdentifier>(); return L.filter { seen.insert(ObjectIdentifier($0)).inserted } }
    private func frnd() -> Double { fxSeed = (fxSeed * 16807).truncatingRemainder(dividingBy: 2147483647); return fxSeed / 2147483647 }
    /// main.js `depth(layer)` and `roofDepth(x, y)`.
    func depth(_ layer: Double) -> Double { sim.depth(layer) }
    func roofDepth(_ x: Double, _ y: Double) -> Double {
        var best = -1, bd = 0.0
        for (i, r) in sim.roofFaces.enumerated() { let d = jsHypot(r[0] - x, r[1] - y); if best < 0 || d < bd { best = i; bd = d } }
        return depth(sim.roofFaces[best][2] + 0.25)
    }
    private func buildingAt(_ g: SIMD2<Double>) -> SimBuilding? { live.data.buildingAt(g.x, g.y).map { sim.buildings[$0] } }
    private func stageNamed(_ name: String?) -> LiveStage? { live.stages.first { $0.name == name } }
    private func strokeMode(_ m: Int) { if let x = g as? PainterExtras { x.stroke(mode: m) } else { g.stroke() } }

    // ---- slots -----------------------------------------------------------------------------------------------------------
    private func slotFree(_ P: AqPad, _ part: Int) -> Bool { part < 0 ? P.use.isEmpty : !P.use.values.contains { $0 < 0 || $0 == part } }

    func slotFor(_ f: AqFlyer, _ to: AqTarget) -> AqPad? {
        let tier = f.kind % 3
        let L = to.pads ?? (to.d >= 0 && to.d < LPD.count && !LPD[to.d].isEmpty ? LPD[to.d] : LP)
        var opts: [(pad: AqPad, cost: Int, free: Bool)] = []
        for P in L {
            if tier == 2 { if P.type == "D" { opts.append((P, 1, slotFree(P, -1))) } }
            else if tier == 1 { if P.type == "M" { opts.append((P, 0, slotFree(P, -1))) } else if P.type == "D" { opts.append((P, 1, slotFree(P, -1))) } }
            else if P.type == "S" { opts.append((P, 0, slotFree(P, -1))) }
            else if P.type == "D" { for h in P.halves { opts.append((h, 0, slotFree(P, h.part))) } }
            else { opts.append((P, 1, slotFree(P, -1))) }
        }
        let pool = opts.filter { $0.free && planner.canLand($0.pad.g, roofZ($0.pad)) }
        if pool.isEmpty { return nil }
        if to.pads != nil {
            let held = Set(fl.filter { $0 !== f && $0.cargo != 0 && $0.homePad != nil }.map { ObjectIdentifier($0.homePad!) })
            let ok = pool.filter { !held.contains(ObjectIdentifier($0.pad.par ?? $0.pad)) }
            if ok.isEmpty { return nil }
            let best = ok.map { $0.cost }.min()!
            return ok.first { $0.cost == best }!.pad
        }
        let b = pool.map { $0.cost }.min()!, c = pool.filter { $0.cost == b }
        return c[Int(live.rand() * Double(c.count))].pad
    }
    private func takeSlot(_ f: AqFlyer, _ s: AqPad?) { freeSlot(f); f.slot = s; if let s, let par = s.par { par.use[f.serial] = s.part } }
    private func freeSlot(_ f: AqFlyer) { if let s = f.slot, let par = s.par { par.use[f.serial] = nil }; f.slot = nil }
    private func placeAt(_ f: AqFlyer, _ s: AqPad?) {
        guard let s else { f.waiting = true; return }
        f.waiting = false; takeSlot(f, s); f.at = s; f.to = s; f.x = s.g.x; f.y = s.g.y; f.z = roofZ(s)
    }
    private func anyPad(_ d: Int) -> AqPad { let a = d >= 0 && d < LPD.count && !LPD[d].isEmpty ? LPD[d] : LP; return a[Int(live.rand() * Double(a.count))] }
    private func coreDest() -> AqPad { live.rand() < 0.14 ? owner : anyPad(0) }

    // ---- territories -----------------------------------------------------------------------------------------------------
    private func plotOf(_ P: AqPad) -> Int? {
        if let p = P.plot { return p }
        let p = buildingAt(P.g).flatMap { buildingPlots[$0.id] }
        P.plot = .some(p)
        return p
    }
    func territory(_ src: String?, _ p: LiveProject?) -> AqTerritory? {
        guard let src, src == live.src, let city = live.cityData, let p, !p.closed, let plot = p.mainPlot else { return nil }
        let id = src + "\n" + p.id
        if let old = terr[id], old.generation == live.cityVersion { return old }
        guard let g = plotGround[plot.id] else { return nil }
        let own = Set((city.plotOwners ?? []).filter { $0.owner == p.id && $0.reserved != true }.compactMap { $0.id })
        let slots = LP.filter { plotOf($0).map(own.contains) ?? false }
        // A territory without a landing slot parks at the slots nearest its main tower and does not patrol.
        let main = AqPad(kind: .main, p: g, g: g, d: max(0, names.firstIndex(of: (p.zone.isEmpty ? "core" : p.zone).uppercased()) ?? -1))
        let T = AqTerritory(id: id, src: src, p: p, slots: slots, home: slots.isEmpty ? Array(byNear(LP, g).prefix(3)) : slots, main: main, generation: live.cityVersion)
        terr[id] = T
        return T
    }
    /// The pad object of a hub's lot: the `live-data.pads` entry, or one made for a hub on its main plot.
    private func lotPad(_ t: LiveTower) -> AqPad? {
        guard let lot = t.lot else { return nil }
        if let i = lot.padIndex, i < plain.count { return plain[i] }
        if let s = synthetic[t.key], s.p == lot.pad.p, s.g == lot.pad.g, s.d == lot.pad.district { return s }
        let s = AqPad(kind: .plain, p: lot.pad.p, g: lot.pad.g, d: lot.pad.district, h: lot.pad.height, k: lot.pad.kind)
        synthetic[t.key] = s
        return s
    }
    private func towerOf(_ src: String?, _ stage: String?) -> AqPad? { src == live.src ? stageNamed(stage)?.hub.flatMap(lotPad) : nil }
    private func mainOf(_ T: AqTerritory) -> AqPad { T.p.stages.map { towerOf(T.src, $0) }.first { $0 != nil }.flatMap { $0 } ?? T.main }
    private func toward(_ pad: AqPad, _ T: AqTerritory?, strict: Bool = false) -> AqTarget {
        let own = byNear(T?.slots ?? [], pad.g)
        return AqTarget(d: pad.d, g: pad.g, pads: strict ? own : dedupe(own + byNear(LP, pad.g).prefix(6)))
    }
    private func homeTarget(_ f: AqFlyer) -> AqTarget {
        let T = f.T, g = (f.homePad ?? T?.main ?? f.at).g, wide = f.cargo == 2 && live.perf() - f.unloaded > 6000
        return AqTarget(d: f.homePad?.d ?? T?.main.d ?? f.d,
                        g: g, pads: dedupe((f.homePad.map { [$0] } ?? []) + byNear(T?.home ?? [], g) + byNear(LP, wide ? f.at.g : g).prefix(wide ? LP.count : 6)))
    }
    private func atHome(_ f: AqFlyer) -> Bool { guard let T = f.T else { return true }; return T.home.contains { $0 === f.slot?.par } }
    private func silent(_ T: AqTerritory?) -> Bool { T == nil || T!.p.closed || T!.p.light <= 0.12 }
    private func heat2(_ T: AqTerritory?, _ g: SIMD2<Double>?, _ now: Double) {
        guard let T, let g else { return }
        var L = (hot[T.id] ?? []).filter { now - $0.t < 300_000 }
        L.append((g, now))
        hot[T.id] = Array(L.suffix(12))
    }
    private func patrol(_ f: AqFlyer, _ T: AqTerritory, _ now: Double) -> AqTarget {
        let L = T.slots.filter { $0 !== f.slot?.par }
        return toward(L[Self.patrolPick(L.map(\.g), mainOf(T).g, hot[T.id] ?? [], now, live.rand)], T, strict: true)
    }
    /// runtime.js `patrol`'s weights and pick, apart so the parity can check it on random inputs: the index into L.
    static func patrolPick(_ L: [SIMD2<Double>], _ m: SIMD2<Double>, _ H: [(g: SIMD2<Double>, t: Double)], _ now: Double, _ rand: () -> Double) -> Int {
        let D2 = { (a: SIMD2<Double>, b: SIMD2<Double>) in jsHypot(a.x - b.x, (a.y - b.y) * 2) }
        var sum = 0.0
        let acc = L.map { g -> Double in
            var v = 0.6 + exp(-D2(g, m) / 160)
            for h in H { v += 2.5 * exp(-(now - h.t) / 90000) * exp(-D2(g, h.g) / 90) }
            sum += v; return sum
        }
        let r = rand() * sum
        return max(0, acc.firstIndex { $0 >= r } ?? -1)
    }
    // Addressee from the journal line's parsed `to`: @owner, @hub <stage>, @role; unaddressed or unresolvable goes to the stage's hub.
    private func addressee(_ src: String?, _ ev: Event?) -> AqDest? {
        guard let ev else { return nil }
        for pair in ev.to ?? [] {
            let stage = pair.first ?? "", role = pair.count > 1 ? pair[1] : nil
            if role == "owner" { return AqDest(pad: owner, T: nil, owner: true) }
            guard src == live.src, let st = stageNamed(stage), let hub = st.hub, let pad = lotPad(hub) else { continue }
            let T = territory(src, live.project(machine: src!, stage: stage, tag: ""))
            let cab = role != "hub" ? st.worker(role).flatMap { cabFlyer[$0.key] } : nil
            return AqDest(pad: cab != nil && cab!.state == "park" ? cab!.at : pad, T: T, owner: false)
        }
        let T = territory(src, src == live.src ? live.project(machine: src!, stage: ev.stage, tag: ev.tag ?? "") : nil)
        guard let pad = towerOf(src, ev.stage) ?? T.map(mainOf) else { return nil }
        return AqDest(pad: pad, T: T, owner: false)
    }

    // ---- taxis -----------------------------------------------------------------------------------------------------------
    private func mk(_ d: Int, _ i: Int, _ home: AqPad?) -> AqFlyer {
        let p = home ?? anyPad(d), f = mkRaw(d, i, p)
        placeAt(f, slotFor(f, home != nil ? AqTarget(d: p.d, g: p.g, pads: [p] + byNear(LP, p.g).prefix(6)) : p.target))
        return f
    }
    private func mkRaw(_ d: Int, _ i: Int, _ p: AqPad) -> AqFlyer {
        let h = rnd(0, 6.28), ph = rnd(0, 6.28)
        serials += 1
        return AqFlyer(serial: serials, d: d, at: p, kind: i % 6, z: roofZ(p), h: h, ph: ph)
    }
    @discardableResult
    private func go(_ f: AqFlyer, _ target: AqTarget?, _ now: Double, _ fast: Bool) -> Bool {
        guard let want = target else { return false }
        if f.state != "park" { f.pendingFlight = (want, fast); return true }
        let was = f.slot
        var to = slotFor(f, want)
        var i = 0
        while i < 8 && to === was { to = slotFor(f, want); i += 1 }
        guard let to, to !== was else { f.until = now + 800; return false }
        takeSlot(f, to); f.to = to; f.fast = fast; f.t = now; f.vmax = fast ? rnd(105, 150) : rnd(38, 78)
        let route = planner.plan(SIMD2(f.x, f.y), to.g, height: f.z, targetHeight: roofZ(to), speed: f.vmax)
        f.route = route
        f.cz = route.altitude; f.phase = 0; f.bank = 0; f.startZ = f.z; f.riseDuration = jsMax(0.6, (f.cz - f.z) * 1.875 / (fast ? 64 : 38))
        // Finish gaining obstacle clearance before translating across any footprint.
        f.state = route.climb != 0 || f.cz - f.z <= 0.2 ? "cruise" : "up"
        return true
    }
    private func resumePending(_ f: AqFlyer, _ now: Double) {
        let next = f.pendingFlight!
        f.pendingFlight = nil
        if !go(f, next.to, now, next.fast) { f.pendingFlight = next; f.until = now + 800 }
    }
    private func ring(_ x: Double, _ y: Double, _ d: Int, _ now: Double, _ big: Bool) {
        rings.append((x, y, d, now, big, nil))
        if rings.count > 40 { rings.removeFirst() }
    }
    private func cascade(_ d: Int, _ now: Double, _ x: Double, _ y: Double, _ R: Double, _ n: Int) { live.cascade(district: d, now: now, x: x, y: y, radius: R, count: n) }
    private func spark(_ d: Int, _ now: Double, _ at: AqPad? = nil, _ r: Double? = nil) {
        guard d >= 0 && d < byD.count, !byD[d].isEmpty else { return }
        let L = byD[d], p = at ?? L[Int(live.rand() * Double(L.count))]
        let radius = r ?? rnd(30, 70), n = (r ?? 0) >= 100 ? 70 : (r ?? 0) >= 60 ? 34 : 14
        cascade(d, now, p.g.x, (p.g.y + p.p.y) / 2, radius, n)
    }

    // Trip kinds: delivery (journal line), patrol (nextDest). Over a cap a trip waits in the queue, owner trips first; the
    // global cap and the per-project cap both count loaded and returning taxis.
    func dispatch(_ line: Event, now: Double, replayed: Bool) {
        let a = live.lastDispatch
        dispatch(a?.district ?? -1, now, role: line.from.count > 1 ? line.from[1] : nil, key: a?.cabKey, src: live.src, ev: line)
    }
    func dispatch(_ d: Int, _ now: Double, role: String?, key: String?, src: String?, ev: Event?) {
        fired += 1
        let to = addressee(src, ev)
        let T = src != nil && ev != nil ? territory(src, src == live.src ? live.project(machine: src!, stage: ev!.stage, tag: ev!.tag ?? "") : nil) : nil
        let job = AqJob(kind: "delivery", d: d, role: role, key: key, src: src, stage: ev?.stage, T: T, to: to, owner: to?.owner ?? false, t: now)
        if !launch(job, now) {
            live.overflow += 1
            if queue.count < 24 { enqueue(job) } else { spark(d, now) }
        }
    }
    private func enqueue(_ job: AqJob) { queue.append(job); queue = jsSorted(queue) { a, b in Double((b.owner ? 1 : 0) - (a.owner ? 1 : 0)) != 0 ? Double((b.owner ? 1 : 0) - (a.owner ? 1 : 0)) : a.t - b.t } }

    private func launch(_ j: AqJob, _ now: Double) -> Bool {
        let busy = fl.filter { $0.cargo != 0 }, T = j.T
        if busy.count >= live.config.maxFlights || (T != nil && busy.filter { $0.T?.id == T!.id }.count >= Self.projectCap) { return false }
        let d = j.d
        var f: AqFlyer?
        if let role = j.role, !role.isEmpty { f = fl.first { (j.key?.isEmpty == false ? $0.key == j.key : $0.role == role) && $0.cargo == 0 } }
        if f == nil {
            f = jsSorted(fl.filter { (T != nil ? $0.T?.id == T!.id : $0.d == d) && $0.cargo == 0 && !$0.leave }) { a, b in
                Double((a.state == "park" ? 0 : 1) - (b.state == "park" ? 0 : 1)) }.first
        }
        if f == nil {
            let home = T.map { $0.home[Int(live.rand() * Double($0.home.count))] }
            let n = mk(d, fl.count, home)
            n.temp = true; n.T = T; n.machine = j.src; n.stage = j.stage
            fl.append(n); f = n
        }
        let t = f!
        if t.waiting { if t.temp { fl.removeAll { $0 === t } }; live.overflow += 1; spark(d, now); return true }
        if t.T == nil { t.T = T }
        t.cargo = 1; t.trip = j.kind; t.home = d; t.size = 40; t.trail = []
        t.homePad = t.homePad ?? (t.slot ?? t.at).par; t.dest = j.to?.pad
        if t.state == "park" { ring(t.at.p.x, t.at.p.y, d, now, false) }
        heat2(t.T, t.at.g, now); heat2(j.to?.T, j.to?.pad.g, now)
        // A line without any tower (unseated stage, wastes) keeps the legacy zone flight.
        t.want = j.to.map { toward($0.pad, $0.T) } ?? (d == 0 ? anyPad([1, 2, 4, 6, 7, 8][Int(live.rand() * 6)]) : coreDest()).target
        go(t, t.want, now, true)
        return true
    }

    private func arrive(_ f: AqFlyer, _ now: Double) {
        if f.leave { f.gone = true; freeSlot(f); if let w = f.worker { live.markLanded(w) } }
        let p = f.to!
        if !f.leave {
            let hubPad = f.stage != nil && f.machine == live.src ? stageNamed(f.stage)?.hub.flatMap(lotPad) : nil
            beam((f.cargo == 1 ? f.dest : nil) ?? hubPad ?? (f.d >= 0 && f.d < mainPad.count ? mainPad[f.d] : nil), tint[f.d], now, f.cargo == 1 ? 0.55 : 0.3)
        }
        f.at = p; f.x = p.g.x; f.y = p.g.y; f.z = roofZ(p); f.state = "park"; f.sp = 0
        if let T = f.T, f.homePad == nil, T.home.contains(where: { $0 === p.par }) { f.homePad = p.par }
        if f.pendingFlight != nil && !f.leave { resumePending(f, now); return }
        if f.cargo == 1 {
            landing(f, p, now, "delivery"); bolt(f.d, now, p.g.x, (p.g.y + p.p.y) / 2, 14); spark(p.d, now, p, 70)
            flare = jsMin(1, flare + (p === owner ? 0.5 : 0.15))
            if p.d >= 0 && p.d < heat.count { heat[p.d] = jsMin(1, heat[p.d] + 0.04) }
            f.cargo = 2; f.unloaded = now; f.want = nil; f.until = now + rnd(500, 1400)
            return
        }
        if f.cargo == 2 && (f.homePad != nil ? homeTarget(f).pads!.contains { $0 === p.par } : f.d == f.home && p.d == f.home) {
            let d = f.d
            landing(f, p, now, "return")
            heat[d] = 1 - (1 - heat[d]) * 0.82
            bolt(d, now, p.g.x, (p.g.y + p.p.y) / 2, 32); cascade(d, now, p.g.x, (p.g.y + p.p.y) / 2, 120, 46)
            f.cargo = 0; f.size = 32; f.dest = nil; f.until = now + rnd(1200, 3500)
            if f.temp { f.gone = true; freeSlot(f) }
            return
        }
        landing(f, p, now, "patrol"); bolt(f.d, now, p.g.x, (p.g.y + p.p.y) / 2, 5); spark(p.d, now, p, 44)
        f.d = f.cargo != 0 ? f.d : p.d
        f.until = now + rnd(700, 4200) / (f.T != nil ? jsMax(0.12, f.T!.p.light) : 1)
    }

    private func nextDest(_ f: AqFlyer, _ now: Double) -> AqTarget? {
        if f.cargo == 1, let w = f.want { return w }
        // A return that waits 6 s for its home slot while already standing in its territory ends the trip where it stands.
        if f.cargo == 2 {
            if let T = f.T, now - f.unloaded > 6000, T.home.contains(where: { $0 === f.slot?.par }) {
                f.cargo = 0; f.size = 32; f.dest = nil
                if f.temp { f.gone = true; freeSlot(f) }
                return nil
            }
            return f.homePad != nil ? homeTarget(f) : anyPad(f.home ?? -1).target
        }
        if let T = f.T {
            if silent(T) { return nil }
            if !atHome(f) { return homeTarget(f) }
            return f.work && T.slots.count > 1 ? patrol(f, T, now) : nil
        }
        if live.rand() < 0.16 {
            for _ in 0..<20 { let q = LP[Int(live.rand() * Double(LP.count))], e = jsHypot(q.g.x - f.x, q.g.y - f.y); if e > 120 && e < 460 { return q.target } }
        }
        for _ in 0..<20 { let q = anyPad(f.d), e = jsHypot(q.g.x - f.x, q.g.y - f.y); if e > 40 && e < 300 { return q.target } }
        return anyPad(f.d).target
    }

    // Hub roofs rise with their building (main.js hubLifts, S6): its slots, its tower pad and the taxis parked on it move
    // with the roof; a descent targets roofZ(f.to) every frame, so it follows too.
    private func hubRoofItems(_ id: Int) -> [(o: AqPad, y: Double, w: [Double]?)] {
        if let hit = hubRoof[id] { return hit }
        var out: [(o: AqPad, y: Double, w: [Double]?)] = []
        if id >= 0 && id < sim.buildings.count {
            let b = sim.buildings[id]
            func onRoof(_ g: SIMD2<Double>) -> Bool { jsHypot(g.x - b.ground[0], g.y - b.ground[1]) < 80 && buildingAt(g)?.id == id }
            for P in LP where onRoof(P.g) { out.append((P, P.p.y, P.w)); for h in P.halves { out.append((h, h.p.y, nil)) } }
            for p in plain where onRoof(p.g) { out.append((p, p.p.y, nil)) }
        }
        hubRoof[id] = out
        return out
    }
    private func followHubRoofs() {
        let lifts = hubLifts()
        if lifts.isEmpty { return }
        var moved = false
        for (id, dz) in lifts {
            if hubLift[id] == dz { continue }
            hubLift[id] = dz; moved = true
            for s in hubRoofItems(id) { s.o.p.y = s.y - dz; if let w = s.w { s.o.w = w.enumerated().map { $0.offset % 2 == 1 && $0.offset < 8 ? $0.element - dz : $0.element } } }
        }
        if moved { for f in fl where f.state == "park" { f.z = roofZ(f.at) } }
    }

    private func stepFlyers(_ now: Double, _ frameDt: Double) {
        followHubRoofs()
        let dt = jsMax(0, jsMin(frameDt, 0.1))
        for f in fl {
            if f.waiting { continue }
            if f.state == "park" {
                if !f.trail.isEmpty { f.trail.removeFirst() }
                if now > f.until {
                    if f.pendingFlight != nil { resumePending(f, now) }
                    else if f.cargo != 0 || f.work || (f.T != nil && !atHome(f)) {
                        if let to = nextDest(f, now) { go(f, to, now, f.cargo == 2) } else { f.until = now + 2000 }
                    }
                }
                continue
            }
            let previousX = f.x, previousY = f.y, previousH = f.h
            f.phase += dt
            if f.state == "up" {
                f.z = f.startZ + (f.cz - f.startZ) * Flight.settle(f.phase / f.riseDuration)
                if f.phase >= f.riseDuration { f.z = f.cz; f.state = "cruise"; f.phase = 0 }
            } else if f.state == "cruise" {
                let route = f.route!, u = jsMin(1, f.phase / route.duration), p = Flight.sample(route, u)
                f.x = p.x; f.y = p.y; f.h = p.heading; f.z = p.z
                if abs(cos(f.h)) > 0.3 { f.dir = cos(f.h) >= 0 ? 1 : -1 }
                if route.approach != 0 { f.descentDuration = route.duration }
                if u >= 1 {
                    f.x = f.to!.g.x; f.y = f.to!.g.y; f.sp = 0; f.phase = 0
                    if route.approach != 0 { f.z = roofZ(f.to!); arrive(f, now) } else { f.state = "hover" }
                }
            } else if f.state == "hover" {
                f.x = f.to!.g.x; f.y = f.to!.g.y; f.z = f.cz
                if f.phase >= 0.25 { f.state = "descend"; f.phase = 0; f.descentDuration = jsMax(0.9, (f.cz - roofZ(f.to!)) * 1.875 / 36) }
            } else if f.state == "descend" {
                f.x = f.to!.g.x; f.y = f.to!.g.y
                let u = f.phase / f.descentDuration
                f.z = f.cz + (roofZ(f.to!) - f.cz) * Flight.settle(u)
                if u >= 1 { arrive(f, now) }
            }
            // It leans into a turn and swings round to its new side instead of mirroring in a frame.
            let turn = f.state == "cruise" && dt != 0 ? jsAtan2(sin(f.h - previousH), cos(f.h - previousH)) / dt : 0
            f.bank += (jsMax(-1, jsMin(1, turn * 1.4)) - f.bank) * jsMin(1, dt * 5)
            if f.face == nil { f.face = f.dir }
            f.face! += jsMax(-dt * 4.5, jsMin(dt * 4.5, f.dir - f.face!))
            f.sp = dt != 0 ? jsHypot(f.x - previousX, (f.y - previousY) * 2) / dt : 0
            let tl = f.cargo != 0 ? 90 : 60
            if now - f.tt > 16 { f.tt = now; f.trail.append(SIMD3(f.x, f.y - f.z, f.dir)); if f.trail.count > tl { f.trail.removeFirst() } }
        }
        fl.removeAll { $0.gone }
    }

    // ---- cars ------------------------------------------------------------------------------------------------------------
    private func at(_ r: Road, _ s: Double) -> [Double] {
        var i = 1
        while i < r.cum.count - 1 && r.cum[i] < s { i += 1 }
        let a = r.p[i - 1], b = r.p[i], L = jsOr(r.cum[i] - r.cum[i - 1], 1), t = jsMax(0, jsMin(1, (s - r.cum[i - 1]) / L))
        return [a.x + (b.x - a.x) * t, a.y + (b.y - a.y) * t, (b.x - a.x) / L, (b.y - a.y) / L]
    }
    private func moveCars(_ dt: Double) {
        for i in cars.indices {
            var c = cars[i]
            let rr = RD[c.r], edge = jsMin(c.s, rr.len - c.s), k = 0.42 + 0.58 * jsMin(1, edge / 26)
            c.s += c.v * k * dt * c.dir
            let r = RD[c.r]
            if c.s < 0 || c.s > r.len {
                let e = c.s > r.len ? 1 : 0, q = e == 1 ? r.p[r.p.count - 1] : r.p[0], o = (ends[Self.endKey(q)] ?? []).filter { $0.0 != c.r }
                if !o.isEmpty { let n = o[Int(live.rand() * Double(o.count))]; c.r = n.0; c.s = n.1 != 0 ? RD[n.0].len : 0; c.dir = n.1 != 0 ? -1 : 1 }
                else { c.dir = -c.dir; c.s = jsMax(0, jsMin(r.len, c.s)) }
            }
            cars[i] = c
        }
    }
    private func drawCars() {
        g.globalCompositeOperation = .lighter
        for c in cars {
            let r = RD[c.r], o = r.c != nil && r.c != 0 ? 1.0 : 1.7
            let col = at(r, c.s)[3] * c.dir < 0 ? SIMD3<Double>(255, 60, 70) : SIMD3<Double>(255, 226, 180)
            var pts: [SIMD2<Double>] = []
            for i in stride(from: 5, through: 0, by: -1) {
                let q = at(r, jsMax(0, jsMin(r.len, c.s - c.dir * Double(i) * 2.6)))
                pts.append(SIMD2(q[0] - q[3] * c.dir * o, q[1] + q[2] * c.dir * o))
            }
            g.trail(pts, rgb(col, 1), 1.3)
            let p = pts[pts.count - 1]
            g.fillStyle = rgb(col, 1); g.beginPath(); g.arc(p.x, p.y, 1.05, 0, 7); g.fill()
        }
    }

    // ---- neon snakes: a line crawls along a roof edge, over to the next roofs, branches, then its tail eats it --------------
    private func nearRoofs(_ x: Double, _ y: Double, _ R: Double) -> [(e: Double, r: Roof)] {
        var o: [(e: Double, r: Roof)] = []
        let B = Int(ceil(R / 60))
        for i in -B...B { for j in -B...B {
            for r in RB[Self.rk(x + Double(i) * 60, y + Double(j) * 60)] ?? [] { let e = jsHypot(r.x - x, (r.y - y) * 1.5); if e < R { o.append((e, r)) } }
        } }
        return jsSorted(o) { $0.e - $1.e }
    }
    private func corner(_ r: Roof, _ x: Double, _ y: Double) -> Int {
        var b = 0, m = 1e9
        for i in 0..<4 { let e = jsHypot(r.p[i * 2] - x, r.p[i * 2 + 1] - y); if e < m { m = e; b = i } }
        return b
    }
    private func bolt(_ d: Int, _ now: Double, _ x: Double, _ y: Double, _ n: Int) {
        guard let first = nearRoofs(x, y, 90).first, d >= 0 && d < tint.count else { return }
        let col = tint[d]
        var seen: Set<Int> = [first.r.i], q: [(r: Roof, t: Double, c: SIMD2<Double>?)] = [(first.r, now, nil)], c = 0
        while !q.isEmpty && c < n && bolts.count < 260 {
            let a = q.removeFirst()
            c += 1
            let dur = rnd(850, 1350), st = a.c.map { corner(a.r, $0.x, $0.y) } ?? 0
            bolts.append(Bolt(r: a.r, t: a.t, col: col, dur: dur, hold: rnd(1300, 3200), st: st))
            var L = nearRoofs(a.r.x, a.r.y, 64).filter { !seen.contains($0.r.i) }
            if !v8Sort(&L, { _, _ in self.live.rand() - 0.5 }) { longRandomSorts += 1 }
            let b = 1 + (live.rand() < 0.5 ? 1 : 0) + (live.rand() < 0.12 ? 1 : 0)
            for v in L.prefix(b) {
                seen.insert(v.r.i)
                let k = corner(a.r, v.r.x, v.r.y), ox = a.r.p[k * 2], oy = a.r.p[k * 2 + 1], cl = rnd(260, 420)
                q.append((v.r, a.t + dur * rnd(0.5, 0.95) + cl, SIMD2(ox, oy)))
            }
        }
    }
    private func drawBolts(_ now: Double) {
        g.globalCompositeOperation = .lighter
        func line(_ b: Bolt, _ from: Double, _ to: Double) -> Bool {
            let w = b.r.p
            func P(_ i: Int) -> SIMD2<Double> { SIMD2(w[((b.st + i) % 4) * 2], w[((b.st + i) % 4) * 2 + 1]) }
            g.beginPath()
            var on = false
            for i in 0..<4 {
                let a = jsMax(from, Double(i)), c = jsMin(to, Double(i + 1))
                if c <= a { continue }
                let A = P(i), B = P(i + 1), fa = a - Double(i), fc = c - Double(i)
                let x0 = A.x + (B.x - A.x) * fa, y0 = A.y + (B.y - A.y) * fa, x1 = A.x + (B.x - A.x) * fc, y1 = A.y + (B.y - A.y) * fc
                if !on { g.moveTo(x0, y0); on = true }
                g.lineTo(x1, y1)
            }
            return on
        }
        for i in bolts.indices {
            let b = bolts[i]
            if b.r.depth == nil { b.r.depth = roofDepth(b.r.x, b.r.y) - 0.00001 }
            g.depth = b.r.depth!
            let col = b.col, dt = now - b.t
            if dt < 0 { continue }
            if !b.fired {
                bolts[i].fired = true
                sparks.append((b.r.d, b.r.x, b.r.y + 16, 72, now, b.dur + b.hold + 1400))
                cascade(b.r.d, now + 120, b.r.x, b.r.y + 14, 50, 7)
            }
            do {
                let a = jsMin(1, dt / 500) * jsMax(0, jsMin(1, (b.dur * 2 + b.hold - dt) / 900))
                let q = g.createRadialGradient(b.r.x, b.r.y + 6, 0, b.r.x, b.r.y + 6, 54)
                q.addColorStop(0, rgb(col, 0.13 * a)); q.addColorStop(1, rgb(col, 0))
                g.fillStyle = .gradient(q); g.beginPath(); g.ellipse(b.r.x, b.r.y + 6, 54, 38, 0, 0, 7); g.fill()
            }
            let head = jsMin(4, dt / b.dur * 4), tail = dt > b.dur + b.hold ? jsMin(4, (dt - b.dur - b.hold) / b.dur * 4) : 0
            if line(b, tail, head) { g.strokeStyle = rgb(col, 0.22); g.lineWidth = 3.6; g.stroke(); g.strokeStyle = rgb(col, 0.95); g.lineWidth = 1.3; g.stroke() }
        }
        bolts.removeAll { !(now - $0.t < $0.dur * 2 + $0.hold) }
        g.globalCompositeOperation = .sourceOver
    }

    // ---- arrival light: the receiving walls, a pulse up the receiving building, one ceiling per building ------------------
    private func beam(_ p: AqPad?, _ col: SIMD3<Double>, _ now: Double, _ strength: Double) {
        guard let p else { return }
        if let last = beamAt[ObjectIdentifier(p)], now - last.t < 1800 && strength <= last.s { return }
        beamAt[ObjectIdentifier(p)] = (p, now, strength)
        let building = buildingAt(p.g)
        beams.append(ArrivalBeam(walls: building.map { arrivalWalls(hubShape($0)) } ?? [], x: p.g.x, top: p.p.y, bot: p.g.y, building: building,
                                 col: col, t: now, strength: strength, rise: still ? 650 : 170, pulse: !still))
    }
    private func drawBeams(_ now: Double) {
        g.save(); g.globalCompositeOperation = .lighter
        let scales = Lighting.arrivalFrame(beams, now)
        for b in beams {
            let e = b.gain
            guard let building = b.building else { continue }
            let col = b.col   // growth.lightColour: the colour itself in the activity view
            _ = building
            for face in b.walls {
                g.depth = depth(face.layer) - 0.000002
                g.uplight(face.points, b.col, b.wall * scales[face.buildingId]!, face.gains)
                // Window pulse: a light front climbs the receiving walls from base to roof, its band fading downward.
                if b.pulseLight > 0 && face.buildingId == building.id {
                    let A = face.points[0], B = face.points[1], Cc = face.points[2], D = face.points[3], u = b.pulseU, lo = jsMax(0, u - 0.3)
                    func m(_ a: SIMD2<Double>, _ c: SIMD2<Double>, _ t: Double) -> SIMD2<Double> { SIMD2(a.x + (c.x - a.x) * t, a.y + (c.y - a.y) * t) }
                    g.depth = depth(face.layer) - 0.000003
                    g.uplight([m(A, D, u), m(B, Cc, u), m(B, Cc, lo), m(A, D, lo)], col, b.pulseLight * scales[face.buildingId]!, nil)
                }
            }
            let big = (b.strength ?? 0.6) >= 1, R = big ? 85.0 : 52
            g.depth = 0.945
            let q = g.createRadialGradient(b.x, b.bot, 0, b.x, b.bot, R)
            q.addColorStop(0, rgb(col, (big ? 0.6 : 0.32) * e)); q.addColorStop(1, rgb(col, 0))
            g.fillStyle = .gradient(q); g.beginPath(); g.ellipse(b.x, b.bot, R, R / 2, 0, 0, .pi * 2); g.fill()
        }
        beams.removeAll { !(now - $0.t < 2000) }
        g.restore()
    }

    // ---- landing as an event: flash, bloom, column, two rings, sparks, the container opening ------------------------------
    private func crateColour(_ f: AqFlyer) -> SIMD3<Double> {
        let c = Self.hexRgb(f.T?.p.colour) ?? tint[f.home ?? f.d]
        return SIMD3(jsRound(c.x + (255 - c.x) * 0.35), jsRound(c.y + (255 - c.y) * 0.35), jsRound(c.z + (255 - c.z) * 0.35))
    }
    private func landing(_ f: AqFlyer, _ p: AqPad, _ now: Double, _ kind: String) {
        let x = p.p.x, y = p.p.y, calm = still, s = Landing.scale(kind)
        var sp: [SIMD3<Double>] = []
        var i = calm ? 0 : kind == "delivery" ? 48 : 22
        while i > 0 {
            let a = frnd() * 6.283, v = (45 + frnd() * 75) * (0.7 + 0.3 * s)
            sp.append(SIMD3(cos(a) * v, sin(a) * v * 0.5, 12 + frnd() * 30)); i -= 1
        }
        let col = Self.hexRgb(f.T?.p.colour) ?? tint[f.cargo != 0 ? (f.home ?? f.d) : f.d]
        let e = LandingFX(x: x, y: y, depth: (p.depth ?? roofDepth(x, y)) - 0.000004, col: col, t: now, scale: s, kind: kind, calm: calm, sp: sp,
                          crate: kind == "delivery" && !calm ? crateColour(f) : nil)
        if recordLandings { landingLog.append((kind, now, x, y)) }
        landings = Landing.admit(landings, e, now)
    }
    // A soft isometric light pool as one quad (radial falloff in the shader), cheap enough for every spark.
    private func blob(_ x: Double, _ y: Double, _ R: Double, _ c: SIMD3<Double>, _ a: Double, _ sy: Double = 0.5) {
        if a <= 0.003 { return }
        g.save(); g.translate(x, y); g.scale(1, sy)
        let q = g.createRadialGradient(0, 0, 0, 0, 0, R)
        q.addColorStop(0, rgb(c, jsMin(1, a))); q.addColorStop(1, rgb(c, 0))
        g.fillStyle = .gradient(q); g.fillRect(-R, -R, R * 2, R * 2); g.restore()
    }
    private func drawLandings(_ now: Double) {
        if landings.isEmpty { return }
        Landing.frame(landings, now)
        g.save(); g.globalCompositeOperation = .lighter
        for e in landings {
            let dt = (now - e.t) / 1000, fade = e.fade == nil ? 1 : jsMax(0, 1 - (now - e.fade!) / 200), k = e.k * fade * e.scale * Self.landingGain
            let c = e.col, x = e.x, y = e.y, full = e.scale >= 1
            if dt < 0 || k <= 0 { continue }
            g.depth = e.depth
            // Bloom: up in 120 ms (400 ms calm), eases out over 1.2 s.
            let R = full ? 84.0 : 60, b = k * jsMin(1, dt / (e.calm ? 0.4 : 0.12)) * (1 - sm((dt - 0.15) / 1.2))
            blob(x, y, R, c, (e.calm ? 0.36 : 0.7) * b)
            if e.calm { continue }
            blob(x, y, R * 0.42, Self.lift(c, 0.3), 0.8 * b)
            if dt < 0.15 { let a = k * (1 - dt / 0.15); blob(x, y, full ? 64 : 40, Self.white, a); blob(x, y, full ? 20 : 14, Self.white, a) }
            // Column: shoots up in 0.18 s, holds to 0.15 s and fades by 0.65 s.
            if dt < 0.9 { blob(x, y - (full ? 70 : 40), full ? 75 : 50, c, 0.4 * k * jsMin(1, dt / 0.1) * (1 - sm(dt / 0.9)), 1) }
            if dt < 0.65 {
                let h = (full ? 150.0 : 90) * sm(dt / 0.18), a = k * (1 - sm((dt - 0.15) / 0.5))
                for (w, cc, o) in [(11.0, c, 0.6), (3.5, Self.white, 0.95)] {
                    let q = g.createLinearGradient(x, y, x, y - h)
                    q.addColorStop(0, rgb(cc, o * a)); q.addColorStop(1, rgb(cc, 0))
                    g.fillStyle = .gradient(q); g.beginPath(); g.moveTo(x - w, y); g.lineTo(x + w, y); g.lineTo(x + w * 0.35, y - h); g.lineTo(x - w * 0.35, y - h); g.closePath(); g.fill()
                }
            }
            // Two thick rings 0.15 s apart, each with a bright core and a white outline; each keeps its stroke profile.
            for o in [0.0, 0.15] {
                let age = dt - o
                if age < 0 || age >= 1 { continue }
                let r = 8 + (full ? 62.0 : 38) * (1 - (1 - age) * (1 - age)), a = k * (1 - age * age)
                for (w, cc, al, rr) in [(8.0, c, 0.45, 1.0), (2.4, Self.lift(c, 0.45), 1, 1), (0.8, Self.white, 0.7, 1.07)] {
                    g.strokeStyle = rgb(cc, al * a); g.lineWidth = w; g.beginPath(); g.ellipse(x, y, r * rr, r * rr / 2, 0, 0, .pi * 2); strokeMode(w > 2 && al < 0.5 ? 8 : 9)
                }
            }
            // Sparks fly out low with drag and fall back to the roof within 0.8 s.
            if dt < 0.8 {
                let D = (1 - exp(-3.2 * dt)) / 3.2, a = k * (1 - dt / 0.8)
                for s in e.sp {
                    let z = jsMax(0, s.z * dt - 70 * dt * dt), sx = x + s.x * D, sy = y + s.y * D - z
                    blob(sx, sy, 3.2, c, 0.5 * a)
                    g.fillStyle = rgb(Self.lift(c, 0.6), jsMin(1, a * 1.4)); g.beginPath(); g.arc(sx, sy, 0.75, 0, .pi * 2); g.fill()
                }
            }
            // Delivery: the container opens with a small light burst that rises out of it.
            if let crate = e.crate, dt < 0.6 {
                let a = k * (1 - dt / 0.6), cy = y - 3 - dt * 14
                blob(x, cy, 18, crate, 0.8 * a); blob(x, cy, 6, Self.white, a)
                g.strokeStyle = rgb(crate, 0.85 * a); g.lineWidth = 1; g.beginPath()
                for i in -2...2 {
                    let ang = -Double.pi / 2 + Double(i) * 0.38, l = 6 + 12 * sm(dt / 0.25)
                    g.moveTo(x + cos(ang) * 4, cy + sin(ang) * 4); g.lineTo(x + cos(ang) * l, cy + sin(ang) * l)
                }
                g.stroke()
            }
        }
        landings.removeAll { !(now - $0.t < 1400 && ($0.fade == nil || now - $0.fade! < 200)) }
        g.restore()
    }
    // Descent light: over the last second the thrusters throw a growing cone onto the pad (full with cargo, half without).
    private func descentLight(_ f: AqFlyer, _ px: Double, _ by: Double, _ z: Double, _ col: SIMD3<Double>) {
        if still { return }
        let left = (1 - f.phase / f.descentDuration) * f.descentDuration
        if left >= 1 { return }
        let k = sqrt(sm(1 - left)) * (f.cargo == 1 ? 1 : 0.5), P = f.to!.p, top = by + z * 0.2, w = 6 + 16 * k
        g.save(); g.depth = (f.to!.depth ?? -0.96) - 0.000004
        if P.y - top > 1 {
            for (ww, cc, o) in [(w, col, 0.6), (w * 0.35, Self.white, 0.8)] {
                let q = g.createLinearGradient(px, P.y, px, top)
                q.addColorStop(0, rgb(cc, o * k)); q.addColorStop(1, rgb(cc, 0))
                g.fillStyle = .gradient(q); g.beginPath(); g.moveTo(px - z * 0.1, top); g.lineTo(px + z * 0.1, top); g.lineTo(px + ww, P.y); g.lineTo(px - ww, P.y); g.closePath(); g.fill()
            }
        }
        blob(px, P.y, 10 + 30 * k, col, 0.9 * k); blob(px, P.y, 4 + 8 * k, Self.white, 0.9 * k)
        g.restore()
    }

    // ---- pads, alerts, taxis ---------------------------------------------------------------------------------------------
    private func drawPads(_ now: Double) {
        for P in LP {
            g.depth = P.depth!
            let w = P.w, cx = P.p.x, cy = P.p.y
            let q = [0, 2, 4, 6].map { SIMD2(cx + (w[$0] - cx) * 0.8, cy + (w[$0 + 1] - cy) * 0.8) }, b = !P.use.isEmpty ? 0.68 + 0.32 * sin(now / 260) : 0.42
            var pts = q
            if P.type == "D" {
                func mid(_ A: SIMD2<Double>, _ B: SIMD2<Double>) -> SIMD2<Double> { SIMD2((A.x + B.x) / 2, (A.y + B.y) / 2) }
                if P.e1 >= P.e2 { pts += [mid(q[0], q[1]), mid(q[3], q[2])] } else { pts += [mid(q[0], q[3]), mid(q[1], q[2])] }
            }
            g.fillStyle = rgb(tint[P.d], b)   // roofColour: the colour itself in the activity view
            for p in pts { g.beginPath(); g.arc(p.x, p.y, 0.75, 0, 7); g.fill() }
        }
    }
    private func glyph(question: Bool) {
        if question { g.arc(0, -6, 9, -Double.pi * 0.95, Double.pi * 0.32); g.lineTo(0, 6); g.moveTo(0, 14); g.lineTo(0, 14.2); return }
        for i in 0...8 { let a = Double.pi / 8 + Double(i) * Double.pi / 4; if i != 0 { g.lineTo(cos(a) * 16, sin(a) * 16) } else { g.moveTo(cos(a) * 16, sin(a) * 16) } }
        g.moveTo(-8, 0); g.lineTo(8, 0)
    }
    private func drawAlerts(_ now: Double) {
        g.save(); g.globalCompositeOperation = .lighter
        var n = 0.0
        for E in live.book.ordered {
            guard E.src == live.src, let hub = stageNamed(E.stage)?.hub, let kp = lotPad(hub) else { continue }
            n += 1
            // The tower's own colour; the glyph tells a question from a blocker. It stands on the hub's sign at its world
            // size, which stops shrinking where it would turn unreadable from afar; without a sign, over the pad.
            let ask = E.items.contains { $0.kind == "QUESTION" }
            let col = Self.hexRgb(displayColourHex(live.project(machine: hub.machine, stage: hub.stage, tag: "")?.colour ?? "")) ?? SIMD3(70, 235, 255)
            let up = jsMin(1, (now - E.t0) / 520), v = live.cameraView()
            let px = jsMax(live.camera.W / W, live.camera.H / H) * v.z, sign = hub.sign, y = kp.p.y
            let x = (sign.map { $0.x / px + v.x } ?? kp.p.x) + sin(now / 4300 + n) * 0.6 / jsMax(1, v.z)
            let cy = (sign.map { ($0.top - $0.icon / 2) / px + v.y } ?? y - 50) + sin(now / 2800 + n) * 1.2 / jsMax(1, v.z)
            let s = sign.map { $0.icon / px / 52 } ?? 1, fl = 0.88 + 0.12 * sin(now / 3400 + n)
            let q = g.createLinearGradient(0, y, 0, cy)
            q.addColorStop(0, rgb(col, 0.34 * up)); q.addColorStop(1, rgb(col, 0))
            g.fillStyle = .gradient(q); g.beginPath(); g.moveTo(kp.p.x - 5, y); g.lineTo(kp.p.x + 5, y); g.lineTo(x + 19 * s, cy); g.lineTo(x - 19 * s, cy); g.closePath(); g.fill()
            g.strokeStyle = rgb(col, 0.6 * up); g.lineWidth = 1; g.beginPath(); g.ellipse(kp.p.x, y, 9, 4.5, 0, 0, 7); g.stroke()
            g.save(); g.translate(x, cy); g.scale(s, s * up)
            g.strokeStyle = rgb(col, 0.6 * fl); g.lineWidth = 2
            let a = now / 900
            g.beginPath(); g.ellipse(0, 1, 25, 8, 0, a, a + 4.5); g.stroke()
            for (w, o) in [(13.0, 0.16), (8, 0.36), (4.4, 0.98)] {
                g.strokeStyle = o > 0.9 ? rgb(SIMD3(jsMin(255, col.x + 95), jsMin(255, col.y + 95), jsMin(255, col.z + 95)), fl) : rgb(col, o * fl)
                g.lineWidth = w; g.beginPath(); glyph(question: ask); g.stroke()
            }
            g.restore()
        }
        g.restore()
    }
    private func drawFlyer(_ f: AqFlyer, _ now: Double) {
        if f.waiting || f.gone { return }
        g.depth = f.state == "park" ? (f.slot?.depth ?? -0.96) - 0.00002 : -0.97
        let px = f.x, py = f.y - f.z, col = tint[f.cargo != 0 ? (f.home ?? f.d) : f.d], air = f.state != "park"
        let z = Self.cargoPx[f.kind % 3] * (0.9 + 0.22 * f.y / H), TH = Self.thrust[f.kind % 6], T = f.trail, n = T.count
        let by = py - (air ? 0 : z * 0.05), bright = Self.lift(Self.drone[f.kind % 6], 0.12)
        g.globalCompositeOperation = .lighter
        // Flying it stands out from a busy city: a strong halo, a bright trail and an outline. Parked it sits calm in a slow ring.
        if !air {
            let beat = still ? 0.8 : 0.65 + 0.35 * sin(now / 900 + f.ph), R = z * 0.68
            blob(px, py, z * 1.05, bright, 0.34 * beat)
            g.strokeStyle = rgb(bright, 0.9 * beat); g.lineWidth = 1.8; g.beginPath(); g.ellipse(px, py, R, R / 2, 0, 0, .pi * 2); strokeMode(9)
        }
        do {
            let R = z * (air ? 0.95 : 0.62), cy = by + z * 0.2, q = g.createRadialGradient(0, 0, 0, 0, 0, 1)
            for (o, a) in [(0.0, 0.24), (0.2, 0.19), (0.42, 0.11), (0.65, 0.05), (0.85, 0.015), (1, 0)] { q.addColorStop(o, rgb(air ? bright : col, a * (air ? 2.4 : 0.55))) }
            g.save(); g.translate(px, cy); g.scale(R, R * 0.5); g.fillStyle = .gradient(q); g.beginPath(); g.arc(0, 0, 1, 0, 7); g.fill(); g.restore()
        }
        if (f.state == "descend" || f.state == "cruise" && (f.route?.approach ?? 0) != 0) && f.to != nil { descentLight(f, px, by, z, col) }
        for t in TH {
            let ox = t.x * z, oy = t.y * z
            if air && n > 2 {
                let pts = T.map { SIMD2($0.x + ox * $0.z, $0.y + oy) }
                g.trail(pts, rgb(bright, 0.4), 3 + z * 0.2); g.trail(pts, rgb(bright, 1), 1.6 + z * 0.07)
            }
        }
        g.globalCompositeOperation = .sourceOver
        let face = f.face ?? f.dir, side = abs(face) < 0.08 ? (jsOr(face, 1) < 0 ? -1 : 1) * 0.08 : face
        let image = Self.images[f.kind % Self.images.count]
        g.save(); g.translate(px, by); g.rotate(f.bank * 0.16); g.scale(side, 1)
        if f.cargo == 1 { drawCargo(f, 0, z * 0.2, z) }
        g.drawImage(image, -z / 2, -z / 2, z, z)
        if air { (g as? PainterExtras)?.drawImageOutline(image, -z / 2, -z / 2, z, z, rgb(bright, 1)) }
        g.restore()
    }
    // The delivery container hangs under the taxi while loaded, inside the taxi's own transform: it turns and leans with it.
    private func drawCargo(_ f: AqFlyer, _ x: Double, _ y: Double, _ z: Double) {
        let c = crateColour(f), L = z * 0.13, Wd = z * 0.06, h = z * 0.1
        let top = [SIMD2(x - L - Wd, y - L / 2 + Wd / 2), SIMD2(x + L - Wd, y + L / 2 + Wd / 2), SIMD2(x + L + Wd, y + L / 2 - Wd / 2), SIMD2(x - L + Wd, y - L / 2 - Wd / 2)]
        func down(_ p: SIMD2<Double>) -> SIMD2<Double> { SIMD2(p.x, p.y + h) }
        g.globalCompositeOperation = .sourceOver; g.strokeStyle = rgb(c, 0.7); g.lineWidth = 0.5; g.beginPath()
        for p in [top[0], top[2]] { g.moveTo(p.x, p.y - z * 0.07); g.lineTo(p.x, p.y) }
        g.stroke()
        func face(_ pts: [SIMD2<Double>], _ a: SIMD3<Double>) {
            g.fillStyle = rgb(a, 1); g.beginPath()
            for (i, p) in pts.enumerated() { if i != 0 { g.lineTo(p.x, p.y) } else { g.moveTo(p.x, p.y) } }
            g.closePath(); g.fill()
        }
        func shade(_ k: Double) -> SIMD3<Double> { SIMD3((c.x * k).rounded(.towardZero), (c.y * k).rounded(.towardZero), (c.z * k).rounded(.towardZero)) }
        face([top[0], top[1], down(top[1]), down(top[0])], shade(0.62)); face([top[1], top[2], down(top[2]), down(top[1])], shade(0.82)); face(top, c)
    }

    // ---- the frame ---------------------------------------------------------------------------------------------------------
    /// runtime.js `(/claude/i.test(engine) ? 3 : 0) + modelTier(model)`, cached by the strings: the regexes run once per
    /// engine/model pair, not per cab per frame. ponytail: unbounded, but a hub has a handful of engine/model pairs.
    private var kinds: [String: Int] = [:]
    private func cabKind(engine: String, model: String) -> Int {
        let key = engine + "\u{0}" + model
        if let k = kinds[key] { return k }
        let tierRe = { (p: String) in model.range(of: p, options: [.regularExpression, .caseInsensitive]) != nil }
        let k = (engine.range(of: "claude", options: .caseInsensitive) != nil ? 3 : 0) + (tierRe("haiku|mini|flash|lite|fast") ? 0 : tierRe("astra|opus|fable|pro\\b") ? 2 : 1)
        kinds[key] = k
        return k
    }
    func update(now: Double, dt: Double) {
        for i in 0..<N { heat[i] = live.model.heat(names[i].lowercased()) }
        var seen = Set<String>()
        for c in live.cabMap {
            seen.insert(c.key)
            let home = stageNamed(c.stage)?.hub?.district
            let d = max(0, names.firstIndex(of: (home?.isEmpty == false ? home! : "core").uppercased()) ?? -1)
            let kind = cabKind(engine: c.engine, model: c.model ?? "")
            let T = territory(c.machine, c.machine == live.src ? live.project(machine: c.machine, stage: c.stage, tag: "") : nil)
            var f = fl.first { $0.key == c.key }
            if f == nil {
                let h = T.map { $0.home[Int(live.rand() * Double($0.home.count))] }
                let n = mkRaw(d, kind, h ?? anyPad(d))
                n.real = true; n.worker = c.key; n.key = c.key; n.role = c.role; n.T = T
                placeAt(n, slotFor(n, h.map { toward($0, T) } ?? n.at.target))
                if T != nil && atHome(n) { n.homePad = n.slot!.par }
                fl.append(n); f = n
            }
            let t = f!
            if t.cargo == 0 { t.T = T }
            if kind != t.kind && t.state == "park" { freeSlot(t); t.kind = kind; placeAt(t, slotFor(t, t.T != nil ? homeTarget(t) : t.at.target)) }
            if t.waiting { placeAt(t, slotFor(t, t.T != nil ? homeTarget(t) : t.at.target)) }
            t.stage = c.stage; t.machine = c.machine; t.work = c.working == true; t.leave = c.leaving
            if !t.leave { t.gone = false }
        }
        for f in fl where f.real && !seen.contains(f.key ?? "") { f.leave = true; if f.state == "park" { freeSlot(f); f.gone = true } }
        var i = 0
        while i < queue.count {
            let j = queue[i]
            if launch(j, now) { queue.remove(at: i) } else if now - j.t > 30000 { spark(j.d, now); queue.remove(at: i) } else { i += 1 }
        }
        rings.removeAll { !(now - $0.t < 1000) }; sparks.removeAll { !(now - $0.t < $0.life) }
        moveCars(dt)
        var counts = [Int](repeating: 0, count: traffic.count)
        for c in cars { counts[RD[c.r].gpuId] = (counts[RD[c.r].gpuId] + 1) & 0xFFFF }
        Lighting.updateRoadTraffic(&traffic, counts, sim.roadLengths, dt)
        stepFlyers(now, dt)
        live.updateWindows(now: now, dt: dt, heat: heat)
        flare *= pow(0.5, dt / 1.3)
        for f in fl { if let key = f.worker { let p = live.world(f.x, f.y, f.z); live.moveCab(key, x: p.x, y: p.y, z: p.z); cabFlyer[key] = f } }
    }

    /// main.js `hubHeights`: `wallsFn = createArrivalWalls(S.buildings.map(hubShape))` after a hub's clearance changed.
    func rebuildArrivalWalls() { arrivalWalls = ArrivalWalls(buildings: sim.buildings.map(hubShape)) }

    func draw(now: Double, painter: PainterAPI) {
        g = painter
        g.reset(); g.depth = 0.915
        drawCars()
        g.globalCompositeOperation = .sourceOver
        drawPads(now)
        let calm = still
        for i in rings.indices {
            let r = rings[i], age = (now - r.t) / 1000
            if age < 0 || age > 1 { continue }
            let R = calm ? (r.big ? 24.0 : 12) : 8 + age * (r.big ? 64 : 30), c = tint[r.d], a = r.big ? 0.85 : 0.45
            if r.depth == nil { rings[i].depth = roofDepth(r.x, r.y) }
            g.depth = rings[i].depth! - 0.000003
            let q = g.createRadialGradient(r.x, r.y, 0, r.x, r.y, R)
            q.addColorStop(0, rgb(c, a * (1 - age))); q.addColorStop(1, rgb(c, 0))
            g.fillStyle = .gradient(q); g.beginPath(); g.ellipse(r.x, r.y, R, R * 0.5, 0, 0, .pi * 2); g.fill()
            if r.big {
                g.strokeStyle = rgb(c, 0.8 * (1 - age)); g.lineWidth = 1.4; g.beginPath(); g.ellipse(r.x, r.y, R * 1.05, R * 0.525, 0, 0, .pi * 2); g.stroke()
                if !calm && age < 0.3 {
                    let k = 1 - age / 0.3, w = g.createRadialGradient(r.x, r.y, 0, r.x, r.y, 20)
                    w.addColorStop(0, rgb(Self.white, 0.95 * k)); w.addColorStop(1, rgb(Self.white, 0))
                    g.fillStyle = .gradient(w); g.beginPath(); g.ellipse(r.x, r.y, 20, 10, 0, 0, .pi * 2); g.fill()
                }
            }
        }
        drawBolts(now)
        g.depth = -0.98
        drawBeams(now); drawLandings(now); drawAlerts(now)
        for f in jsSorted(fl, { ($0.y - $0.z) - ($1.y - $1.z) }) { drawFlyer(f, now) }
    }
}
