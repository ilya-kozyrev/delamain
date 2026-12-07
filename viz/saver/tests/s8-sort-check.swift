// s8-sort-check: the saver's v8Sort (Aquarium.swift) against Chrome's own Array.prototype.sort (s8-sort-check.cjs) with a random
// comparator, as the page's bolts sort: n = 2...80 × 40 seeds, the number of comparator calls and the resulting order. S5's
// parity compares Swift with Node and an emulation of Chrome's short sort (s5-sim-parity.mjs); this is the check on Chrome itself
// (review-metal-s8, D-METAL-014). Build: swiftc ... saver/*.swift saver/metal/*.swift saver/tests/s8-sort-check.swift (s8-offscreen.sh)
struct SortCheckRand { var s: UInt32
    mutating func next() -> Double { s = s &+ 0x6D2B79F5; var t = s; t = (t ^ (t >> 15)) &* (t | 1); t ^= t &+ ((t ^ (t >> 7)) &* (t | 61)); return Double(t ^ (t >> 14)) / 4294967296.0 } }

@main
enum S8SortCheck {
    static func main() {
        for n in 2...80 { for seed in 1...40 {
            var r = SortCheckRand(s: UInt32(seed * 7919 + n)), calls = 0, a = Array(0..<n)
            _ = v8Sort(&a) { _, _ in calls += 1; return r.next() - 0.5 }
            print("\(n),\(seed),\(calls),\(a.map(String.init).joined(separator: " "))")
        } }
    }
}
