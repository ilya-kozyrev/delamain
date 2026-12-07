// The baked city (METAL-PORT.md, section 2.2): city.bin holds the GPU buffers byte for byte as the browser builds them,
// sim.json the tables the simulation reads. Both are written by metal/bake.mjs at build time from the real main.js.
//
// The sim.json types below are frozen (S2's first commit): S4-S7 decode them. A change is a version bump in bake.mjs and
// here, never an edit in place. Coordinates are the source's 1800x780 scene pixels, y down; colours 0...255 unless noted.
import Foundation
import Metal

// ---- sim.json ----------------------------------------------------------------------------------------------------------
struct SimData: Decodable {
    static let version = 2   // 2: `ads` (S7)
    let version: Int
    /// sha256 of each input file, by name: the bake's provenance.
    let sources: [String: String]
    let w: Double, h: Double, maxLayer: Double
    let projection: SimProjection
    /// The plaza (hologram centre) and the hero point of scene.json.
    let sq: [Double], hero: [Double]
    /// main.js `owner`: the owner tower's roof point.
    let owner: [Double]
    /// scene.json `owners` as an array: index = layer, value = building id, -1 = none.
    let owners: [Int]
    /// Layers of the signs, which keep their colour when a district is tinted.
    let signLayers: [Int]
    /// scene.json `buildings`; `id` equals the index.
    let buildings: [SimBuilding]
    /// growth.js `fixed`: buildings that carry a pad of scene.json and never lift by district level.
    let fixedBuildings: [Int]
    /// scene.json `pads` (1156), as objects.
    let pads: [SimScenePad]
    /// scene.json `prototypeRoofs` (= live-data `roofs`): 8 corner coordinates and the district, 9 numbers each.
    let prototypeRoofs: [[Double]]
    /// scene.json `prototypePads` (= live-data `pads`).
    let prototypePads: [SimPad]
    /// main.js `roofFaces` reduced to the centre of the face and its layer: [cx, cy, layer]. `roofDepth(x, y)` is
    /// `depth(layer + 0.25)` of the nearest centre (plain hypot, first one wins a tie).
    let roofFaces: [[Double]]
    /// main.js `padSites` (api.stats.landingPads): the 58 landing pads of the pilot city.
    let landingPads: [SimLandingPad]
    /// api.roadPaths: the 165 avenues and collectors, rounded, in scene space; `c` 0 = avenue, 1 = collector.
    let roadPaths: [SimRoadPath]
    /// api.streetPaths: all 308 roads, rounded, in scene space.
    let streetPaths: [SimRoadPath]
    /// main.js `roadLengths`, by gpuId (0 for streets).
    let roadLengths: [Double]
    /// api.shore: the smoothed land contours.
    let shore: [[[Double]]]
    /// main.js `windows` in instance order (6333): the 2585 facade windows, then the 3748 optional ones.
    let windows: [SimWindow]
    /// live-data `names` and `tints` of the 9 districts.
    let districtNames: [String]
    let districtTints: [[Double]]
    /// live-data `wins` and `kwins`: 8 corner coordinates each.
    let liveWins: [[Double]]
    let liveKwins: [[Double]]
    /// growth-plots.json `plots`: the link between /city plot ids and buildings.
    let plots: [SimPlot]
    /// scene.json `ads`: the 11 ad quads (4 corners each); district-work.js leaves the facade windows they cover out. Version 2.
    let ads: [[[Double]]]

    /// main.js `depth(layer)`.
    func depth(_ layer: Double) -> Double { 0.75 - 1.5 * layer / maxLayer }
}

struct SimProjection: Decodable { let ox: Double, oy: Double, g: Double, center: [Double] }

struct SimSurface: Decodable {
    let kind: String          // "wall" or "roof"
    let points: [[Double]]    // 4 corners
    let layer: Double
}

struct SimBuilding: Decodable {
    let id: Int
    let kind: String          // "b", "hero", "land", "n:..."
    let ground: [Double]
    let surfaces: [SimSurface]
}

/// scene.json `pads[i]` = [x, y, d, kind, h, [gx, gy], kid].
struct SimScenePad: Decodable { let x: Double, y: Double, d: Int, kind: String, h: Double, g: [Double], kid: Int }

/// live-data `pads[i]`.
struct SimPad: Decodable { let p: [Double], g: [Double], d: Int, k: String, h: Double, kid: Int }

struct SimLandingPad: Decodable {
    let district: Int
    let type: String          // "S", "M" or "D"
    let source: [Double], roof: [Double]
    let quad: [[Double]]
    let layer: Double
}

struct SimRoadPath: Decodable { let gpuId: Int; let c: Int?; let p: [[Double]] }

struct SimWindow: Decodable {
    let quad: [[Double]]      // q0...q3
    let rgb: [Double]
    let layer: Double
    let district: Int
    let optional: Bool        // from scene.json `optional`
    let key: Bool             // a key window (live-data kwins)
}

struct SimPlot: Decodable {
    let id: Int
    let building: Int?
    let ground: [Double]
    let footprint: [[Double]]
}

// ---- city.bin ----------------------------------------------------------------------------------------------------------
/// The section table of city.bin. Header: "DLMC", u32 version, u32 section count, u32 reserved, 7 x 32-byte SHA-256 of
/// the inputs (CityBin.inputs order; version 2 added hologram.js); then per section {name[16], offset u64, length u64, stride u32, count u32};
/// sections aligned to 16 bytes, little-endian.
struct CityBin {
    static let magic = "DLMC", version: UInt32 = 2
    static let inputs = ["scene.json", "growth-plots.json", "live-data.json", "main.js", "growth.js", "vendor/earcut.js", "hologram.js"]
    /// name: stride. bake.mjs writes exactly these; a missing section or another stride is a format change.
    static let strides: [String: Int] = [
        "terrain": 24, "city": 24, "cityLift": 8, "roads": 36, "reflect": 40, "fog": 32, "winQuad": 8,
        "winInst": 28, "winState0": 16, "winTiming": 12, "winLift": 16, "ads": 20, "adMeta": 8, "holo": 8,
    ]
    static let headerBytes = 16 + 32 * inputs.count, entryBytes = 40

    struct Section { let offset: Int, length: Int, stride: Int, count: Int }
    let data: Data
    let sections: [String: Section]
    let sha256: [String: String]

    init(url: URL) throws {
        try self.init(data: Data(contentsOf: url, options: .alwaysMapped))
    }

    init(data: Data) throws {
        self.data = data
        func u32(_ at: Int) throws -> Int {
            guard at + 4 <= data.count else { throw SceneError("city.bin is truncated") }
            return Int(data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: at, as: UInt32.self).littleEndian })
        }
        func u64(_ at: Int) throws -> Int {
            guard at + 8 <= data.count else { throw SceneError("city.bin is truncated") }
            return Int(data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: at, as: UInt64.self).littleEndian })
        }
        guard data.count >= CityBin.headerBytes, String(decoding: data.prefix(4), as: UTF8.self) == CityBin.magic else {
            throw SceneError("city.bin: not a DLMC file")
        }
        let version = try u32(4)
        guard version == CityBin.version else { throw SceneError("city.bin: version \(version), this saver reads \(CityBin.version); rebuild") }
        let count = try u32(8)
        var hashes: [String: String] = [:]
        for (i, name) in CityBin.inputs.enumerated() {
            hashes[name] = data[(16 + i * 32)..<(16 + i * 32 + 32)].map { String(format: "%02x", $0) }.joined()
        }
        sha256 = hashes
        var table: [String: Section] = [:]
        for i in 0..<count {
            let at = CityBin.headerBytes + i * CityBin.entryBytes
            guard at + CityBin.entryBytes <= data.count else { throw SceneError("city.bin is truncated") }
            let name = String(decoding: data[at..<(at + 16)].prefix { $0 != 0 }, as: UTF8.self)
            let s = Section(offset: try u64(at + 16), length: try u64(at + 24), stride: try u32(at + 32), count: try u32(at + 36))
            guard s.offset % 16 == 0, s.offset + s.length <= data.count, s.stride * s.count == s.length else {
                throw SceneError("city.bin: section \(name) is malformed")
            }
            table[name] = s
        }
        for (name, stride) in CityBin.strides {
            guard let s = table[name] else { throw SceneError("city.bin: no section \(name)") }
            guard s.stride == stride else { throw SceneError("city.bin: section \(name) has stride \(s.stride), want \(stride)") }
        }
        for name in ["winInst", "winState0", "winTiming", "winLift"] where table[name]!.count != CityCounts.windows {
            throw SceneError("city.bin: \(name) has \(table[name]!.count) windows, want \(CityCounts.windows)")
        }
        guard table["cityLift"]!.count == table["city"]!.count else { throw SceneError("city.bin: cityLift does not match city") }
        sections = table
    }

    func count(_ name: String) -> Int { sections[name]?.count ?? 0 }

    func bytes<T>(_ name: String, as: T.Type) -> [T] {
        guard let s = sections[name] else { return [] }
        return data.withUnsafeBytes { raw in
            (0..<(s.length / MemoryLayout<T>.stride)).map { raw.loadUnaligned(fromByteOffset: s.offset + $0 * MemoryLayout<T>.stride, as: T.self) }
        }
    }

    func buffer(_ name: String, device: MTLDevice) throws -> MTLBuffer {
        guard let s = sections[name] else { throw SceneError("city.bin: no section \(name)") }
        let b = data.withUnsafeBytes { device.makeBuffer(bytes: $0.baseAddress! + s.offset, length: max(s.length, 16), options: .storageModeShared) }
        guard let b else { throw SceneError("no Metal buffer for \(name)") }
        b.label = name
        return b
    }
}

struct SceneError: Error, CustomStringConvertible {
    let description: String
    init(_ d: String) { description = d }
}

/// One ad quad: which texture set and which slot of the four the frame clock picks.
struct AdMeta { let tall: Bool, index: Int }

/// The static city on the GPU, loaded once per process.
final class StaticCity {
    let terrain, city, cityLift, roads, reflect, fog, winQuad, winInst, winState0, winTiming, winLift, ads: MTLBuffer
    let counts: [String: Int]
    let adMeta: [AdMeta]
    let holoCenter: SIMD2<Float>
    /// The initial window state (`live.baseState` before any update): rgb + life per window, as the browser's stateData.
    let baseWindowState: [Float]

    init(bin: CityBin, device: MTLDevice) throws {
        terrain = try bin.buffer("terrain", device: device); city = try bin.buffer("city", device: device)
        cityLift = try bin.buffer("cityLift", device: device); roads = try bin.buffer("roads", device: device)
        reflect = try bin.buffer("reflect", device: device); fog = try bin.buffer("fog", device: device)
        winQuad = try bin.buffer("winQuad", device: device); winInst = try bin.buffer("winInst", device: device)
        winState0 = try bin.buffer("winState0", device: device); winTiming = try bin.buffer("winTiming", device: device)
        winLift = try bin.buffer("winLift", device: device); ads = try bin.buffer("ads", device: device)
        counts = bin.sections.mapValues { $0.count }
        adMeta = bin.bytes("adMeta", as: SIMD2<UInt32>.self).map { AdMeta(tall: $0.x != 0, index: Int($0.y)) }
        holoCenter = bin.bytes("holo", as: SIMD2<Float>.self).first ?? .zero
        baseWindowState = bin.bytes("winState0", as: Float.self)
        guard adMeta.count * 6 == bin.count("ads") else { throw SceneError("city.bin: adMeta does not match ads") }
    }

    /// Loads city.bin and sim.json from a directory (the bundle's Resources, or a build directory for metal-frame).
    static func load(from dir: URL, device: MTLDevice) throws -> (StaticCity, CityBin) {
        let bin = try CityBin(url: dir.appendingPathComponent("city.bin"))
        return (try StaticCity(bin: bin, device: device), bin)
    }
}

extension SimData {
    /// JSONDecoder off the main thread, as section 2.2 asks; `ponytail`: binary sections if this takes over 300 ms.
    static func load(from dir: URL) throws -> SimData {
        let data = try Data(contentsOf: dir.appendingPathComponent("sim.json"), options: .alwaysMapped)
        let sim = try JSONDecoder().decode(SimData.self, from: data)
        guard sim.version == SimData.version else { throw SceneError("sim.json: version \(sim.version), want \(SimData.version)") }
        return sim
    }
}
