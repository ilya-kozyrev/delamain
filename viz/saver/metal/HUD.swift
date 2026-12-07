// The texts over the Metal city (METAL-PORT.md, sections 1.7 and 3.8; slice S4): Core Animation layers, one HUD per view.
// Panels as the page's DOM: brand, machine line, LIVE, legend, roster, ticker (the old saver's layout of the same, reused).
// World labels re-placed every frame from the camera: district names (runtime.js names), the neon sign of an open hub
// (live.js hubSign), the plain sign of the owner and of closed hubs (mapcity.js drawSign), all avoiding the panels
// (mapcity.js labelPosition).
// DEVIATION (METAL-PORT.md section 6.2, for the owner's review): the owner plate stands on the top of the owner tower
// (`aq.owner.p` − 12 px), not on mapcity's hit-test anchor; a closed hub's plate stands on its pad's roof the same way.
// PORTED_FROM viz/viz.html sha256:92284a497eb4894372e2373619e5359681320870c8a1957aa5d932928acf56e6 (hud, renderRoster, tick, shortModel)
// PORTED_FROM viz/assets/gl/live.js sha256:f2de5fc37925e06ff87242fca1b3c71e80f8ecd6962f171a5dc3b82fa34b5977 (hubSign)
// PORTED_FROM viz/assets/gl/runtime.js sha256:8690f6a7d295c7ac532b383c7f47da77276e5edfd8f0d3160e96a29aa6088650 (names)
// PORTED_FROM viz/assets/map/mapcity.js sha256:254377f38daa6119bd737b3c82cfd3027e50c7476f3801d5e78eee0bf57fa9b5 (labelPosition, drawSign)
// hubSignal and displayColour live in Hubs.swift and Growth.swift (S6)
import AppKit
import QuartzCore

/// A plate over the city: a dark box, a frame, a leader line to its anchor, a text that may glow.
final class PlateLayer {
    let group = mk(CALayer())
    let box = mk(CALayer()), leader = mk(CAShapeLayer())
    let label: TextL
    init(parent: CALayer, scale: CGFloat) {
        parent.addSublayer(group)
        group.addSublayer(leader); group.addSublayer(box)
        leader.fillColor = nil
        label = text(group, scale: scale, color: Pal.ink.cg(), align: .center)
        label.weight = .semibold
    }
}

final class LiveHUD: HUDProvider {
    private let live: LiveState
    private var size = CGSize.zero, scale: CGFloat = 2, preview = false
    private var root: CALayer!
    private let world = mk(CALayer())   // under the panels: on the page the canvas lies under the DOM
    private let brand = mk(CATextLayer()), mode = mk(CATextLayer()), legend = mk(CATextLayer()), roster = mk(CATextLayer())
    private var sub: TextL!
    private let tickerBg = mk(CALayer()), tickerBar = mk(CALayer())
    private var tickerRows: [TextL] = []
    private var names: [TextL] = []
    private var plates: [PlateLayer] = []
    private var panelsAt = -1e9, panelKey = ""
    private var obstacles: [CGRect] = []

    init(live: LiveState) { self.live = live }

    private var s: CGFloat { preview ? max(0.45, min(1, size.width / 1200)) : 1 }   // the old saver's hudScale

    func attach(to root: CALayer, scale: CGFloat, isPreview: Bool) {
        self.root = root; self.scale = scale; preview = isPreview
        root.addSublayer(world)
        for l in [brand, mode, legend, roster] { root.addSublayer(l); l.contentsScale = scale; l.isWrapped = true }
        sub = text(root, scale: scale, color: Pal.dim.cg(), align: .left)
        root.addSublayer(tickerBg); root.addSublayer(tickerBar)
        tickerBg.backgroundColor = RGB(3, 4, 9).cg(0.55); tickerBar.backgroundColor = Pal.violet.cg(0.6)
        tickerRows = (0..<6).map { _ in text(root, scale: scale, color: Pal.ink.cg(), align: .left) }
        names = (1..<max(1, live.data.names.count)).map { _ in let t = text(world, scale: scale, color: Pal.ink.cg(), align: .center); t.weight = .semibold; return t }
    }

    func layout(size: CGSize, scale: CGFloat) { self.size = size; self.scale = scale; panelsAt = -1e9 }

    func update(frame: SimFrame, now: Double) {
        guard size.width > 0, size.height > 0 else { return }
        if now - panelsAt >= 1000 || panelSignature() != panelKey { panels(); panelsAt = now; panelKey = panelSignature() }
        worldLabels(frame.camera, now: now)
    }

    // ---- panels: viz.html hud(), renderRoster(), tick() ---------------------------------------------------------------
    private func panelSignature() -> String { "\(live.ticker.count):\(live.ticker.last?.event.at ?? ""):\(live.towers.count):\(live.cabMap.count)" }

    private func attributed(_ parts: [(String, NSFont, RGB, Double, CGFloat)]) -> NSMutableAttributedString {
        let out = NSMutableAttributedString()
        for (t, f, c, a, kern) in parts { out.append(NSAttributedString(string: t, attributes: [.font: f, .foregroundColor: c.ns(a), .kern: kern])) }
        return out
    }

    private func mono(_ size: CGFloat, _ w: NSFont.Weight = .regular) -> NSFont { NSFont.monospacedSystemFont(ofSize: size * s, weight: w) }

    private func panels() {
        let W = size.width, H = size.height, S = Strings.current
        let n = live.counts()
        brand.string = attributed([("DELAMAIN", mono(16), Pal.magenta, 1, 16 * s * 0.38)])
        brand.bounds = CGRect(x: 0, y: 0, width: 300 * s, height: 22 * s); brand.anchorPoint = .zero; brand.position = CGPoint(x: 26 * s, y: 22 * s)
        // viz.html writes "name   ·   counts" as the text of a div: HTML collapses the white space, so the page shows one space
        let subText = "\(live.online ? "● " : "○ ")\(live.machineName)   ·   \(S.count(n.stages, n.workers, n.busy))"
            .replacingOccurrences(of: " +", with: " ", options: .regularExpression)
        sub.set(subText, 13 * s)
        sub.anchorPoint = .zero; sub.position = CGPoint(x: 26 * s, y: (22 + 22 + 5) * s)

        let para = NSMutableParagraphStyle(); para.alignment = .right
        let m = attributed([("LIVE", mono(13, .medium), Pal.cyan, 1, 13 * s * 0.2)])
        m.addAttribute(.paragraphStyle, value: para, range: NSRange(location: 0, length: m.length))
        mode.string = m; mode.bounds = CGRect(x: 0, y: 0, width: 420 * s, height: 20 * s)
        mode.anchorPoint = CGPoint(x: 1, y: 0); mode.position = CGPoint(x: W - 26 * s, y: 22 * s)
        var lg: [(String, NSFont, RGB, Double, CGFloat)] = []
        for (c, name) in [(Pal.violet, S.hub), (Pal.amber, "claude"), (Pal.cyan, "codex"), (Pal.gold, S.owner)] {
            lg.append(("   ●", mono(13), c, 1, 0)); lg.append((" \(name)", mono(13), Pal.dim, 1, 0))
        }
        let l = attributed(lg); l.addAttribute(.paragraphStyle, value: para, range: NSRange(location: 0, length: l.length))
        legend.string = l; legend.bounds = CGRect(x: 0, y: 0, width: 420 * s, height: 18 * s)
        legend.anchorPoint = CGPoint(x: 1, y: 0); legend.position = CGPoint(x: W - 26 * s, y: 48 * s)

        let tickH = layoutTicker()
        _ = layoutRoster(room: H - (22 + 22 + 5 + 30) * s - 22 * s - tickH - 40 * s)
        obstacles = pageObstacles(subText: subText, tickerLines: live.ticker.count)
    }

    /// live.js `drawBackdrop`: the label obstacles are the page's DOM panels (`#hud > .brand`, `#sub`, `#tr`, `#roster`,
    /// `#ticker`; `#rtoggle` is display:none outside the phone layout), each grown by 6 CSS px. The boxes follow viz.html's CSS
    /// (13px/1.35, the paddings and margins of each panel), not the saver's own panel layers; text widths are Menlo's, the font
    /// Chrome resolves `ui-monospace, "SF Mono", Menlo` to (measured, metal-s8-3-REPORT), white space collapsed; `#tr`'s controls
    /// the saver does not draw (view tabs, style select, camera buttons) keep the page's measured heights (Chrome 2026-12).
    private func pageObstacles(subText: String, tickerLines: Int) -> [CGRect] {
        let L: CGFloat = 1.35, W = size.width / s, H = size.height / s
        func width(_ t: String, _ px: CGFloat, spacing: CGFloat = 0) -> CGFloat {
            (t as NSString).size(withAttributes: [.font: Self.pageFont(px)]).width + spacing * CGFloat(t.count)
        }
        // #hud: left 26, top 22, as wide as its widest child (.brand, .sub, #roster 250 + its 2 px border)
        let hudW = max(width("DELAMAIN", 16, spacing: 16 * 0.38), width(subText, 13), 252)
        let brand = CGRect(x: 26, y: 22, width: hudW, height: 16 * L)
        let sub = CGRect(x: 26, y: brand.maxY + 5, width: hudW, height: 13 * L)
        // #roster: margin-top 14, padding 6 0, max-height 100vh - 250; rows: the header (11px, its hint in a smaller font),
        // the owner (13px, padding 3), each hub (13px, margin-top 4) and its cabs (12px)
        let hubs = live.towers.filter { $0.lot != nil }
        let cabs = hubs.reduce(0) { n, tw in n + (live.stages.first { $0.name == tw.stage }?.workers.count ?? 0) }
        let content = (2 + 6 + 11 * L + 2 + 11 / 1.2 * L) + (13 * L + 6) + CGFloat(hubs.count) * (13 * L + 6 + 4) + CGFloat(cabs) * (12 * L + 6)
        let roster = CGRect(x: 26, y: sub.maxY + 14, width: 252, height: min(H - 250, content) + 12)
        // #tr: right 26, top 22, a column with gap 8: view tabs 40.19, the style select row 26, the camera buttons 24.19, the legend
        // ponytail: the width is the legend's (the widest row in Russian); measure the select and buttons if another language's row is wider
        let legendW = 4 * (8 + 6 + 14) + width(Strings.current.hub + "claude" + "codex" + "owner", 13)
        let tr = CGRect(x: W - 26 - legendW, y: 22, width: legendW, height: 40.19 + 26 + 24.19 + 13 * L + 3 * 8)
        // #ticker: left 26, bottom 22, width min(820, 100vw - 52) + padding 12 12 + border-left 2, padding 10 10, its lines
        let tickH = 20 + CGFloat(tickerLines) * 13 * L
        let ticker = CGRect(x: 26, y: H - 22 - tickH, width: min(820, W - 52) + 26, height: tickH)
        return [brand, sub, tr, roster, ticker].map { r in
            CGRect(x: r.minX * s, y: r.minY * s, width: r.width * s, height: r.height * s).insetBy(dx: -6, dy: -6)
        }
    }

    /// For the S8 checks: the label obstacles now in use (CSS px, the page's `labelObstacles`).
    var labelObstacles: [CGRect] { obstacles }

    /// viz.html `shortModel`: claude-opus-5-5 -> opus 5.5, gpt-6.1-sol -> sol 6.1.
    static func shortModel(_ model: String, engine: String) -> String {
        let m = model.lowercased().replacingOccurrences(of: "\\[.*?\\]", with: "", options: .regularExpression)
        if m.isEmpty { return engine }
        let fam = ["fable", "opus", "sonnet", "haiku", "astra", "luna", "sol"].first { k in
            k == "sol" ? m.range(of: "(^|[^a-z])sol([^a-z]|$)", options: .regularExpression) != nil : m.contains(k) }
        let ver = (m.range(of: "\\d+(?:[.-]\\d+)?", options: .regularExpression).map { String(m[$0]) } ?? "").replacingOccurrences(of: "-", with: ".")
        if let fam { return fam + (!ver.isEmpty && ver.count < 6 ? " " + ver : "") }
        return Self.short(m.replacingOccurrences(of: "^(claude|gpt)-", with: "", options: .regularExpression), 14)
    }

    static func short(_ s: String, _ k: Int) -> String { s.count > k ? String(s.prefix(k - 1)) + "…" : s }

    /// The page's roster, not interactive: owner, open hubs then closed ones, each with its cabs. Rows that do not fit fold into "+N".
    private func layoutRoster(room: CGFloat) -> CGFloat {
        let f = mono(13), sf = mono(11), cf = mono(12)
        var rows: [NSAttributedString] = [attributed([("●  ", f, Pal.gold, 1, 0), (Strings.current.owner, f, Pal.gold, 1, 0)])]
        let en = Locale(identifier: "en")
        let hubs = live.towers.filter { $0.lot != nil }.sorted { a, b in
            if (a.open == false) != (b.open == false) { return b.open == false }
            return a.stage.compare(b.stage, locale: en) == .orderedAscending
        }
        for tw in hubs {
            let a = tw.open == false ? 0.45 : 1.0
            var parts: [(String, NSFont, RGB, Double, CGFloat)] = [("●  ", f, Pal.violet, a, 0), (Self.short(tw.stage, 24), f, RGB(0xffd6f6), a, 0)]
            if tw.ctx > 0 { parts.append(("  ctx \(Int((Double(tw.ctx) / 1000).rounded()))k", sf, Pal.dim, a, 0)) }
            if tw.questions > 0 { parts.append(("  ?\(tw.questions)", sf, Pal.gold, a, 0)) }
            rows.append(attributed(parts))
            let cabs = live.stages.first { $0.name == tw.stage }?.workers.map { $0.cab } ?? []
            for c in cabs.sorted(by: { $0.role.compare($1.role, locale: en) == .orderedAscending }) {
                let ca = (c.leaving ? 0.4 : 1.0) * a
                rows.append(attributed([("     ●  ", cf, modelColor(model: c.model ?? "", fallback: Pal.engine(c.engine)), ca, 0),
                                        (Self.short(c.role, 20), cf, c.working == true ? Pal.ink : Pal.dim, ca, 0),
                                        ("  " + Self.shortModel(c.model ?? "", engine: c.engine), sf, Pal.dim, ca, 0)]))
            }
        }
        let lineH = 13 * 1.5 * s
        let fit = max(2, Int(room / lineH) - 1)
        let out = attributed([(Strings.current.roster.uppercased() + "\n", sf, Pal.dim, 1, 11 * s * 0.18)])
        for r in rows.prefix(rows.count > fit ? fit - 1 : fit) { out.append(r); out.append(NSAttributedString(string: "\n")) }
        if rows.count > fit { out.append(attributed([("+\(rows.count - fit + 1)", sf, Pal.dim, 1, 0)])) }
        let para = NSMutableParagraphStyle(); para.lineHeightMultiple = 1.25
        out.addAttribute(.paragraphStyle, value: para, range: NSRange(location: 0, length: out.length))
        roster.string = out
        let h = CGFloat(min(rows.count, fit) + 2) * lineH
        roster.bounds = CGRect(x: 0, y: 0, width: 300 * s, height: h)
        roster.anchorPoint = .zero; roster.position = CGPoint(x: 26 * s, y: (22 + 22 + 5 + 30) * s)
        return h
    }

    private static let hm: DateFormatter = { let f = DateFormatter(); f.dateFormat = "HH:mm"; return f }()

    /// viz.html `tick()`: the last six lines, older ones fading.
    private func layoutTicker() -> CGFloat {
        let rows = live.ticker, n = rows.count, rowH = 13 * 1.35 * s
        let width = min(820 * s, size.width - 52 * s), f = mono(13)
        let boxH = CGFloat(n) * rowH + 20 * s, top = size.height - 22 * s - boxH
        tickerBg.isHidden = n == 0; tickerBar.isHidden = n == 0
        tickerBg.frame = CGRect(x: 26 * s, y: top, width: width, height: boxH)
        tickerBar.frame = CGRect(x: 26 * s, y: top, width: 2, height: boxH)
        let cw = ("0" as NSString).size(withAttributes: [.font: f]).width, room = max(8, Int((width - 24 * s) / max(1, cw)))
        for (i, t) in tickerRows.enumerated() {
            guard i < n else { t.isHidden = true; continue }
            let ev = rows[i].event
            let at = Feed.date(ev.at).map { Self.hm.string(from: $0) } ?? "--:--"
            let who = (ev.to ?? []).isEmpty ? "" : " → " + (ev.to ?? []).map { $0.count > 1 && $0[1] == "hub" && $0[0] != ev.stage ? "hub \($0[0])" : ($0.count > 1 ? $0[1] : "") }.joined(separator: ", ")
            var rest = "\(ev.tag ?? "")\(who): \(Self.short(ev.text, 140))"
            let used = at.count + 1 + ev.stage.count + 1
            if used + rest.count > room { rest = String(rest.prefix(max(0, room - used - 1))) + "…" }
            let a = attributed([(at, f, Pal.dim, 1, 0), (" ", f, Pal.dim, 1, 0), (ev.stage, f, Pal.violet, 1, 0),
                                (" " + rest, f, rows[i].replayed ? RGB(0xaab4c0) : Pal.ink, 1, 0)])
            t.isHidden = false
            t.string = a; t.text = ""
            t.anchorPoint = .zero
            t.bounds = CGRect(x: 0, y: 0, width: width - 24 * s, height: rowH)
            t.position = CGPoint(x: 38 * s, y: top + 10 * s + CGFloat(i) * rowH)
            t.opacity = Float(0.3 + 0.7 * Double(i + 1) / Double(n))
        }
        return n == 0 ? 0 : boxH
    }

    // ---- world labels -------------------------------------------------------------------------------------------------------
    /// mapcity.js `labelPosition`: the anchor, or the nearest spot beside an obstacle; the plate then reserves its rectangle.
    /// `strict`: nil instead of a spot that still overlaps something (district names, which may be left out).
    private func labelPosition(_ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat, reserved: inout [CGRect], strict: Bool = false) -> CGRect? {
        let W = size.width, H = size.height
        if x < -width || x > W + width || y < -30 || y > H + 30 { return nil }
        let all = obstacles + reserved
        var candidates = [CGPoint(x: x, y: y)]
        for r in all { candidates += [CGPoint(x: r.maxX + width / 2 + 8, y: y), CGPoint(x: r.minX - width / 2 - 8, y: y), CGPoint(x: x, y: r.maxY + height + 8), CGPoint(x: x, y: r.minY - 8)] }
        var best: CGRect?, score = CGFloat.infinity, bestOverlap = 0
        for c in candidates {
            let px = min(max(c.x, width / 2 + 8), W - width / 2 - 8), py = min(max(c.y, height + 8), H - 12)
            let rect = CGRect(x: px - width / 2, y: py - height, width: width, height: height + 5)
            let overlap = all.filter { rect.minX < $0.maxX && rect.maxX > $0.minX && rect.minY < $0.maxY && rect.maxY > $0.minY }.count
            let cost = CGFloat(overlap) * 1e7 + (px - x) * (px - x) + (py - y) * (py - y)
            if cost < score { score = cost; best = rect; bestOverlap = overlap }
        }
        if strict && bestOverlap > 0 { return nil }
        if let best { reserved.append(best) }
        return best
    }

    private func plate(_ i: Int) -> PlateLayer {
        while plates.count <= i { plates.append(PlateLayer(parent: world, scale: scale)) }
        return plates[i]
    }

    private func draw(_ p: PlateLayer, text: String, font: CGFloat, rect r: CGRect, anchor: CGPoint, leaderTo: CGPoint?, colour: RGB, alpha: Double,
                      boxAlpha: Double, frame: Double?, glow: CGFloat) {
        p.group.isHidden = false
        p.box.frame = r
        p.box.backgroundColor = RGB(3, 7, 16).cg(boxAlpha)
        p.box.borderWidth = frame == nil ? 0 : 1
        p.box.borderColor = colour.cg(frame ?? 0)
        p.label.set(text, font)
        p.label.foregroundColor = colour.cg(alpha)
        p.label.place(r.midX, baseline: r.maxY - 5, align: 0.5)
        p.label.shadowColor = colour.cg(); p.label.shadowOpacity = glow > 0 ? 1 : 0; p.label.shadowRadius = glow / 2; p.label.shadowOffset = .zero
        if let to = leaderTo {
            let path = CGMutablePath(); path.move(to: anchor); path.addLine(to: to)
            p.leader.path = path; p.leader.strokeColor = colour.cg(0.55); p.leader.lineWidth = 0.8; p.leader.isHidden = false
        } else { p.leader.isHidden = true }
    }

    /// The page measures its signs on the canvas in `ui-monospace, Menlo` (600 or regular): Chrome resolves that to Menlo, whose
    /// advances are the same in both weights. The plates are sized by it, so labelPosition sees the page's widths.
    private func textWidth(_ t: String, _ size: CGFloat) -> CGFloat {
        (t as NSString).size(withAttributes: [.font: Self.pageFont(size)]).width
    }
    private static func pageFont(_ px: CGFloat) -> NSFont { NSFont(name: "Menlo-Regular", size: px) ?? NSFont.monospacedSystemFont(ofSize: px, weight: .regular) }

    private func worldLabels(_ v: CameraView, now: Double) {
        let W = Double(size.width), H = Double(size.height), k = max(W / 1800, H / 780) * v.z
        func screen(_ x: Double, _ y: Double) -> CGPoint { CGPoint(x: (x - v.x) * k, y: (y - v.y) * k) }
        var reserved: [CGRect] = []
        var used = 0

        // the owner first, as drawKeys runs before the names and the hubs' signs
        let unit = k * live.data.scale * LiveCamera.factor, plainSize = CGFloat(max(10, min(16, unit * 1.05)))
        func plain(_ label: String, anchor: SIMD2<Double>, colour: RGB, alpha: Double) {
            let a = screen(anchor.x, anchor.y), w = textWidth(label, plainSize) + 12
            guard let r = labelPosition(a.x, a.y - 12, w, 19, reserved: &reserved) else { return }
            draw(plate(used), text: label, font: plainSize, rect: r, anchor: a, leaderTo: CGPoint(x: r.midX, y: r.maxY - 1), colour: colour, alpha: alpha,
                 boxAlpha: 0.8, frame: nil, glow: 0)
            used += 1
        }
        if let o = live.ownerPad { plain(Strings.current.owner, anchor: o.p, colour: Pal.gold, alpha: 0.94) }

        // hubs: the neon sign of an open hub (live.js hubSign), else the plain sign
        let signSize = CGFloat(min(24, 12 * v.z.squareRoot()))
        for t in live.towers {
            guard let lot = t.lot else { continue }
            if let project = live.hubProject(t), let b = lot.building, let g = live.signAnchor(building: b) {
                let ax = (g.x - v.x) * k, ay = (g.y - g.z * 0.45 - v.y) * k
                // a question or blocker stands on its hub's sign: the place above the plate is reserved, so no other sign takes it
                let icon: CGFloat = live.alerted(t) ? CGFloat(max(40, 52 * k)) : 0
                let w = textWidth(t.label, signSize) + 14, h = signSize + 6
                guard let at = labelPosition(ax, ay + h / 2 - 4, w, h + icon, reserved: &reserved) else { t.sign = nil; continue }
                let r = CGRect(x: at.minX, y: at.minY + icon, width: at.width, height: at.height - icon)
                t.sign = icon > 0 ? (Double(r.midX), Double(r.minY), Double(icon)) : nil
                let s = hubSignal(questions: t.questions, now: now, reduced: live.reduceMotion)
                let colour = s.gold ? Pal.gold : displayColour(project.colour), a = s.gold ? 0.35 + 0.65 * s.k : 1
                let moved = hypot(r.midX - ax, r.maxY - 5 - (ay + h / 2 - 4)) > 2
                draw(plate(used), text: t.label, font: signSize, rect: r, anchor: CGPoint(x: ax, y: ay), leaderTo: moved ? CGPoint(x: r.midX, y: r.maxY) : nil,
                     colour: colour, alpha: a, boxAlpha: 0.86, frame: 0.5 * a, glow: CGFloat(6 + 6 * a))
                used += 1
            } else {
                // viz.html blink(): gold while owner questions are open
                plain(t.label, anchor: lot.pad.p, colour: t.questions > 0 ? Pal.gold : Pal.ink, alpha: t.open == false ? 0.5 : 0.94)
            }
        }
        // district names: runtime.js names(), after the signs. On the page the canvas lies under the DOM and the names
        // ignore it; the saver has no pointer to move a panel aside, so a name takes the nearest free spot (as mapcity.js
        // drawDistrictNames did) or is left out when there is none.
        let nameSize = CGFloat(13 / v.z.squareRoot() * k)
        for (j, t) in names.enumerated() {
            let i = j + 1
            guard i < live.mainPad.count, let p = live.mainPad[i] else { t.isHidden = true; continue }
            t.set(live.data.names[i], nameSize)
            let at = screen(p.p.x, max(14, p.p.y - 10))
            guard let r = labelPosition(at.x, at.y, t.bounds.width, t.bounds.height, reserved: &reserved, strict: true) else { t.isHidden = true; continue }
            t.isHidden = false
            let c = live.data.tints[i]
            t.foregroundColor = RGB(Int(c.x), Int(c.y), Int(c.z)).cg(0.42)
            t.place(r.midX, baseline: r.maxY - 5, align: 0.5)
        }
        for p in plates.dropFirst(used) { p.group.isHidden = true }
    }

    /// For the S4 checks: the texts now on screen, by role.
    func visibleTexts() -> [String: [String]] {
        func s(_ l: CATextLayer) -> String { (l.string as? NSAttributedString)?.string ?? (l.string as? String) ?? "" }
        return ["brand": [s(brand)], "sub": [sub.text], "mode": [s(mode)], "legend": [s(legend)], "roster": [s(roster)],
                "ticker": tickerRows.filter { !$0.isHidden }.map(s), "districts": names.filter { !$0.isHidden }.map { $0.text },
                "plates": plates.filter { !$0.group.isHidden }.map { $0.label.text }]
    }

    /// For the S4 checks: where each visible text is drawn, in the HUD root's coordinates: the measured text inside a
    /// panel's layer (alignment applied), a TextL's own frame, a plate's box.
    func textFrames() -> [(role: String, frame: CGRect)] {
        func inked(_ l: CATextLayer, rightAligned: Bool) -> CGRect {
            let f = l.convert(l.bounds, to: root)
            guard let a = l.string as? NSAttributedString else { return f }
            let m = a.boundingRect(with: CGSize(width: l.bounds.width, height: .greatestFiniteMagnitude), options: [.usesLineFragmentOrigin, .usesFontLeading]).size
            return CGRect(x: rightAligned ? f.maxX - ceil(m.width) : f.minX, y: f.minY, width: ceil(m.width), height: ceil(m.height))
        }
        var out: [(String, CGRect)] = [("brand", inked(brand, rightAligned: false)), ("sub", sub.convert(sub.bounds, to: root)),
                                       ("mode", inked(mode, rightAligned: true)), ("legend", inked(legend, rightAligned: true)),
                                       ("roster", inked(roster, rightAligned: false))]
        for (i, t) in tickerRows.enumerated() where !t.isHidden { out.append(("ticker \(i)", inked(t, rightAligned: false))) }
        for t in names where !t.isHidden { out.append(("district \(t.text)", t.convert(t.bounds, to: root))) }
        for p in plates where !p.group.isHidden { out.append(("plate \(p.label.text)", p.box.convert(p.box.bounds, to: root))) }
        return out
    }
}
