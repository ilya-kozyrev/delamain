// A stand-in for legacyScreenSaver: loads the real .saver bundle the way the host does, by its NSPrincipalClass and
// initWithFrame:isPreview:, puts the view in a window far off every screen and runs it. Built by s1-offscreen.sh.
// The settings come in as launch arguments (-renderer metal ...), which reach the defaults suite without writing to it.
// Usage: s1-hostsim <bundle> <seconds> <seconds after stop> [defaults arguments]. Prints what the view chose, as key=value lines.
import AppKit
import ScreenSaver

func cpuSeconds() -> Double {
    var u = rusage()
    getrusage(RUSAGE_SELF, &u)
    return Double(u.ru_utime.tv_sec + u.ru_stime.tv_sec) + Double(u.ru_utime.tv_usec + u.ru_stime.tv_usec) / 1e6
}

@main
struct HostSim {
    static func main() {
        let args = CommandLine.arguments
        guard args.count >= 4, let bundle = Bundle(path: args[1]), let seconds = Double(args[2]), let afterStop = Double(args[3]) else { print("usage"); exit(2) }
        guard bundle.load(), let cls = bundle.principalClass else { print("load=failed"); exit(3) }
        print("load=ok")
        print("principal=\(NSStringFromClass(cls))")

        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)

        typealias Init = @convention(c) (AnyObject, Selector, NSRect, ObjCBool) -> Unmanaged<AnyObject>?
        let frame = NSRect(x: 0, y: 0, width: 1728, height: 1117)
        let alloc = (cls as AnyObject).perform(NSSelectorFromString("alloc"))!.takeUnretainedValue()
        let sel = NSSelectorFromString("initWithFrame:isPreview:")
        let make = unsafeBitCast((alloc as! NSObject).method(for: sel), to: Init.self)
        // isPreview: the bundle takes no display-sleep assertion, so this test cannot keep the owner's screen on
        guard let view = make(alloc, sel, frame, true)?.takeRetainedValue() as? ScreenSaverView else { print("init=nil"); exit(4) }
        print("init=ok")

        let window = NSWindow(contentRect: NSRect(x: -30000, y: -30000, width: 1728, height: 1117), styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = view
        window.orderFrontRegardless()
        print("occlusion_visible=\(window.occlusionState.contains(.visible))")

        // ScreenSaverView.startAnimation runs the host's animateOneFrame timer itself, so nothing else drives the view here
        view.startAnimation()
        let c0 = cpuSeconds(), w0 = Date()
        RunLoop.main.run(until: Date().addingTimeInterval(seconds))
        print(String(format: "cpu_percent=%.1f", (cpuSeconds() - c0) / Date().timeIntervalSince(w0) * 100))

        let metal = view.layer?.sublayers?.first { $0 is CAMetalLayer } as? CAMetalLayer
        print("metal_layer=\(metal != nil)")
        if let metal { print("drawable=\(Int(metal.drawableSize.width))x\(Int(metal.drawableSize.height))"); print("presentsWithTransaction=\(metal.presentsWithTransaction)") }
        print("legacy_child=\(view.subviews.map { NSStringFromClass(type(of: $0)) }.joined(separator: ","))")
        print("child_fills_view=\(view.subviews.allSatisfy { $0.frame == view.bounds })")

        view.stopAnimation()
        window.orderOut(nil)
        let f = DateFormatter(); f.dateFormat = "HH:mm:ss"
        print("stop_time=\(f.string(from: Date()))")
        // A halted view must stay quiet: a stray timer or feed would show up here as CPU or as pings after the stop.
        let c1 = cpuSeconds(), w1 = Date()
        RunLoop.main.run(until: Date().addingTimeInterval(afterStop))
        print(String(format: "cpu_percent_after_stop=%.2f", (cpuSeconds() - c1) / max(0.001, Date().timeIntervalSince(w1)) * 100))
        exit(0)
    }
}
