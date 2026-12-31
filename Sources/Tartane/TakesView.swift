// SPDX-License-Identifier: GPL-3.0-only
import AppKit
import AVFoundation

final class Take {
    let url: URL, date: Date
    var seconds = 0.0, peaks: [Float]?, stems: [URL] = []
    init(_ u: URL, _ d: Date) { url = u; date = d }
    var name: String { url.deletingPathExtension().lastPathComponent }
}

/// L'étagère sous la machine : la touche d'enregistrement, la prise qui s'écrit, puis les prises gardées, étiquettes de papier.
final class TakesView: NSView, NSDraggingSource {
    static let design = CGSize(width: PanelView.design.width, height: 104)
    private static let tile = CGSize(width: 240, height: 84), first: CGFloat = 212, gap: CGFloat = 10

    let recorder = Recorder()
    var onHint: ((String?) -> Void)?
    /// Une nouvelle à lire : le survol ne l'efface pas tout de suite.
    var onSay: ((String) -> Void)?
    /// La carte son de la machine, pour que l'écoute sorte au même endroit.
    var outputUID: (() -> String?)?
    var muted = false
    private(set) var takes: [Take] = []
    private var player: AVAudioPlayer?, playing: Take?
    private var scroll: CGFloat = 0, live = Recorder.Live(), pressed: (take: Take, at: CGPoint, stems: Bool)?, dragged = false, recDown = false
    private var timer: Timer?
    private let reading = DispatchQueue(label: "tartane.ondes", qos: .utility)

    override init(frame: NSRect) {
        super.init(frame: frame)
        recorder.split = UserDefaults.standard.bool(forKey: "prise.pistes")
        recorder.onClip = { [weak self] n in self?.onSay?("PISTES TROP FORTES, ÉCRÊTÉES : \(n) — baisse MASTER et recommence") }
        recorder.onTake = { [weak self] _ in self?.reload(); self?.scroll = 0 }
        let t = Timer(timeInterval: 1 / 30, repeats: true) { [weak self] _ in self?.tick() }
        RunLoop.main.add(t, forMode: .common)
        timer = t
        reload()
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    override var isOpaque: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for e: NSEvent?) -> Bool { true }

    func tick() {
        let was = live
        live = recorder.state
        if let p = player, !p.isPlaying { player = nil; playing = nil; needsDisplay = true }
        if live.phase != .idle || was.phase != live.phase || player != nil || was.problem != live.problem { needsDisplay = true }
    }

    // MARK: les fichiers

    func reload() {
        let keys: [URLResourceKey] = [.creationDateKey]
        let files = (try? FileManager.default.contentsOfDirectory(at: Recorder.folder, includingPropertiesForKeys: keys, options: .skipsHiddenFiles)) ?? []
        let old = Dictionary(takes.map { ($0.url.path, $0) }, uniquingKeysWith: { a, _ in a })
        takes = files.filter { $0.pathExtension.lowercased() == "wav" }.map { u in
            let d = (try? u.resourceValues(forKeys: Set(keys)))?.creationDate ?? .distantPast
            if let t = old[u.path], t.date == d { return t }
            return Take(u, d)
        }.sorted { ($0.date, $0.name) > ($1.date, $1.name) }
        for t in takes {
            let s = (try? FileManager.default.contentsOfDirectory(at: Recorder.stemFolder(t.url), includingPropertiesForKeys: nil, options: .skipsHiddenFiles)) ?? []
            t.stems = s.filter { $0.pathExtension.lowercased() == "wav" }.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
        }
        for t in takes where t.peaks == nil {
            reading.async { [weak self] in
                let (s, p) = TakesView.read(t.url)
                DispatchQueue.main.async { t.seconds = s; t.peaks = p; self?.needsDisplay = true }
            }
        }
        clampScroll()
        needsDisplay = true
    }
    /// La durée et l'onde, en 104 barres.
    static func read(_ u: URL) -> (Double, [Float]) {
        guard let f = try? AVAudioFile(forReading: u), f.length > 0, let b = AVAudioPCMBuffer(pcmFormat: f.processingFormat, frameCapacity: 65_536) else { return (0, []) }
        var out = [Float](repeating: 0, count: 104), at = 0
        while at < Int(f.length), (try? f.read(into: b)) != nil, b.frameLength > 0, let c = b.floatChannelData {
            for i in 0..<Int(b.frameLength) {
                let k = min(103, (at + i) * 104 / Int(f.length))
                for ch in 0..<Int(b.format.channelCount) { out[k] = max(out[k], abs(c[ch][i])) }
            }
            at += Int(b.frameLength)
        }
        return (Double(f.length) / f.processingFormat.sampleRate, out)
    }

    // MARK: géométrie

    private var scale: CGFloat { bounds.width / Self.design.width }
    private func point(_ e: NSEvent) -> CGPoint {
        let p = convert(e.locationInWindow, from: nil)
        return CGPoint(x: p.x / scale, y: p.y / scale)
    }
    private let button = CGRect(x: 32, y: 14, width: 60, height: 60)
    private var shelf: CGRect { CGRect(x: Self.first, y: 0, width: Self.design.width - Self.first - PanelView.margin, height: Self.design.height) }
    private let mode = CGRect(x: 106, y: 61, width: 84, height: 19)
    /// Sur une étiquette, le tiroir noir qui contient ses pistes.
    private func strip(_ r: CGRect) -> CGRect { CGRect(x: r.maxX - 44, y: r.minY + 6, width: 36, height: 44) }
    private func onStrip(_ p: CGPoint) -> Take? { hit(p).flatMap { t in !t.stems.isEmpty && strip(box(takes.firstIndex { $0 === t }!)).contains(p) ? t : nil } }
    private var liveShown: Bool { live.phase == .running }
    private func box(_ i: Int) -> CGRect {
        CGRect(x: Self.first + CGFloat(i + (liveShown ? 1 : 0)) * (Self.tile.width + Self.gap) - scroll, y: 4, width: Self.tile.width, height: Self.tile.height)
    }
    private func clampScroll() {
        let n = CGFloat(takes.count + (liveShown ? 1 : 0))
        scroll = max(0, min(scroll, n * (Self.tile.width + Self.gap) - Self.gap - shelf.width))
    }
    private func hit(_ p: CGPoint) -> Take? { shelf.contains(p) ? takes.indices.first { box($0).contains(p) }.map { takes[$0] } : nil }

    // MARK: gestes

    override func mouseDown(with e: NSEvent) {
        let p = point(e)
        if e.modifierFlags.contains(.control) { return rightMouseDown(with: e) }
        dragged = false
        if button.insetBy(dx: -6, dy: -6).contains(p) { recDown = true; recorder.toggle(); needsDisplay = true } else { if mode.contains(p) { return toggleSplit() }; pressed = hit(p).map { ($0, p, onStrip(p) != nil) } }
    }
    override func mouseDragged(with e: NSEvent) {
        guard let (t, at, apart) = pressed, !dragged, hypot(point(e).x - at.x, point(e).y - at.y) > 5, let i = takes.firstIndex(where: { $0 === t }) else { return }
        dragged = true
        let item = NSDraggingItem(pasteboardWriter: t.url as NSURL), r = box(i)
        let f = CGRect(x: r.minX * scale, y: r.minY * scale, width: r.width * scale, height: r.height * scale)
        item.setDraggingFrame(f, contents: NSImage(size: f.size, flipped: true) { [weak self] _ in
            guard let self, let g = NSGraphicsContext.current?.cgContext else { return false }
            g.scaleBy(x: self.scale, y: self.scale)
            self.drawTake(t, CGRect(origin: .zero, size: r.size))
            return true
        })
        guard apart else { beginDraggingSession(with: [item], event: e, source: self); return }
        let s = strip(CGRect(origin: .zero, size: r.size)), from = strip(r)
        let items = t.stems.enumerated().map { i, u -> NSDraggingItem in
            let d = NSDraggingItem(pasteboardWriter: u as NSURL)
            d.setDraggingFrame(CGRect(x: (from.minX + CGFloat(i) * 4) * scale, y: (from.minY + CGFloat(i) * 2) * scale, width: s.width * scale, height: s.height * scale), contents: NSImage(size: CGSize(width: s.width * scale, height: s.height * scale), flipped: true) { [weak self] _ in
                guard let self, let g = NSGraphicsContext.current?.cgContext else { return false }
                g.scaleBy(x: self.scale, y: self.scale)
                self.drawStrip(t, CGRect(origin: .zero, size: s.size))
                return true
            })
            return d
        }
        beginDraggingSession(with: items, event: e, source: self)
    }
    func toggleSplit() {
        guard live.phase == .idle else { onSay?("les pistes séparées se choisissent avant la prise"); return }
        recorder.split.toggle()
        UserDefaults.standard.set(recorder.split, forKey: "prise.pistes")
        needsDisplay = true
    }
    override func mouseUp(with e: NSEvent) {
        if let (t, _, _) = pressed, !dragged { listen(t) }
        pressed = nil; recDown = false; needsDisplay = true
    }
    func draggingSession(_ s: NSDraggingSession, sourceOperationMaskFor c: NSDraggingContext) -> NSDragOperation { .copy }
    func draggingSession(_ s: NSDraggingSession, endedAt p: NSPoint, operation: NSDragOperation) { pressed = nil }

    override func scrollWheel(with e: NSEvent) {
        let d = abs(e.scrollingDeltaX) > abs(e.scrollingDeltaY) ? e.scrollingDeltaX : e.scrollingDeltaY
        scroll -= e.hasPreciseScrollingDeltas ? d : d * 30
        clampScroll(); needsDisplay = true
    }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }
    override func mouseMoved(with e: NSEvent) {
        let p = point(e)
        if button.insetBy(dx: -6, dy: -6).contains(p) { onHint?("ENREGISTRER (⌘R) — attend le premier son ou PLAY, puis écrit un WAV 24 bits") } else if mode.contains(p) {
            onHint?(recorder.split ? "PISTES : le mix, plus un WAV par piste et un pour les effets, calés ensemble" : "MIX : un seul WAV — clic pour prendre aussi les pistes séparées")
        } else if let t = onStrip(p) {
            onHint?("glisser : \(t.stems.count) pistes séparées, calées ensemble, vers Logic ou le Finder")
        } else if hit(p) != nil {
            onHint?("clic : écouter · glisser : vers le Finder, Logic… · clic droit : renommer, montrer, corbeille")
        } else { onHint?(nil) }
    }
    override func mouseExited(with e: NSEvent) { onHint?(nil) }

    func listen(_ t: Take) {
        let same = playing === t
        player?.stop(); player = nil; playing = nil
        needsDisplay = true
        guard !same else { return }
        guard let p = try? AVAudioPlayer(contentsOf: t.url) else { return reload() }     // déplacée ou effacée ailleurs
        p.currentDevice = outputUID?()
        p.volume = muted ? 0 : 1
        if p.play() { player = p; playing = t }
    }
    var isListening: Bool { player?.isPlaying == true }

    override func rightMouseDown(with e: NSEvent) {
        guard let t = hit(point(e)) else { return }
        let m = NSMenu()
        let apart = t.stems.isEmpty ? [] : [("Montrer les pistes séparées", #selector(revealStems))]
        for (title, a) in [("Renommer…", #selector(rename)), ("Montrer dans le Finder", #selector(reveal))] + apart + [(t.stems.isEmpty ? "Mettre à la corbeille" : "Mettre à la corbeille, pistes comprises", #selector(trash))] {
            let i = NSMenuItem(title: title, action: a, keyEquivalent: "")
            i.target = self; i.representedObject = t; m.addItem(i)
        }
        NSMenu.popUpContextMenu(m, with: e, for: self)
    }
    @objc private func reveal(_ i: NSMenuItem) { if let t = i.representedObject as? Take { NSWorkspace.shared.activateFileViewerSelecting([t.url]) } }
    @objc private func revealStems(_ i: NSMenuItem) { if let t = i.representedObject as? Take { NSWorkspace.shared.activateFileViewerSelecting(t.stems) } }
    @objc private func trash(_ i: NSMenuItem) {
        guard let t = i.representedObject as? Take else { return }
        if playing === t { listen(t) }
        attempt("La prise n'a pas pu être mise à la corbeille.") {
            try FileManager.default.trashItem(at: t.url, resultingItemURL: nil)
            if !t.stems.isEmpty { try FileManager.default.trashItem(at: Recorder.stemFolder(t.url), resultingItemURL: nil) }
        }
    }
    @objc private func rename(_ i: NSMenuItem) {
        guard let t = i.representedObject as? Take else { return }
        let a = NSAlert(), field = NSTextField(string: t.name)
        field.frame = CGRect(x: 0, y: 0, width: 320, height: 24)
        a.messageText = "Renommer la prise"
        a.accessoryView = field
        a.addButton(withTitle: "Renommer"); a.addButton(withTitle: "Annuler")
        a.window.initialFirstResponder = field
        guard a.runModal() == .alertFirstButtonReturn else { return }
        let n = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        guard !n.isEmpty, !n.hasPrefix("."), n != t.name else { return }
        if playing === t { listen(t) }
        // moveItem refuse d'écraser un fichier du même nom : l'erreur est montrée.
        attempt("La prise n'a pas pu être renommée.") { try TakesView.move(t, to: n) }
    }
    /// La prise et ses pistes changent de nom ensemble, ou pas du tout.
    static func move(_ t: Take, to n: String) throws {
        let to = t.url.deletingLastPathComponent().appendingPathComponent(n + ".wav"), f = FileManager.default
        try f.moveItem(at: t.url, to: to)
        guard !t.stems.isEmpty else { return }
        do { try f.moveItem(at: Recorder.stemFolder(t.url), to: Recorder.stemFolder(to)) } catch { try? f.moveItem(at: to, to: t.url); throw error }
    }
    private func attempt(_ message: String, _ f: () throws -> Void) {
        do { try f() } catch {
            let a = NSAlert()
            a.messageText = message; a.informativeText = error.localizedDescription
            a.runModal()
        }
        reload()
    }

    // MARK: dessin

    override func draw(_ dirty: NSRect) {
        guard let g = NSGraphicsContext.current?.cgContext else { return }
        Ink.black.setFill(); bounds.fill()
        g.saveGState()
        g.scaleBy(x: scale, y: scale)
        drawButton()
        NSBezierPath(rect: shelf).addClip()
        if liveShown { drawLive(CGRect(x: Self.first - scroll, y: 4, width: Self.tile.width, height: Self.tile.height)) }
        for (i, t) in takes.enumerated() where box(i).intersects(shelf) { drawTake(t, box(i)) }
        if takes.isEmpty, !liveShown {
            let r = CGRect(x: Self.first, y: 4, width: shelf.width, height: Self.tile.height).insetBy(dx: 1, dy: 1), p = NSBezierPath(roundedRect: r, xRadius: 8, yRadius: 8)
            p.setLineDash([5, 5], count: 2, phase: 0); Ink.edge.setStroke(); p.stroke()
            Ink.center(Ink.text("Tes prises se rangeront ici : un clic pour écouter, un glisser vers Logic ou le Finder", 12, Ink.c(0xE8E4DC, 0.5)), CGPoint(x: r.midX, y: r.midY))
        }
        g.restoreGState()
    }

    static func clock(_ s: Double) -> String { String(format: "%d:%04.1f", Int(s) / 60, floor(s.truncatingRemainder(dividingBy: 60) * 10) / 10) }

    private func drawButton() {
        let on = live.phase != .idle, r = button.offsetBy(dx: 0, dy: recDown || on ? 3 : 0)
        Ink.slot.setFill(); NSBezierPath(roundedRect: button.offsetBy(dx: 0, dy: 5), xRadius: 14, yRadius: 14).fill()
        Ink.cap.setFill()
        let p = NSBezierPath(roundedRect: r, xRadius: 14, yRadius: 14); p.fill()
        Ink.edge.setStroke(); p.lineWidth = 1.5; p.stroke()
        let c = CGRect(x: r.midX - 12, y: r.midY - 12, width: 24, height: 24)
        let blink = live.phase == .waiting && Int(CACurrentMediaTime() * 3) % 2 == 0
        (blink ? Ink.edge : Ink.orange).setFill()
        (live.phase == .running ? NSBezierPath(rect: c.insetBy(dx: 2, dy: 2)) : NSBezierPath(ovalIn: c)).fill()
        let (top, low): (String, String)
        switch live.phase {
        case .idle: (top, low) = ("PRISE", takes.isEmpty ? "WAV 24 bits" : takes.count == 1 ? "1 prise" : "\(takes.count) prises")
        case .waiting: (top, low) = ("PRÊT", "attend le son")
        case .running: (top, low) = (Self.clock(live.seconds), "en cours")
        }
        Ink.text(top, 15, live.phase == .idle ? Ink.paper : Ink.orange, bold: true).draw(at: CGPoint(x: 106, y: 15))
        Ink.text(low, 10.5, Ink.c(0xE8E4DC, 0.55)).draw(at: CGPoint(x: 106, y: 36))
        // un inverseur : le mix seul, ou le mix et ses pistes
        let apart = recorder.split, slot = NSBezierPath(roundedRect: mode, xRadius: 5, yRadius: 5)
        Ink.slot.setFill(); slot.fill(); Ink.edge.setStroke(); slot.lineWidth = 1; slot.stroke()
        let left = CGRect(x: mode.minX, y: mode.minY, width: 32, height: mode.height), right = CGRect(x: left.maxX, y: mode.minY, width: mode.width - 32, height: mode.height)
        (live.phase == .idle ? Ink.paper : Ink.edge).setFill()
        NSBezierPath(roundedRect: (apart ? right : left).insetBy(dx: 2, dy: 2), xRadius: 3.5, yRadius: 3.5).fill()
        let dark = live.phase == .idle ? Ink.black : Ink.paper, dim = Ink.c(0xE8E4DC, 0.45)
        Ink.center(Ink.text("MIX", 9, apart ? dim : dark, bold: true), CGPoint(x: left.midX, y: left.midY))
        Ink.center(Ink.text("PISTES", 9, apart ? dark : dim, bold: true), CGPoint(x: right.midX, y: right.midY))
    }
    /// Cinq rails : ceux des pistes qui ont sonné sont allumés, le dernier est celui des effets.
    private func drawStrip(_ t: Take, _ r: CGRect) {
        Ink.tray.setFill(); NSBezierPath(roundedRect: r, xRadius: 5, yRadius: 5).fill()
        let there = Set(t.stems.compactMap { $0.lastPathComponent.first?.wholeNumberValue })
        for k in 0..<5 {
            (there.contains(k + 1) ? Ink.orange : Ink.edge).setFill()
            CGRect(x: r.minX + 6, y: r.minY + 7 + CGFloat(k) * 7, width: k == 4 ? 12 : r.width - 12, height: 3).fill()
        }
    }

    private func bars(_ peaks: ArraySlice<Float>, _ r: CGRect, _ color: (Int) -> NSColor) {
        for (i, v) in peaks.enumerated() {
            let h = max(1.5, min(1, CGFloat(v).squareRoot() * 1.15) * r.height)
            color(i).setFill()
            CGRect(x: r.minX + CGFloat(i) * r.width / 104, y: r.midY - h / 2, width: r.width / 104 - 0.7, height: h).fill()
        }
    }
    private func drawLive(_ r: CGRect) {
        Ink.tray.setFill()
        let p = NSBezierPath(roundedRect: r, xRadius: 8, yRadius: 8); p.fill()
        Ink.orange.setStroke(); p.lineWidth = 1.5; p.stroke()
        bars(live.peaks.suffix(104), CGRect(x: r.minX + 12, y: r.minY + 10, width: r.width - 24, height: r.height - 20)) { _ in Ink.orange }
    }
    private func drawTake(_ t: Take, _ r: CGRect) {
        Ink.paper.setFill()
        NSBezierPath(roundedRect: r, xRadius: 8, yRadius: 8).fill()
        let on = playing === t, wave = CGRect(x: r.minX + 40, y: r.minY + 8, width: r.width - (t.stems.isEmpty ? 52 : 92), height: 40)
        if !t.stems.isEmpty { drawStrip(t, strip(r)) }
        let at = on ? (player.map { $0.duration > 0 ? $0.currentTime / $0.duration : 0 } ?? 0) : 0
        if let k = t.peaks { bars(k[...], wave) { on && Double($0) / 104 <= at ? Ink.orange : Ink.black } }
        (on ? Ink.orange : Ink.black).setFill()
        let c = CGPoint(x: r.minX + 21, y: wave.midY), p = NSBezierPath()
        if on { CGRect(x: c.x - 7, y: c.y - 7, width: 14, height: 14).fill() } else {
            p.move(to: CGPoint(x: c.x - 6, y: c.y - 9)); p.line(to: CGPoint(x: c.x + 9, y: c.y)); p.line(to: CGPoint(x: c.x - 6, y: c.y + 9)); p.close(); p.fill()
        }
        Ink.c(0x0A0A0A, 0.25).setFill(); CGRect(x: r.minX + 10, y: r.minY + 55, width: r.width - 20, height: 1).fill()
        let time = Ink.text(t.peaks == nil ? "…" : Self.clock(on ? player?.currentTime ?? 0 : t.seconds), 10, Ink.black, bold: true)
        time.draw(at: CGPoint(x: r.maxX - 11 - time.size().width, y: r.minY + 62))
        let style = NSMutableParagraphStyle(); style.lineBreakMode = .byTruncatingMiddle
        let name = NSMutableAttributedString(attributedString: Ink.text(t.name.hasPrefix("Tartane ") ? String(t.name.dropFirst(8)) : t.name, 10, Ink.c(0x0A0A0A, 0.75)))
        name.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: name.length))
        name.draw(with: CGRect(x: r.minX + 11, y: r.minY + 62, width: r.width - 30 - time.size().width, height: 14), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
    }
}

/// La machine en haut, l'étagère dessous, à la même échelle.
final class Desk: NSView {
    static let design = CGSize(width: PanelView.design.width, height: PanelView.design.height + TakesView.design.height)
    let machine = PanelView(frame: CGRect(origin: .zero, size: PanelView.design)), shelf = TakesView(frame: CGRect(origin: .zero, size: TakesView.design))
    private var said = -10.0
    override init(frame: NSRect) {
        super.init(frame: frame)
        addSubview(machine); addSubview(shelf)
        shelf.onHint = { [weak self] h in if let self, CACurrentMediaTime() > self.said + 5 { self.machine.guestHint = h } }
        shelf.onSay = { [weak self] s in self?.said = CACurrentMediaTime(); self?.machine.guestHint = s }
        place()
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    override func setFrameSize(_ s: NSSize) { super.setFrameSize(s); place() }
    private func place() {
        let k = min(bounds.width / Desk.design.width, bounds.height / Desk.design.height), w = Desk.design.width * k
        let x = (bounds.width - w) / 2, y = (bounds.height - Desk.design.height * k) / 2
        machine.frame = CGRect(x: x, y: y, width: w, height: PanelView.design.height * k)
        shelf.frame = CGRect(x: x, y: y + PanelView.design.height * k, width: w, height: TakesView.design.height * k)
        machine.needsDisplay = true; shelf.needsDisplay = true
    }
    override func draw(_ r: NSRect) { Ink.black.setFill(); r.fill() }
}
