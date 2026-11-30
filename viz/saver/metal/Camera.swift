// The live city's camera (METAL-PORT.md, section 3.7; slice S4): the page's `cam` with `fit`, `P`, `unit`, `focus`,
// `moveCamera` and the WebGL view's `world`, `cameraView`, `clampCamera`, value for value in Double, the page's operation order.
// PORTED_FROM viz/viz.html sha256:92284a497eb4894372e2373619e5359681320870c8a1957aa5d932928acf56e6 (cam, P, unit, focus, moveCamera)
// PORTED_FROM viz/assets/gl/live.js sha256:f2de5fc37925e06ff87242fca1b3c71e80f8ecd6962f171a5dc3b82fa34b5977 (fit, cameraView, clampCamera)
// PORTED_FROM viz/assets/live/aquarium.js sha256:1672a4fca23a6b291660d5373c505686c04be5b29e798384b633101a0204dd48 (world)
import Foundation

final class LiveCamera {
    /// viz.html `CX`, `CY`: the iso world's centre.
    static let CX = 54.0, CY = 64.0
    /// live.js `factor`, `cropTop`.
    static let factor = 0.75, cropTop = 40.0

    let scale: Double             // mapcity `city.scale` (assets/map/pack.json)
    let ox: Double, oy: Double    // scene.json `projection`
    private(set) var W = 0.0, H = 0.0
    private(set) var K = 4.0
    private(set) var baseX = 0.0, baseY = 0.0
    var x = 0.0, y = 0.0, z = 1.0, tx = 0.0, ty = 0.0, tz = 1.0, until = 0.0
    /// `followOn`: the saver runs as `follow=1`, with no pin and no hand gesture.
    var follow = true

    init(scale: Double, ox: Double, oy: Double) { self.scale = scale; self.ox = ox; self.oy = oy }

    /// aquarium.js `world(px, py, z)`: scene pixels to the iso world.
    func world(_ px: Double, _ py: Double, _ zz: Double = 0) -> SIMD3<Double> {
        let a = px / Self.factor - ox, b = 2 * ((py + Self.cropTop) / Self.factor - oy)
        return SIMD3((a + b) / 2 / scale + Self.CX, (b - a) / 2 / scale + Self.CY, zz / Self.factor / scale)
    }

    /// live.js `fit()`; the first fit also puts the camera home, as `prepare` does.
    func fit(width: Double, height: Double, home: Bool) {
        W = width; H = height
        guard W > 0, H > 0 else { return }
        K = max(W / 1800, H / 780) * scale * Self.factor
        let p = world(900, 390)
        baseX = p.x - p.y
        baseY = (p.x + p.y) / 2 + 30 / K
        if home { x = baseX; tx = baseX; y = baseY; ty = baseY }
    }

    var unit: Double { K * z }

    /// viz.html `P(x, y, lift)`: world to screen.
    func screen(_ wx: Double, _ wy: Double, lift: Double = 0) -> SIMD2<Double> {
        let a = wx - wy, b = (wx + wy) * 0.5
        return SIMD2(W / 2 + (a - x) * K * z, H / 2 + 30 + (b - y) * K * z - lift * K * z)
    }

    /// viz.html `focus(x, y)`: fly to where the city just spoke; `now` is the performance clock.
    func focus(_ wx: Double, _ wy: Double, now: Double) {
        guard follow else { return }
        tx = wx - wy; ty = (wx + wy) * 0.5; tz = 2.1; until = now + 7000
    }

    /// viz.html `moveCamera(now, dt)` without a pin or a manual view.
    func move(now: Double, dt: Double) {
        if now > until { tx = baseX; ty = baseY; tz = 1 }
        let k = 1 - pow(0.25, dt), pan = 0.6
        x += (tx - x) * k * pan; y += (ty - y) * k * pan; z += (tz - z) * k * 0.5
    }

    /// live.js `cameraView()`: the view's top-left in scene pixels and the zoom.
    func view() -> CameraView {
        let p = world(0, 0), o = screen(p.x, p.y), s = unit / scale / Self.factor
        return CameraView(z: z, x: -o.x / s, y: -o.y / s)
    }

    /// live.js `clampCamera(sync)`: the view stays inside the 1800x780 scene.
    func clamp(sync: Bool) {
        z = max(1, min(6, z))
        let v = view(), s = unit / scale / Self.factor
        let cx = Swift.max(0, Swift.min(Swift.max(0, 1800 - W / s), v.x)), cy = Swift.max(0, Swift.min(Swift.max(0, 780 - H / s), v.y))
        x += (cx - v.x) / scale / Self.factor
        y += (cy - v.y) / scale / Self.factor
        if sync { tx = x; ty = y; tz = z }
    }
}
