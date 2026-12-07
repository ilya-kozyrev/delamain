// The contracts between the slices of the Metal port (viz/saver/METAL-PORT.md, section 3.10).
// Frozen after S1: S2-S7 are written against this file in parallel, so a slice implements these types in its own file
// and does not edit this one. A contract that turns out to be wrong is a question for the hub, not a local fix.
//
// Conventions: `now` is milliseconds on the CityRuntime clock (section 3.1), `dt` is seconds, scene coordinates are the
// source's 1800x780 pixels with y down, colours are 0...1 unless a comment says otherwise.
import CoreGraphics
import Metal
import QuartzCore

/// The sizes of the per-frame arrays. S2 checks them against city.bin.
enum CityCounts {
    static let windows = 6333, roads = 308, buildings = 3937
    static let painterMaxVertices = 209_715   // painter.js: 2 097 152 floats, 10 per vertex
}

// ---- painter.js ------------------------------------------------------------------------------------------------------
struct PaintColor: Equatable {
    var r, g, b, a: Double
    init(_ r: Double, _ g: Double, _ b: Double, _ a: Double = 1) { self.r = r; self.g = g; self.b = b; self.a = a }
}

/// `createRadialGradient` / `createLinearGradient`. As in painter.js the gradient captures the transform at creation
/// and only the most opaque stop's colour is used.
final class PaintGradient {
    enum Kind: Int { case radial = 1, linear = 2 }   // painter modes 1 and 2
    let kind: Kind
    let x, y, r, x1, y1: Double
    let matrix: [Double]   // the six values of the current transform: a, b, c, d, e, f
    private(set) var stops: [(t: Double, colour: PaintStyle)] = []
    init(kind: Kind, x: Double, y: Double, r: Double, x1: Double, y1: Double, matrix: [Double]) {
        self.kind = kind; self.x = x; self.y = y; self.r = r; self.x1 = x1; self.y1 = y1; self.matrix = matrix
    }
    func addColorStop(_ t: Double, _ colour: PaintStyle) { stops.append((t, colour)) }
}

/// The three forms painter.js `color()` accepts: a CSS string, an array, a gradient object.
enum PaintStyle {
    case css(String)
    case rgba(PaintColor)
    case gradient(PaintGradient)
}

enum PaintComposite { case sourceOver, lighter }

/// A texture handle for `drawImage`; S3 owns the name-to-MTLTexture table.
final class PaintImage {
    let name: String, width: Double, height: Double
    init(name: String, width: Double, height: Double) { self.name = name; self.width = width; self.height = height }
}

/// A run of vertices sharing a texture and blend mode. A nil image binds the 1x1 white texture.
struct PainterBatch {
    var start: Int, count: Int   // in vertices
    var image: PaintImage?
    var lighter: Bool
}

/// One of the two painter outputs (section 3.1): the soft stream goes to the glow pass, the sharp stream to the main pass.
struct PainterStream {
    var vertices: [Float] = []   // 10 floats per vertex: position 3, rgba 4, uv 2, mode 1
    var batches: [PainterBatch] = []
    var vertexCount: Int { vertices.count / 10 }
}

/// The Canvas-like surface of painter.js. Modes 3, 6 and 12 (`gpuBeam`, `drawImageOutline`, `smoke`) are out of the port,
/// so those members are absent; `lineCap`/`lineJoin` are absent because painter.js stores them and never reads them.
protocol PainterAPI: AnyObject {
    var depth: Double { get set }
    var fillStyle: PaintStyle { get set }
    var strokeStyle: PaintStyle { get set }
    var lineWidth: Double { get set }
    var globalAlpha: Double { get set }
    var globalCompositeOperation: PaintComposite { get set }
    var vertices: Int { get }
    var soft: PainterStream { get }
    var sharp: PainterStream { get }

    func reset()
    func save()
    func restore()
    func translate(_ x: Double, _ y: Double)
    func scale(_ x: Double, _ y: Double)
    func rotate(_ a: Double)
    func beginPath()
    func moveTo(_ x: Double, _ y: Double)
    func lineTo(_ x: Double, _ y: Double)
    func closePath()
    func arc(_ x: Double, _ y: Double, _ r: Double, _ a: Double, _ b: Double)
    func ellipse(_ x: Double, _ y: Double, _ rx: Double, _ ry: Double, _ rot: Double, _ a: Double, _ b: Double)
    func fill()
    func stroke()
    /// painter.js `stroke(mode)` (e08262a): the ribbon mode of the line, 8 soft or 9 sharp; `stroke()` picks it by width
    /// and alpha. Added by S3; the extension below keeps other conformers compiling.
    func stroke(mode: Int)
    func fillRect(_ x: Double, _ y: Double, _ w: Double, _ h: Double)
    func ribbon(_ points: [SIMD2<Double>], _ colour: PaintStyle, _ widths: [Double], _ alphas: [Double], mode: Int)
    func trail(_ points: [SIMD2<Double>], _ colour: PaintStyle, _ width: Double)
    /// `colour` is 0...255, as in painter.js.
    func uplight(_ points: [SIMD2<Double>], _ colour: SIMD3<Double>, _ gain: Double, _ gains: [Double]?)
    func createRadialGradient(_ x0: Double, _ y0: Double, _ r0: Double, _ x1: Double, _ y1: Double, _ r1: Double) -> PaintGradient
    func createLinearGradient(_ x0: Double, _ y0: Double, _ x1: Double, _ y1: Double) -> PaintGradient
    func drawImage(_ image: PaintImage, _ x: Double, _ y: Double, _ w: Double, _ h: Double)
    func preload(_ image: PaintImage)
}

extension PainterAPI {
    func ribbon(_ points: [SIMD2<Double>], _ colour: PaintStyle, _ widths: [Double], _ alphas: [Double]) {
        ribbon(points, colour, widths, alphas, mode: 9)
    }
    func drawImage(_ image: PaintImage, _ x: Double, _ y: Double) { drawImage(image, x, y, image.width, image.height) }
    func stroke(mode: Int) { stroke() }
}

// ---- simulation ------------------------------------------------------------------------------------------------------
/// One effect module of the fixed 1/60 s simulation (section 3.7). `draw` runs once per frame, after the last step.
protocol SimModule: AnyObject {
    func update(now: Double, dt: Double)
    func draw(now: Double, painter: PainterAPI)
}

/// `live.cameraView()`: the top-left of the view in scene coordinates and the zoom.
struct CameraView: Equatable { var z = 1.0, x = 0.0, y = 0.0 }

/// Everything one simulation tick hands to the renderers; each view copies it into its own ring slot (section 3.1).
final class SimFrame {
    var serial: UInt64 = 0
    var now = 0.0
    var time: Float = 0   // seconds on the CityRuntime clock: the shader's `time`
    var camera = CameraView()
    var soft = PainterStream()
    var sharp = PainterStream()
    var windowState: [Float]   // 4 per window: rgb, life
    var traffic: [Float]       // per road
    var lift: [Float]          // per building: the growth.point coefficient
    /// main.js `setWorkWindows` / `writeWorkWindows` (S7): the working districts' window instances, 7 floats each (origin 3,
    /// axes 4, as `winInst`), and their states, 4 each. Empty while no district works.
    var workInstances: [Float] = []
    var workState: [Float] = []
    init(windows: Int = CityCounts.windows, roads: Int = CityCounts.roads, buildings: Int = CityCounts.buildings) {
        windowState = [Float](repeating: 0, count: windows * 4)
        traffic = [Float](repeating: 0, count: roads)
        lift = [Float](repeating: 0, count: buildings)
    }
}

// ---- extension points of the renderer -----------------------------------------------------------------------------
/// The render-target key of a pipeline (section 3.2).
struct PassTarget: Hashable {
    var color: MTLPixelFormat, depth: MTLPixelFormat, sampleCount: Int
    static let glow = PassTarget(color: .rgba8Unorm, depth: .depth16Unorm, sampleCount: 1)
    static let main = PassTarget(color: .bgra8Unorm, depth: .depth32Float, sampleCount: 4)
    static let blur = PassTarget(color: .rgba8Unorm, depth: .invalid, sampleCount: 1)
}

/// `ViewU` in Common.metal.
struct ViewUniforms {
    var camera = SIMD4<Float>(0, 0, 1, 1)
    var time: Float = 0, emission: Float = 0, terrainFade: Float = 0, impulse: Float = -1
}

/// Compiles metal/<name>.metal with Common.metal in front, one library per file (section 3.4).
protocol ShaderLibraries: AnyObject {
    var device: MTLDevice { get }
    func library(_ name: String) throws -> MTLLibrary
}

/// Draws the painter's streams inside the renderer's passes (S3). The renderer has copied `stream` into `vertices` at
/// `offset`. `prepare` runs once per process off the main thread; a throw sends the saver to its legacy fallback.
protocol PainterPass: AnyObject {
    func prepare(shaders: ShaderLibraries) throws
    func encode(_ stream: PainterStream, target: PassTarget, encoder: MTLRenderCommandEncoder,
                vertices: MTLBuffer, offset: Int, uniforms: ViewUniforms)
}

/// Text and panels over the Metal layer (S4), one per view. `root` is flipped: origin top-left, y down, in points.
/// `update` runs inside the CATransaction that presents the Metal frame (section 3.8).
protocol HUDProvider: AnyObject {
    func attach(to root: CALayer, scale: CGFloat, isPreview: Bool)
    func layout(size: CGSize, scale: CGFloat)
    func update(frame: SimFrame, now: Double)
}

/// A scripted frame for the headless `metal-frame` tool (S2, section 3.10). The tool writes one PNG per entry of `times`.
protocol FrameScenario: AnyObject {
    var name: String { get }
    var times: [Double] { get }
    func build(frame: SimFrame, now: Double, painter: PainterAPI)
}

// ---- live state: what S5-S7 read from S4 ---------------------------------------------------------------------------
/// `live-data.pads`: a landing pad; `p` is the roof, `g` its ground point.
struct LivePad {
    var p: SIMD2<Double>, g: SIMD2<Double>
    var district: Int, height: Double, kind: String, kid: Int?
}

/// An entry of viz.html `towers`: an open or closed stage hub. `building` and `pad` are nil until the hub is placed.
struct LiveHub {
    var key: String, machine: String, stage: String, title: String
    var open: Bool, ctx: Int, questions: Int
    var district: Int
    var building: Int?, pad: LivePad?
}

/// An entry of viz.html `cabs`. S5 keeps the taxi's motion in its own state, keyed by `key`.
struct LiveCab {
    var key: String, machine: String, stage: String, role: String
    var engine: String, model: String, title: String
    var working: Bool, leaving: Bool
}

/// `/city` `mainPlot` and `plots[]`.
struct LivePlot { var id: Int, x: Double, y: Double, height: Double }

/// `/city` `projects[]`.
struct LiveProject {
    var id: String, stages: [String], tagPrefixes: [String], zone: String
    var tower: Int, mainPlot: LivePlot?, colour: String, plots: [Int]
    var light: Double, closed: Bool, area: Double
}

/// `/city` `plotOwners[]`.
struct LivePlotOwner { var id: Int, owner: String, dark: Bool, level: Int, reserved: Bool }

/// `/state` `celebrations[]`.
struct LiveCelebration { var id: String, kind: String, project: String, ts: String }

/// alerts.js: the open QUESTION / BLOCKED / failed EXIT items of one stage.
struct LiveAlert {
    struct Item { var kind: String, role: String, text: String }
    var machine: String, stage: String, district: Int, t0: Double
    var items: [Item]
}

/// Receives each journal line after S4 has updated heat, hubs and alerts: the entry point of aq.dispatch (section 2.4).
protocol LineDispatcher: AnyObject {
    func dispatch(_ line: Event, now: Double, replayed: Bool)
}

/// The live world as S5-S7 read it, the Swift counterpart of the `live` object and the viz.html globals.
protocol LiveWorld: AnyObject {
    // determinism: `live.rand()` is mulberry(14814), and the order of calls is part of the parity check
    func rand() -> Double
    var language: String { get }
    var reduceMotion: Bool { get }
    var replaying: Bool { get }

    // entities, in insertion order
    var hubs: [LiveHub] { get }
    var cabs: [LiveCab] { get }
    var projects: [LiveProject] { get }
    var plotOwners: [LivePlotOwner] { get }
    /// viz.html `cityProject(src, stage, tag)`.
    func project(machine: String, stage: String, tag: String) -> LiveProject?

    // events
    var celebrations: [LiveCelebration] { get }
    var celebratedAtLoad: Set<String> { get }
    var alerts: [LiveAlert] { get }
    var dispatcher: LineDispatcher? { get set }

    // heat and windows
    func heat(district: String) -> Double
    var baseWindowState: [Float] { get }
    /// `live.cascade`: wakes up to `count` windows of the district around (x, y).
    func cascade(district: Int, now: Double, x: Double, y: Double, radius: Double, count: Int)
    var overflow: Int { get set }

    // camera
    var unit: Double { get }
    var cityScale: Double { get }
    var factor: Double { get }
    func world(_ x: Double, _ y: Double, _ z: Double) -> SIMD3<Double>
    func screen(_ x: Double, _ y: Double) -> SIMD2<Double>
    func cameraView() -> CameraView
    func clampCamera(sync: Bool)
}
