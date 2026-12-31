// SPDX-License-Identifier: GPL-3.0-only
import AppKit
import CTartane

enum Ink {
    static func c(_ h: UInt32, _ a: CGFloat = 1) -> NSColor {
        NSColor(srgbRed: CGFloat((h >> 16) & 255) / 255, green: CGFloat((h >> 8) & 255) / 255, blue: CGFloat(h & 255) / 255, alpha: a)
    }
    static let black = c(0x0A0A0A), paper = c(0xE8E4DC), orange = c(0xF97316), tray = c(0x161412), cap = c(0x2A2725), edge = c(0x47423D), slot = c(0x0E0C0B)
    /// Une diode, de l'éteint au plein orange.
    static func glow(_ off: NSColor, _ light: CGFloat) -> NSColor { off.blended(withFraction: min(1, light), of: orange) ?? off }
    static func text(_ s: String, _ size: CGFloat, _ color: NSColor, bold: Bool = false, kern: CGFloat = 0) -> NSAttributedString {
        let f = NSFont(name: bold ? "Menlo-Bold" : "Menlo", size: size) ?? .monospacedSystemFont(ofSize: size, weight: .regular)
        return NSAttributedString(string: s, attributes: [.font: f, .foregroundColor: color, .kern: kern])
    }
    static func center(_ t: NSAttributedString, _ p: CGPoint) {
        let s = t.size()
        t.draw(at: CGPoint(x: p.x - s.width / 2, y: p.y - s.height / 2))
    }
}

/// La machine : la façade est dessinée une fois par taille, le reste suit l'état du firmware.
final class PanelView: NSView {
    static let margin: CGFloat = 22, caption: CGFloat = 30
    static let design = CGSize(width: Panel.size.width + 2 * margin, height: Panel.size.height + 2 * margin + caption)

    var onTick: (() -> Void)?
    /// Ce que l'étagère veut dire dans la ligne d'aide.
    var guestHint: String? { didSet { if guestHint != oldValue { setNeedsDisplay(area(captionBox)) } } }
    var problem: String?
    /// La sortie son, écrite sur la façade ; un clic ouvre le choix.
    var output = "" { didSet { if output != oldValue { setNeedsDisplay(area(Panel.output)) } } }
    var outputMenu: (() -> NSMenu)?
    var input = "" { didSet { if input != oldValue { setNeedsDisplay(area(Panel.input)) } } }
    var inputMenu: (() -> NSMenu)?
    var target = "" { didSet { if target != oldValue { setNeedsDisplay(area(Panel.send)) } } }
    var targetMenu: (() -> NSMenu)?
    private var sentUntil = 0.0, sentLamp = false
    private var port: String? { didSet { if port != oldValue { setNeedsDisplay(area(captionBox)) } } }
    private var lampUntil = 0.0, lamp = false
    var showLegends = UserDefaults.standard.object(forKey: "reperes") as? Bool ?? true {
        didSet { UserDefaults.standard.set(showLegends, forKey: "reperes"); needsDisplay = true }
    }

    private var state = tm_state()
    private var held: [Control: Set<String>] = [:]     // une commande reste tenue tant qu'une source la tient
    private var angle: [Control: CGFloat] = [:]
    private var master = UserDefaults.standard.object(forKey: "master") as? Int ?? 800
    private var hover: Control? { didSet { if hover != oldValue { setNeedsDisplay(area(captionBox)) } } }
    private var grabbed: Control?, grabY: CGFloat = 0, turnRest: CGFloat = 0, wheelRest: CGFloat = 0
    private var level: (CGFloat, CGFloat) = (0, 0)
    private var pixels = [UInt16](repeating: 0, count: Int(TM_LCD * TM_LCD))
    private var screen: CGImage?, screenFrame = UInt32.max
    private var face: CGImage?, faceScale: CGFloat = 0
    private var legends = Panel.legends()
    private var timer: Timer?

    override init(frame: NSRect) {
        super.init(frame: frame)
        tm_master(UInt32(master))
        let t = Timer(timeInterval: 1 / 60, repeats: true) { [weak self] _ in self?.tick() }
        RunLoop.main.add(t, forMode: .common)
        timer = t
        NotificationCenter.default.addObserver(self, selector: #selector(layoutChanged), name: NSTextInputContext.keyboardSelectionDidChangeNotification, object: nil)
    }
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for e: NSEvent?) -> Bool { true }
    @objc private func layoutChanged() { legends = Panel.legends(); needsDisplay = true }

    // MARK: géométrie

    private var scale: CGFloat { min(bounds.width / Self.design.width, bounds.height / Self.design.height) }
    private var origin: CGPoint {
        CGPoint(x: (bounds.width - Self.design.width * scale) / 2 + Self.margin * scale, y: (bounds.height - Self.design.height * scale) / 2 + Self.margin * scale)
    }
    private func area(_ r: CGRect) -> CGRect {
        CGRect(x: origin.x + r.minX * scale, y: origin.y + r.minY * scale, width: r.width * scale, height: r.height * scale).insetBy(dx: -2, dy: -2)
    }
    private func point(_ e: NSEvent) -> CGPoint {
        let p = convert(e.locationInWindow, from: nil)
        return CGPoint(x: (p.x - origin.x) / scale, y: (p.y - origin.y) / scale)
    }
    private let captionBox = CGRect(x: 0, y: Panel.size.height + 6, width: Panel.size.width, height: 36)

    // MARK: ce qui bouge

    func tick() {
        onTick?()
        let s = tm_state()
        if s.frame != screenFrame { screenFrame = s.frame; screen = readScreen(); setNeedsDisplay(area(Panel.lcd)) }
        let a = s.lights, b = state.lights
        for i in 0..<41 where a[i] != b[i] { redraw(i < 14 ? .button(i) : .key(i - 14)) }
        if s.changed != state.changed || s.slot != state.slot || s.restores != state.restores || s.projectName != state.projectName { setNeedsDisplay(area(captionBox)) }
        if s.track != state.track || s.muted != state.muted || s.engines != state.engines { for k in 0..<4 { setNeedsDisplay(area(Panel.part(k))) } }
        let now = CACurrentMediaTime()
        if s.midi_seen != state.midi_seen { lampUntil = now + 0.08 }
        if lamp != (now < lampUntil) { lamp.toggle(); setNeedsDisplay(area(Panel.input)) }
        if s.midi_sent != state.midi_sent { sentUntil = now + 0.08 }
        if sentLamp != (now < sentUntil) { sentLamp.toggle(); setNeedsDisplay(area(Panel.send)) }
        state = s
        var l: Float = 0, r: Float = 0
        tm_take_peaks(&l, &r)
        // montée immédiate, retombée douce, sur une échelle de -54 à 0 dB
        func meter(_ v: Float, _ old: CGFloat) -> CGFloat {
            let db = v > 0 ? 20 * log10(CGFloat(v)) : -99
            return max(0, min(1, (db + 54) / 54), old - 0.018)
        }
        let n = (meter(l, level.0), meter(r, level.1))
        if n != level { level = n; setNeedsDisplay(area(Panel.vu)) }
    }

    private func redraw(_ c: Control) { if let b = Panel.box[c] { setNeedsDisplay(area(b.insetBy(dx: -8, dy: -8))) } }

    private func readScreen() -> CGImage? {
        tm_screen(&pixels)
        let n = Int(TM_LCD)
        var out = Data(count: n * n * 4)
        out.withUnsafeMutableBytes { raw in
            let o = raw.bindMemory(to: UInt32.self)
            for i in 0..<(n * n) {
                let c = UInt32(pixels[i]), r = c >> 11, g = (c >> 5) & 63, b = c & 31
                o[i] = (r << 3 | r >> 2) | (g << 2 | g >> 4) << 8 | (b << 3 | b >> 2) << 16 | 0xFF00_0000
            }
        }
        return CGImage(width: n, height: n, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: n * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue), provider: CGDataProvider(data: out as CFData)!,
                       decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }

    // MARK: gestes

    private func send(_ c: Control, _ down: Bool) {
        switch c {
        case .button(let b): tm_button(UInt32(b), down)
        case .key(let k): tm_key(UInt32(k), down)
        default: break
        }
        redraw(c)
    }
    private func press(_ c: Control, _ source: String) {
        let first = held[c, default: []].isEmpty
        held[c, default: []].insert(source)
        if first { send(c, true) }
    }
    private func release(_ c: Control, _ source: String) {
        guard held[c]?.remove(source) != nil, held[c]!.isEmpty else { return }
        held[c] = nil
        send(c, false)
    }
    func releaseAll() {
        let all = held.keys
        held = [:]
        grabbed = nil
        for c in all { send(c, false) }
    }
    private func turn(_ c: Control, _ steps: Int) {
        guard steps != 0 else { return }
        if case .encoder(let e) = c { tm_encoder(UInt32(e), Int32(steps)); angle[c, default: 0] += CGFloat(steps) * 15 }
        if c == .master {
            master = max(0, min(1023, master + steps * 8))
            UserDefaults.standard.set(master, forKey: "master")
            tm_master(UInt32(master))
        }
        redraw(c)
    }

    override func mouseDown(with e: NSEvent) {
        window?.makeFirstResponder(self)
        guard e.modifierFlags.contains(.control) == false else { return rightMouseDown(with: e) }
        if let k = (0..<4).first(where: { Panel.part($0).contains(point(e)) }) { tm_select(UInt32(k)); return }
        for (box, menu) in [(Panel.output, outputMenu), (Panel.input, inputMenu), (Panel.send, targetMenu)] where box.contains(point(e)) {
            menu?().popUp(positioning: nil, at: CGPoint(x: area(box).minX, y: area(box).maxY + 4), in: self)
            return
        }
        guard let c = Panel.hit(point(e)) else { return }
        if held[c]?.contains("verrou") == true { release(c, "verrou"); return }
        grabbed = c
        if c.isKnob { grabY = e.locationInWindow.y; turnRest = 0 } else { press(c, "souris") }
    }
    override func mouseDragged(with e: NSEvent) {
        guard let c = grabbed else { return }
        if c.isKnob {
            turnRest += (e.locationInWindow.y - grabY) / scale
            grabY = e.locationInWindow.y
            let px: CGFloat = c == .master ? 2 : 10, steps = Int(turnRest / px)
            turnRest -= CGFloat(steps) * px
            turn(c, steps)
        } else if case .key = c, let n = Panel.hit(point(e)), n != c, case .key = n {   // on glisse sur le clavier
            release(c, "souris"); press(n, "souris"); grabbed = n
        }
    }
    override func mouseUp(with e: NSEvent) {
        if let c = grabbed, !c.isKnob { release(c, "souris") }
        grabbed = nil
    }
    /// Clic droit : la commande reste enfoncée, pour les combinaisons.
    override func rightMouseDown(with e: NSEvent) {
        guard let c = Panel.hit(point(e)), !c.isKnob else { return }
        if held[c]?.contains("verrou") == true { release(c, "verrou") } else { press(c, "verrou") }
    }
    override func scrollWheel(with e: NSEvent) {
        guard let c = Panel.hit(point(e)), c.isKnob, e.momentumPhase == [] else { return }
        if e.phase == .began { wheelRest = 0 }
        let d = e.isDirectionInvertedFromDevice ? -e.scrollingDeltaY : e.scrollingDeltaY
        wheelRest += e.hasPreciseScrollingDeltas ? d / 12 : (d == 0 ? 0 : d > 0 ? 1 : -1)
        let k: CGFloat = c == .master ? 4 : 1, steps = Int(wheelRest * k)
        wheelRest -= CGFloat(steps) / k
        turn(c, steps)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }
    override func mouseMoved(with e: NSEvent) {
        let p = point(e)
        hover = Panel.hit(p)
        port = Panel.input.contains(p) ? "MIDI reçu — \(input)" : Panel.send.contains(p) ? "MIDI envoyé — \(target == "Virtuel" ? "le port « Tartane », que les autres apps voient" : target) ; chaque piste sur son canal" : Panel.output.contains(p) ? "Sortie son — \(output)" : (0..<4).first { Panel.part($0).contains(p) }.map { "piste \($0 + 1) — \(state.engines[$0])\(state.muted >> UInt8($0) & 1 == 1 ? ", muette" : "") ; clic : la choisir" }
    }
    override func mouseExited(with e: NSEvent) { hover = nil; port = nil }

    override func keyDown(with e: NSEvent) {
        let code = Int(e.keyCode)
        if code == 126 || code == 125 {                 // flèches haut et bas : la molette sous la souris
            if let h = hover, h.isKnob { turn(h, (code == 126 ? 1 : -1) * (h == .master ? 4 : 1)) }
            return
        }
        guard !e.isARepeat, e.modifierFlags.intersection([.command, .control, .option]).isEmpty, let c = Panel.keyboard[code] else { return }
        press(c, "clavier")
    }
    override func keyUp(with e: NSEvent) { if let c = Panel.keyboard[Int(e.keyCode)] { release(c, "clavier") } }

    // MARK: dessin

    override func viewDidChangeBackingProperties() { face = nil; needsDisplay = true }

    override func draw(_ dirty: NSRect) {
        guard let g = NSGraphicsContext.current?.cgContext else { return }
        Ink.black.setFill()
        dirty.fill()
        g.saveGState()
        g.translateBy(x: origin.x, y: origin.y)
        g.scaleBy(x: scale, y: scale)
        let px = scale * (window?.backingScaleFactor ?? 2)
        if face == nil || faceScale != px { face = drawFace(px); faceScale = px }
        if let f = face { Self.image(f, CGRect(origin: .zero, size: Panel.size), g, smooth: true) }
        for (c, r) in Panel.boxes where needsToDraw(area(r.insetBy(dx: -8, dy: -8))) {
            switch c {
            case .button(let b): drawButton(b, r)
            case .key(let k): drawKey(k, r)
            default: drawKnob(c, r, g)
            }
        }
        if needsToDraw(area(Panel.lcd)), let s = screen { Self.image(s, Panel.lcd, g, smooth: false) }
        if needsToDraw(area(Panel.vu)) { drawMeter() }
        for k in 0..<4 where needsToDraw(area(Panel.part(k))) { drawPart(k) }
        if needsToDraw(area(captionBox)) { drawCaption() }
        if needsToDraw(area(Panel.output)) { drawPort(Panel.output, "SORTIE", output) }
        if needsToDraw(area(Panel.input)) { drawPort(Panel.input, "IN", input, lamp: lamp) }
        if needsToDraw(area(Panel.send)) { drawPort(Panel.send, "OUT", target, lamp: sentLamp) }
        g.restoreGState()
    }

    /// Le corps : crème, ombré en trame Bayer vers le bas et les bords. Le dos de la machine a le même.
    static func drawBody(_ g: CGContext) {
        let body = CGRect(origin: .zero, size: Panel.size).insetBy(dx: 1, dy: 1)
        g.saveGState()
        NSBezierPath(roundedRect: body, xRadius: 34, yRadius: 34).addClip()
        Ink.paper.setFill(); body.fill()
        if let d = dither() { image(d, body, g, smooth: false) }
        g.restoreGState()
        Ink.c(0xFFFDF8, 0.8).setStroke()
        let rim = NSBezierPath(roundedRect: body.insetBy(dx: 2, dy: 2), xRadius: 32, yRadius: 32)
        rim.lineWidth = 2; rim.stroke()
    }
    static func tray(_ r: CGRect, _ radius: CGFloat) {
        Ink.c(0xFFFDF8, 0.9).setFill()
        NSBezierPath(roundedRect: r.offsetBy(dx: 0, dy: 2), xRadius: radius, yRadius: radius).fill()
        Ink.tray.setFill()
        NSBezierPath(roundedRect: r, xRadius: radius, yRadius: radius).fill()
    }
    /// Une piste : son numéro, son moteur ; en orange quand elle est choisie, barrée quand elle est muette.
    private func drawPart(_ k: Int) {
        let r = Panel.part(k), on = state.track == k, mute = state.muted >> UInt8(k) & 1 == 1
        (on ? Ink.orange : Ink.tray).setFill()
        NSBezierPath(roundedRect: r, xRadius: 8, yRadius: 8).fill()
        Ink.center(Ink.text("\(k + 1)", 13, on ? Ink.black : Ink.orange, bold: true), CGPoint(x: r.midX, y: r.minY + 10))
        Ink.center(Ink.text(state.engines[k], 10.5, on ? Ink.black : Ink.c(0xE8E4DC, mute ? 0.4 : 1), bold: on), CGPoint(x: r.midX, y: r.minY + 25))
        if mute { (on ? Ink.black : Ink.paper).setFill(); CGRect(x: r.minX + 10, y: r.minY + 24.5, width: r.width - 20, height: 1.5).fill() }
    }

    static func image(_ i: CGImage, _ r: CGRect, _ g: CGContext, smooth: Bool) {
        g.saveGState()
        g.interpolationQuality = smooth ? .high : .none
        g.translateBy(x: r.minX, y: r.maxY)
        g.scaleBy(x: 1, y: -1)
        g.draw(i, in: CGRect(origin: .zero, size: r.size))
        g.restoreGState()
    }

    private func drawFace(_ px: CGFloat) -> CGImage? {
        let w = Int((Panel.size.width * px).rounded(.up)), h = Int((Panel.size.height * px).rounded(.up))
        guard w > 0, let g = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        g.translateBy(x: 0, y: CGFloat(h))
        g.scaleBy(x: CGFloat(w) / Panel.size.width, y: -CGFloat(h) / Panel.size.height)
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(cgContext: g, flipped: true)

        PanelView.drawBody(g)
        let tray = PanelView.tray
        tray(Panel.bezel, 20); tray(Panel.buttonTray, 14); tray(Panel.octTray, 14); tray(Panel.keyTray, 22)
        tray(Panel.vu.insetBy(dx: -12, dy: -5), 8)

        for (c, r) in Panel.boxes where c.isKnob {
            let name: String
            if case .encoder(let e) = c { name = Panel.encoderNames[e] } else { name = "MASTER" }
            Ink.center(Ink.text(name, 11, Ink.black, bold: true, kern: 1), CGPoint(x: r.midX, y: r.minY - 20))
            // graduations : le volume a deux bouts, les autres tournent sans fin
            let small = r.width < 70, n = c == .master ? 11 : small ? 16 : 24
            for i in 0..<n {
                let a = c == .master ? 135 + 270 * CGFloat(i) / 10 : 360 * CGFloat(i) / CGFloat(n)
                let u = CGPoint(x: cos(a * .pi / 180), y: sin(a * .pi / 180)), ra = r.width / 2 + (small ? 3 : 5), len: CGFloat = small ? 3 : 4
                let p = NSBezierPath()
                p.move(to: CGPoint(x: r.midX + u.x * ra, y: r.midY + u.y * ra))
                p.line(to: CGPoint(x: r.midX + u.x * (ra + len), y: r.midY + u.y * (ra + len)))
                p.lineWidth = 1.2
                Ink.c(0x0A0A0A, 0.55).setStroke(); p.stroke()
            }
        }
        Ink.text("TARTANE", 27, Ink.black, bold: true, kern: 5).draw(at: CGPoint(x: 834, y: 343))
        Self.drawSail(CGPoint(x: 1010, y: 374), g)
        // les seize pas gravés sous les touches
        for (i, k) in Panel.whiteKeys.enumerated() {
            let r = Panel.box[.key(k)]!
            Ink.center(Ink.text("\(i + 1)", 10, i % 4 == 0 ? Ink.orange : Ink.c(0xE8E4DC, 0.5), bold: i % 4 == 0), CGPoint(x: r.midX, y: r.maxY + 13))
        }
        return g.makeImage()
    }

    /// La voile latine de la tartane, son antenne et trois traits d'eau.
    private static func drawSail(_ at: CGPoint, _ g: CGContext) {
        func line(_ a: CGPoint, _ b: CGPoint, _ w: CGFloat) { let p = NSBezierPath(); p.move(to: a); p.line(to: b); p.lineWidth = w; Ink.black.setStroke(); p.stroke() }
        func q(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: at.x + x, y: at.y + y) }
        let sail = NSBezierPath()
        sail.move(to: q(2, -9)); sail.line(to: q(40, -29)); sail.curve(to: q(31, -8), controlPoint1: q(38, -20), controlPoint2: q(35, -13)); sail.close()
        Ink.orange.setFill(); sail.fill()
        line(q(-2, -7), q(43, -31), 1.8); line(q(20, -24), q(20, -4), 1.8)
        let hull = NSBezierPath()
        hull.move(to: q(-4, -5)); hull.line(to: q(44, -5)); hull.line(to: q(37, 1)); hull.line(to: q(4, 1)); hull.close()
        Ink.black.setFill(); hull.fill()
        for (x, w) in [(52.0, 104.0), (60, 72), (68, 36)].enumerated().map({ (CGFloat($0.element.0), CGFloat($0.element.1)) }) { CGRect(x: at.x + x, y: at.y - 1 - (x - 52) * 0.75, width: w, height: 2.5).fill() }
    }

    /// Une trame Bayer d'ombre, un point pour deux.
    private static func dither() -> CGImage? {
        let bayer: [Double] = [0, 8, 2, 10, 12, 4, 14, 6, 3, 11, 1, 9, 15, 7, 13, 5]
        let w = Int(Panel.size.width / 2), h = Int(Panel.size.height / 2)
        var d = [UInt8](repeating: 0, count: w * h * 4)
        for y in 0..<h {
            for x in 0..<w {
                let v = Double(y) / Double(h), u = Double(x) / Double(w)
                let side = (u - 0.5) * 2
                if v * v * 0.42 + side * side * side * side * 0.3 - 0.03 > (bayer[(y & 3) * 4 + (x & 3)] + 0.5) / 16 {
                    let i = (y * w + x) * 4         // crème plus sombre, prémultiplié et opaque
                    d[i] = 0xCB; d[i + 1] = 0xC5; d[i + 2] = 0xBA; d[i + 3] = 255
                }
            }
        }
        return CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue), provider: CGDataProvider(data: Data(d) as CFData)!,
                       decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }

    static func cap(_ r: CGRect, _ radius: CGFloat, down: Bool, fill: NSColor) -> CGRect {
        let top = down ? r.offsetBy(dx: 0, dy: 3) : r
        Ink.slot.setFill()
        NSBezierPath(roundedRect: r.offsetBy(dx: 0, dy: 4), xRadius: radius, yRadius: radius).fill()
        fill.setFill()
        let p = NSBezierPath(roundedRect: top, xRadius: radius, yRadius: radius)
        p.fill()
        Ink.edge.setStroke()
        let line = NSBezierPath(roundedRect: top.insetBy(dx: 0.75, dy: 0.75), xRadius: radius, yRadius: radius)
        line.lineWidth = 1.5; line.stroke()
        return top
    }

    private func locked(_ c: Control, _ r: CGRect) {
        guard held[c]?.contains("verrou") == true else { return }
        Ink.paper.setStroke()
        let p = NSBezierPath(roundedRect: r.insetBy(dx: -3, dy: -3), xRadius: 11, yRadius: 11)
        p.lineWidth = 1.5; p.setLineDash([4, 3], count: 2, phase: 0); p.stroke()
    }

    private func drawButton(_ b: Int, _ r: CGRect) {
        let light = CGFloat(state.lights[b]) / 255, lit = light > 0.5, c = Control.button(b)
        let top = Self.cap(r, 9, down: held[c] != nil, fill: Ink.glow(Ink.cap, light < 0.2 ? light * 0.3 : light))
        let legend = showLegends ? legends[c] : nil
        Ink.center(Ink.text(Panel.buttonNames[b], 12, lit ? Ink.black : Ink.paper, bold: true), CGPoint(x: top.midX, y: top.midY - (legend == nil ? 0 : 6)))
        if let l = legend { Ink.center(Ink.text(l, 9, lit ? Ink.c(0x0A0A0A, 0.7) : Ink.c(0xE8E4DC, 0.45)), CGPoint(x: top.midX, y: top.maxY - 11)) }
        locked(c, r)
    }

    private func drawKey(_ k: Int, _ r: CGRect) {
        let light = CGFloat(state.lights[14 + k]) / 255, c = Control.key(k), black = Panel.blackKeys.contains(k)
        let top = Self.cap(r, 12, down: held[c] != nil, fill: black ? Ink.cap : Ink.c(0x393531))
        let slot = CGRect(x: top.midX - 4, y: top.minY + 16, width: 8, height: top.height - 58)
        if light > 0.2 {
            Ink.c(0xF97316, 0.28 * light).setFill()
            NSBezierPath(roundedRect: slot.insetBy(dx: -5, dy: -5), xRadius: 9, yRadius: 9).fill()
        }
        Ink.glow(Ink.slot, light).setFill()
        NSBezierPath(roundedRect: slot, xRadius: 4, yRadius: 4).fill()
        if showLegends, let l = legends[c] { Ink.center(Ink.text(l, 12, Ink.c(0xE8E4DC, 0.6)), CGPoint(x: top.midX, y: top.maxY - 20)) }
        locked(c, r)
    }

    private func drawKnob(_ c: Control, _ r: CGRect, _ g: CGContext) {
        Ink.c(0x0A0A0A, 0.25).setFill(); NSBezierPath(ovalIn: r.offsetBy(dx: 0, dy: 5)).fill()
        Ink.tray.setFill(); NSBezierPath(ovalIn: r).fill()
        let deg = c == .master ? -135 + 270 * CGFloat(master) / 1023 : angle[c] ?? 0
        g.saveGState()
        g.translateBy(x: r.midX, y: r.midY)
        g.rotate(by: deg * .pi / 180)
        let rad = r.width / 2
        for i in 0..<30 {                               // la moletage du bord, qui tourne avec le bouton
            let a = CGFloat(i) * .pi / 15, p = NSBezierPath()
            p.move(to: CGPoint(x: cos(a) * (rad - 1), y: sin(a) * (rad - 1)))
            p.line(to: CGPoint(x: cos(a) * (rad - 6), y: sin(a) * (rad - 6)))
            p.lineWidth = 1.5; Ink.edge.setStroke(); p.stroke()
        }
        Ink.cap.setFill(); NSBezierPath(ovalIn: CGRect(x: -rad + 7, y: -rad + 7, width: 2 * rad - 14, height: 2 * rad - 14)).fill()
        Ink.orange.setFill()
        NSBezierPath(roundedRect: CGRect(x: -2, y: -rad + 2, width: 4, height: rad * 0.55), xRadius: 2, yRadius: 2).fill()
        g.restoreGState()
    }

    private func drawMeter() {
        let n = 36, w = Panel.vu.width / CGFloat(n)
        for (row, v) in [level.0, level.1].enumerated() {
            for i in 0..<n {
                let on = CGFloat(i) < v * CGFloat(n) - 0.01
                (on ? (i >= 30 ? Ink.orange : Ink.paper) : Ink.c(0x2A2725)).setFill()
                CGRect(x: Panel.vu.minX + CGFloat(i) * w, y: Panel.vu.minY + CGFloat(row) * 17, width: w - 2.5, height: 13).fill()
            }
        }
    }

    private func drawPort(_ r: CGRect, _ title: String, _ text: String, lamp: Bool? = nil) {
        Ink.tray.setFill()
        NSBezierPath(roundedRect: r, xRadius: 8, yRadius: 8).fill()
        let tag = Ink.text(title, 10, Ink.orange, bold: true, kern: 1), left: CGFloat = lamp == nil ? 76 : 60
        tag.draw(at: CGPoint(x: r.minX + (lamp == nil ? 12 : 30), y: r.midY - tag.size().height / 2))
        if let on = lamp {                              // une prise DIN ; elle ne s'allume qu'à un vrai message
            let c = CGPoint(x: r.minX + 16, y: r.midY)
            (on ? Ink.orange : Ink.edge).setFill()
            NSBezierPath(ovalIn: CGRect(x: c.x - 9, y: c.y - 9, width: 18, height: 18)).fill()
            Ink.slot.setFill()
            NSBezierPath(ovalIn: CGRect(x: c.x - 7, y: c.y - 7, width: 14, height: 14)).fill()
            (on ? Ink.orange : Ink.paper).setFill()
            for i in 0..<5 {
                let a = CGFloat(i) * .pi / 4
                NSBezierPath(ovalIn: CGRect(x: c.x + cos(a) * 4.6 - 1.1, y: c.y - 1 + sin(a) * 4.6 - 1.1, width: 2.2, height: 2.2)).fill()
            }
        }
        var name = text
        while name.count > 1, Ink.text(name, 11.5, Ink.paper).size().width > r.width - left - 28 { name = String(name.dropLast(name.hasSuffix("…") ? 2 : 1)) + "…" }
        let t = Ink.text(name, 11.5, Ink.paper)
        t.draw(at: CGPoint(x: r.minX + left, y: r.midY - t.size().height / 2))
        let p = NSBezierPath()
        p.move(to: CGPoint(x: r.maxX - 23, y: r.midY - 3)); p.line(to: CGPoint(x: r.maxX - 13, y: r.midY - 3)); p.line(to: CGPoint(x: r.maxX - 18, y: r.midY + 4)); p.close()
        Ink.orange.setFill(); p.fill()
    }

    static func status(_ s: tm_state_t) -> (String, NSColor) {
        let soft = Ink.c(0xE8E4DC, 0.5)
        guard let l = s.letter else { return s.changed && !s.restores ? ("NON ENREGISTRÉ", Ink.orange) : ("HORS PROJET", soft) }
        let name = s.projectName.map { "\(l) · \($0)" } ?? l
        return ("PROJET " + name + (s.changed ? " · MODIFIÉ" : " · ENREGISTRÉ"), s.changed ? Ink.orange : soft)
    }
    private func drawCaption() {
        let y = captionBox.minY + 9
        let said = hover.map(Panel.hint) ?? port ?? guestHint
        let left = said ?? "Espace : lecture · clic droit : garder enfoncé · molette ou glisser : tourner"
        Ink.text(left, 11.5, Ink.c(0xE8E4DC, said == nil ? 0.5 : 0.95)).draw(at: CGPoint(x: 10, y: y))
        var (right, color) = Self.status(state)
        if let p = problem { right = p; color = Ink.orange }
        let t = Ink.text(right, 11.5, color, bold: true)
        t.draw(at: CGPoint(x: captionBox.maxX - 10 - t.size().width, y: y))
    }
}
