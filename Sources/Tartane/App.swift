// SPDX-License-Identifier: GPL-3.0-only
import AppKit
import CTartane

final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate, NSMenuItemValidation, NSMenuDelegate {
    private let memory = Memory(), audio = Audio(), midi = MIDI()
    private var window: NSWindow!, desk: Desk!
    private var view: PanelView { desk.machine }
    private var shelf: TakesView { desk.shelf }
    private var lastFlush = 0.0

    func applicationDidFinishLaunching(_ n: Notification) {
        memory.boot()
        desk = Desk(frame: CGRect(origin: .zero, size: Desk.design))
        shelf.muted = audio.muted
        shelf.outputUID = { [weak self] in self?.audio.device?.uid }
        view.onTick = { [weak self] in self?.housekeeping() }
        view.outputMenu = { [weak self] in let m = NSMenu(); self?.fillOutputs(m); return m }
        view.inputMenu = { [weak self] in let m = NSMenu(); self?.fillInputs(m); return m }
        view.targetMenu = { [weak self] in let m = NSMenu(); self?.fillTargets(m); return m }
        let room = NSScreen.main?.visibleFrame.size ?? Desk.design
        let k = min(1, (room.width - 40) / Desk.design.width, (room.height - 60) / Desk.design.height)
        window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: Desk.design.width * k, height: Desk.design.height * k),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        window.title = "Tartane"
        window.appearance = NSAppearance(named: .darkAqua)
        window.backgroundColor = Ink.black
        window.titlebarAppearsTransparent = true
        window.contentAspectRatio = Desk.design
        window.contentMinSize = CGSize(width: Desk.design.width * 0.5, height: Desk.design.height * 0.5)
        window.contentView = desk
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.center()
        window.setFrameAutosaveName("machine et prises")
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(view)
        NSApp.activate(ignoringOtherApps: true)
        audio.start()
        midi.start()
        view.output = audio.label
        view.input = midi.label
        view.target = midi.targetLabel
    }
    private func housekeeping() {
        let now = CACurrentMediaTime()
        guard now - lastFlush > 0.5 else { return }
        lastFlush = now
        memory.flush()
        view.problem = memory.problem ?? shelf.recorder.state.problem ?? audio.problem
        view.output = audio.label
        view.input = midi.label
        view.target = midi.targetLabel
    }

    func windowDidResignKey(_ n: Notification) { view.releaseAll() }
    func windowDidBecomeKey(_ n: Notification) { shelf.reload() }     // des fichiers ont pu bouger dans le Finder
    /// Fermer la fenêtre, c'est quitter : la question se pose donc avant.
    func windowShouldClose(_ w: NSWindow) -> Bool { NSApp.terminate(nil); return false }

    /// La machine garde la musique en cours dans sa mémoire et la reprend au rallumage : rien à demander,
    /// sauf si on lui a dit de ne pas le faire (MENU > RESTORE LAST) ou si l'écriture échoue.
    func applicationShouldTerminate(_ app: NSApplication) -> NSApplication.TerminateReply {
        view.releaseAll()
        shelf.recorder.finish()
        let start = CACurrentMediaTime()
        tm_keep()
        let t = Timer(timeInterval: 0.02, repeats: true) { t in
            let r = tm_keep_result(), late = CACurrentMediaTime() - start > 3
            guard r != 0 || late else { return }
            t.invalidate()
            let lost = r != 1 && tm_state().changed
            DispatchQueue.main.async { NSApp.reply(toApplicationShouldTerminate: (!lost || self.leaveAnyway()) && self.finish() == .terminateNow) }
        }
        RunLoop.main.add(t, forMode: .common)
        RunLoop.main.add(t, forMode: .modalPanel)
        return .terminateLater
    }
    private func leaveAnyway() -> Bool {
        let a = NSAlert()
        a.messageText = "La musique en cours n'est pas enregistrée."
        a.informativeText = tm_state().restores ? "La machine n'a pas pu la garder. Enregistre-la dans un projet (Machine > Enregistrer dans), ou quitte sans elle."
            : "RESTORE LAST est coupé dans le menu de la machine : elle ne reprendra pas cette musique. Enregistre-la dans un projet (Machine > Enregistrer dans), ou quitte sans elle."
        a.addButton(withTitle: "Rester")
        a.addButton(withTitle: "Quitter sans enregistrer").hasDestructiveAction = true
        return a.runModal() == .alertSecondButtonReturn
    }

    private func finish() -> NSApplication.TerminateReply {
        guard memory.flush() else {
            let a = NSAlert()
            a.messageText = "La mémoire n'a pas pu être écrite sur le disque."
            a.informativeText = memory.problem ?? ""
            a.addButton(withTitle: "Rester")
            a.addButton(withTitle: "Quitter quand même")
            if a.runModal() == .alertFirstButtonReturn { return .terminateCancel }
            audio.stop(); midi.stop()
            return .terminateNow
        }
        audio.stop(); midi.stop()
        return .terminateNow
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ s: NSApplication) -> Bool { true }

    // MARK: la sortie son

    func menuNeedsUpdate(_ m: NSMenu) {
        switch m.title {
        case "MIDI":
            m.removeAllItems()
            for (title, fill) in [("Recevoir de", fillInputs), ("Envoyer vers", fillTargets)] {
                let i = NSMenuItem(title: title, action: nil, keyEquivalent: ""), s = NSMenu(title: title)
                fill(s); i.submenu = s; m.addItem(i)
            }
        case "Enregistrer dans":
            m.removeAllItems()
            var s = [tm_slot_t](repeating: tm_slot_t(), count: 4)
            tm_slots(&s)
            for k in 0..<4 {
                let n = withUnsafeBytes(of: s[k].name) { tm_text($0[...]) }, i = NSMenuItem(title: ["A", "B", "C", "D"][k] + (s[k].filled ? n.isEmpty ? " — sans nom" : " — " + n : " — vide"), action: #selector(saveInto), keyEquivalent: "")
                i.target = self; i.tag = k; i.state = tm_state().slot == k ? .on : .off
                i.representedObject = s[k].filled
                m.addItem(i)
            }
        default: fillOutputs(m)
        }
    }
    private func fillOutputs(_ m: NSMenu) {
        m.removeAllItems()
        func add(_ title: String, _ uid: String?) {
            let i = NSMenuItem(title: title, action: #selector(chooseOutput), keyEquivalent: "")
            i.target = self; i.representedObject = uid; i.state = audio.chosen == uid ? .on : .off
            m.addItem(i)
        }
        let all = Device.all()
        add("Suivre la sortie du Mac" + (Device.standard().map { " (\($0.name))" } ?? ""), nil)
        m.addItem(.separator())
        for d in all { add(d.name, d.uid) }
        if let c = audio.chosen, !all.contains(where: { $0.uid == c }) { add("Sortie choisie, débranchée", c) }
    }
    @objc func chooseOutput(_ i: NSMenuItem) { audio.chosen = i.representedObject as? String; view.output = audio.label }

    // MARK: l'entrée MIDI

    private func fillInputs(_ m: NSMenu) {
        m.removeAllItems()
        func add(_ title: String, _ c: MIDI.Choice) {
            let i = NSMenuItem(title: title, action: #selector(chooseInput), keyEquivalent: "")
            i.target = self; i.representedObject = c; i.state = midi.choice == c ? .on : .off
            m.addItem(i)
        }
        add("Toutes les entrées", .all)
        add("Aucune entrée", .none)
        m.addItem(.separator())
        let all = MIDI.sources()
        for s in all {
            add(s.name, .one(s.id, s.name))
            if case .one(let id, _) = midi.choice, id == s.id { m.items.last?.state = .on }
        }
        if case .one(let id, let n) = midi.choice, !all.contains(where: { $0.id == id }) { add(n + " (débranchée)", midi.choice) }
        m.addItem(.separator())
        let c = NSMenuItem(title: "Suivre l'horloge MIDI", action: #selector(toggleClock), keyEquivalent: "")
        c.target = self; c.state = tm_state().clock == 1 ? .on : .off
        m.addItem(c)
        let info = NSMenuItem(title: "Les autres apps peuvent envoyer au port « Tartane »", action: nil, keyEquivalent: "")
        info.isEnabled = false
        m.addItem(info)
    }
    private func fillTargets(_ m: NSMenu) {
        m.removeAllItems()
        func add(_ title: String, _ a: Selector, _ on: Bool, _ what: Any? = nil) {
            let i = NSMenuItem(title: title, action: a, keyEquivalent: "")
            i.target = self; i.representedObject = what; i.state = on ? .on : .off
            m.addItem(i)
        }
        add("Le port « Tartane » seulement", #selector(chooseTarget), midi.target == .none, MIDI.Choice.none)
        m.addItem(.separator())
        let all = MIDI.destinations()
        var chosen: Int32?
        if case .one(let id, _) = midi.target { chosen = id }
        for d in all { add(d.name, #selector(chooseTarget), d.id == chosen, MIDI.Choice.one(d.id, d.name)) }
        if case .one(let id, let n) = midi.target, !all.contains(where: { $0.id == id }) { add(n + " (débranchée)", #selector(chooseTarget), true, midi.target) }
        m.addItem(.separator())
        let how = NSMenuItem(title: "Chaque piste sur son canal : 1 à 4, ou ceux de MENU > MIDI sur la machine", action: nil, keyEquivalent: "")
        how.isEnabled = false
        m.addItem(how)
        let info = NSMenuItem(title: "Les autres apps reçoivent du port « Tartane », toujours ouvert", action: nil, keyEquivalent: "")
        info.isEnabled = false
        m.addItem(info)
    }
    @objc func chooseTarget(_ i: NSMenuItem) { if let c = i.representedObject as? MIDI.Choice { midi.target = c; view.target = midi.targetLabel } }
    @objc func chooseInput(_ i: NSMenuItem) { if let c = i.representedObject as? MIDI.Choice { midi.choice = c; view.input = midi.label } }
    @objc func toggleClock() { tm_follow_clock(tm_state().clock != 1) }

    // MARK: menus

    @objc func saveProject() { let s = tm_state().slot; if s >= 0 { store(Int(s)) } }
    @objc func saveInto(_ i: NSMenuItem) {
        let k = i.tag, now = tm_state()
        if i.representedObject as? Bool == true, now.slot != k {
            let a = NSAlert()
            a.messageText = "Remplacer le projet \(["A", "B", "C", "D"][k]) ?"
            a.informativeText = "Ce qu'il contient sera perdu."
            a.addButton(withTitle: "Annuler")
            a.addButton(withTitle: "Remplacer").hasDestructiveAction = true
            guard a.runModal() == .alertSecondButtonReturn else { return }
        }
        store(k)
    }
    /// En lecture la machine refuse, et l'écrit sur son écran.
    private func store(_ k: Int) { tm_save(UInt32(k)) }
    @objc func record() { shelf.recorder.toggle() }
    @objc func splitTakes() { shelf.toggleSplit() }
    @objc func revealTakes() {
        try? FileManager.default.createDirectory(at: Recorder.folder, withIntermediateDirectories: true)
        NSWorkspace.shared.open(Recorder.folder)
    }
    @objc func toggleLegends() { view.showLegends.toggle() }
    @objc func revealMemory() { memory.flush(); NSWorkspace.shared.activateFileViewerSelecting([memory.file]) }
    @objc func manual() { NSWorkspace.shared.open(URL(string: "https://github.com/hugelton/Felucca/wiki")!) }
    @objc func about() {
        let credits = "Portage Mac non officiel de Felucca (\(String(cString: tm_version()))), le firmware libre du M-VAVE FM-1, de Leo Kuroshita, Hügelton Instruments. Sans lien avec eux ni avec M-VAVE.\nLogiciel libre, GPL v3, sans garantie."
        NSApp.orderFrontStandardAboutPanel(options: [.credits: NSAttributedString(string: credits, attributes: [.font: NSFont.systemFont(ofSize: 11), .foregroundColor: NSColor.labelColor])])
    }
    func validateMenuItem(_ i: NSMenuItem) -> Bool {
        if i.action == #selector(toggleLegends) { i.state = view.showLegends ? .on : .off }
        if i.action == #selector(record) { i.title = shelf.recorder.state.phase == .idle ? "Enregistrer une prise" : "Arrêter la prise" }
        if i.action == #selector(splitTakes) { i.state = shelf.recorder.split ? .on : .off; return shelf.recorder.state.phase == .idle }
        if i.action == #selector(saveProject) { return tm_state().slot >= 0 }
        return true
    }

    static func menu(_ target: AppDelegate) -> NSMenu {
        let bar = NSMenu()
        func sub(_ title: String, _ items: [NSMenuItem]) -> NSMenu {
            let m = NSMenu(title: title), i = NSMenuItem()
            items.forEach(m.addItem); i.submenu = m; bar.addItem(i)
            return m
        }
        func item(_ t: String, _ a: Selector, _ k: String = "", mine: Bool = true) -> NSMenuItem {
            let i = NSMenuItem(title: t, action: a, keyEquivalent: k)
            if mine { i.target = target }
            return i
        }
        _ = sub("Tartane", [item("À propos de Tartane", #selector(about)), .separator(),
                             item("Masquer Tartane", #selector(NSApplication.hide(_:)), "h", mine: false), .separator(),
                             item("Quitter Tartane", #selector(NSApplication.terminate(_:)), "q", mine: false)])
        let into = NSMenuItem(title: "Enregistrer dans", action: nil, keyEquivalent: ""), slots = NSMenu(title: "Enregistrer dans")
        slots.delegate = target; into.submenu = slots
        _ = sub("Machine", [item("Enregistrer le projet", #selector(saveProject), "s"), into, .separator(),
                            item("Enregistrer une prise", #selector(record), "r"),
                            item("Prendre aussi les pistes séparées", #selector(splitTakes), "R"),
                            item("Ouvrir le dossier des prises", #selector(revealTakes)), .separator(),
                            item("Repères du clavier", #selector(toggleLegends), "k"),
                            item("Montrer le fichier mémoire", #selector(revealMemory))])
        sub("MIDI", []).delegate = target
        sub("Sortie", []).delegate = target
        NSApp.windowsMenu = sub("Fenêtre", [item("Réduire", #selector(NSWindow.performMiniaturize(_:)), "m", mine: false),
                                            item("Fermer", #selector(NSWindow.performClose(_:)), "w", mine: false),
                                            item("Plein écran", #selector(NSWindow.toggleFullScreen(_:)), "f", mine: false)])
        NSApp.helpMenu = sub("Aide", [item("Manuel de la machine (en anglais)", #selector(manual), "?")])
        return bar
    }
}
