// The live city's rare windows (METAL-PORT.md, section 3.7; slice S4): live.js `updateWindows` and `cascade` and the
// tower windows `prepare` seeds, writing the 6333-window state the window pass draws. Same calls of `live.rand()` in the
// same order as the page, Double arithmetic, Float storage like the page's Float32Array.
// PORTED_FROM viz/assets/gl/live.js sha256:f2de5fc37925e06ff87242fca1b3c71e80f8ecd6962f171a5dc3b82fa34b5977
import Foundation

/// Window data that does not fit together: the saver goes to its fallback instead of trapping on an index.
enum LiveWindowsError: Error, CustomStringConvertible {
    case baseTooShort(needed: Int, got: Int)
    case districtsTooShort(needed: Int, got: Int)
    case badWindow(index: Int, count: Int)
    var description: String {
        switch self {
        case let .baseTooShort(needed, got): return "window state has \(got) floats, the scene needs \(needed) ((windows + wins + kwins) * 4)"
        case let .districtsTooShort(needed, got): return "scene.json optional has \(got) districts, live-data wins needs \(needed)"
        case let .badWindow(index, count): return "live-data wins[\(index)] has \(count) numbers, needs 6"
        }
    }
}

final class LiveWindows {
    struct Pulse { var index: Int; var t: Double; var life: Double; var color: SIMD3<Double> }
    struct TowerWindow { var on: Bool; var color: SIMD3<Double>; var until: Double }

    let base: [Float]                 // `baseState`: main.js's initial window state (city.bin `winState0`)
    let offset: Int                   // `gpu.baseWindowCount`: scene.json `windows`, before the optional ones
    let centres: [SIMD2<Double>]      // `windowCentres` of live-data `wins`
    let districts: [Int]              // scene.json `optional[i][3]`
    let tints: [SIMD3<Double>]        // live-data `tints`, 0...255
    let ordinaryRate: Double          // `ordinaryWindowRate`
    private(set) var state: [Float]
    private(set) var pulses: [Pulse] = []
    private(set) var towers: [TowerWindow] = []
    private let rand: () -> Double

    /// The tail of live.js `prepare`: `ordinaryWindowRate`, then `towerStates` (three draws each), at `now` on the performance clock.
    /// Throws before the first `rand()` draw when the arrays are shorter than the indices `update` and `cascade` use.
    init(base: [Float], offset: Int, wins: [[Double]], kwinCount: Int, districts: [Int], tints: [SIMD3<Double>], now: Double, rand: @escaping () -> Double) throws {
        let needed = (offset + wins.count + kwinCount) * 4
        guard offset >= 0, kwinCount >= 0, base.count >= needed else { throw LiveWindowsError.baseTooShort(needed: needed, got: base.count) }
        guard districts.count >= wins.count else { throw LiveWindowsError.districtsTooShort(needed: wins.count, got: districts.count) }
        if let i = wins.firstIndex(where: { $0.count < 6 }) { throw LiveWindowsError.badWindow(index: i, count: wins[i].count) }
        self.base = base; self.offset = offset; self.districts = districts; self.tints = tints; self.rand = rand
        state = base
        centres = wins.map { SIMD2(($0[0] + $0[4]) / 2, ($0[1] + $0[5]) / 2) }
        let n = Double(wins.count)
        let sum = wins.reduce(0.0) { $0 + max(0.03, 1 - jsHypot(($1[0] + $1[4]) / 2 - 900, (($1[1] + $1[5]) / 2 - 430) * 1.3) / 600) }
        ordinaryRate = 26 / n * sum / n
        let rate = ordinaryRate
        towers = (0..<kwinCount).map { _ in
            let on = rand() < 0.3
            let color: SIMD3<Double> = rand() < 0.7 ? SIMD3(173, 217, 235) : SIMD3(235, 208, 175)
            return TowerWindow(on: on, color: color, until: now - log(max(0.00001, rand())) / rate * 1000)
        }
    }

    private func put(_ c: SIMD3<Double>, at k: Int) {
        state[k] = Float(c.x / 255); state[k + 1] = Float(c.y / 255); state[k + 2] = Float(c.z / 255); state[k + 3] = 1
    }

    /// live.js `updateWindows(now, dt, heat)`: ordinary windows wake about 26 times a second, pulses light their windows,
    /// tower windows follow the districts' mean heat.
    func update(now: Double, dt: Double, heat: [Double]) {
        state = base
        for i in 0..<centres.count { state[(offset + i) * 4 + 3] = 0 }
        var n = 26 * dt
        while n > 0 {
            if rand() < n {
                let index = Int(rand() * Double(centres.count)), p = centres[index]
                let alive = max(0.03, 1 - jsHypot(p.x - 900, (p.y - 430) * 1.3) / 600)
                if rand() < alive {
                    let life = 350 + rand() * 1550
                    pulses.append(Pulse(index: index, t: now, life: life, color: rand() < 0.72 ? SIMD3(255, 190, 120) : SIMD3(170, 230, 255)))
                }
            }
            n -= 1
        }
        pulses.removeAll { !(now - $0.t < $0.life) }
        for p in pulses where now >= p.t {
            let k = (offset + p.index) * 4
            if base[k + 3] == 0 { continue }
            put(p.color, at: k)
        }
        let rate = min(1, 0.3 + heat.reduce(0, +) / Double(heat.count) * 1.4)
        for i in 0..<towers.count {
            if now > towers[i].until {
                towers[i].on = rand() < rate
                towers[i].until = now - log(max(0.00001, rand())) / ordinaryRate * 1000
            }
            let k = (offset + centres.count + i) * 4
            if base[k + 3] == 0 { continue }
            put(towers[i].on ? towers[i].color : SIMD3(30, 34, 62), at: k)
        }
    }

    /// live.js `cascade(d, now, x, y, R, n)`: up to `count` windows of district `d` around (x, y) light in a wave.
    func cascade(district d: Int, now: Double, x: Double, y: Double, radius R: Double, count: Int) {
        var list: [(dist: Double, index: Int, order: Int)] = []
        for i in 0..<centres.count {
            if districts[i] != d { continue }
            let p = centres[i], dist = jsHypot(p.x - x, (p.y - y) * 1.2)
            if dist < R { list.append((dist + rand() * R * 0.35, i, list.count)) }
        }
        list.sort { $0.dist != $1.dist ? $0.dist < $1.dist : $0.order < $1.order }   // Array.sort is stable in V8
        let stride = max(1, Double(list.count) / Double(count))
        var i = 0.0, k = 0
        while i < Double(list.count) && k < count && pulses.count < 700 {
            let entry = list[Int(i)]
            let life = 1400 + rand() * 5600
            let color = rand() < 0.55 && d >= 0 && d < tints.count ? tints[d] : SIMD3(255, 186, 110)
            pulses.append(Pulse(index: entry.index, t: now + entry.dist * 7, life: life, color: color))
            i += stride; k += 1
        }
    }
}
