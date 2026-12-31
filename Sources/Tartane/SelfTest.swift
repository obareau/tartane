// SPDX-License-Identifier: GPL-3.0-only
import AppKit
import AVFoundation
import CTartane

/// Vérifie le pont sans fenêtre ni son : les vraies fonctions de l'app, sur le vrai firmware.
/// La machine ne s'allume qu'une fois par processus : ce qui demande un rallumage relance l'app.
enum SelfTest {
    private static var fails: Int32 = 0
    private static func check(_ what: String, _ ok: Bool) { print(ok ? "ok   " : "RATÉ ", what); if !ok { fails += 1 } }
    private static func verdict() -> Int32 { print(fails == 0 ? "tout est bon" : "\(fails) échec(s)"); return fails == 0 ? 0 : 1 }

    static func play(_ seconds: Double) -> Float {
        var l = [Float](repeating: 0, count: 512), r = l, peak: Float = 0
        for _ in 0..<Int(seconds * 44_100 / 512) {
            tm_render(&l, &r, 512, 0)
            for i in 0..<512 { peak = max(peak, abs(l[i]), abs(r[i])) }
        }
        return peak
    }
    static func tap(_ b: Int) { tm_button(UInt32(b), true); _ = play(0.06); tm_button(UInt32(b), false); _ = play(0.06) }
    static func screen() -> [UInt16] { var s = [UInt16](repeating: 0, count: Int(TM_LCD * TM_LCD)); tm_screen(&s); return s }
    /// Un dossier neuf : jamais celui de la vraie mémoire ni de vraies prises.
    private static func box() -> URL {
        let b = FileManager.default.temporaryDirectory.appendingPathComponent("tartane-" + UUID().uuidString, isDirectory: true)
        setenv("TARTANE_SUPPORT", b.path, 1); setenv("TARTANE_MUTE", "1", 1)
        guard Recorder.folder.path.hasPrefix(b.path), Memory.folder.path.hasPrefix(b.path) else { print("dossier d'essai refusé"); exit(1) }
        return b
    }
    private static func db(_ v: Double) -> String { String(format: "%.1f dB", 20 * log10(max(v, 1e-9))) }

    static func run() -> Int32 {
        tm_boot(nil); _ = play(2)
        let s = tm_state()
        check("quatre pistes, quatre moteurs : \(s.engines.joined(separator: ", "))", s.engines.allSatisfy { !$0.isEmpty })
        check("silence au repos", play(1) < 0.001)
        check("aucun projet, rien à enregistrer", s.slot == -1 && !s.changed && s.restores)
        // appui et relâchement dans le même bloc : le geste ne doit pas se perdre
        tm_key(12, true); tm_key(12, false)
        check("une touche très brève sonne", play(0.3) > 0.01)
        _ = play(3)
        for k in [0, 4, 7] { tm_key(UInt32(k), true) }
        check("un accord sonne", play(0.5) > 0.01)
        check("les touches tenues s'allument", [0, 4, 7].allSatisfy { tm_state().lights[14 + $0] > 128 })
        for k in [0, 4, 7] { tm_key(UInt32(k), false) }
        _ = play(4)
        for k in 0..<4 {
            tm_select(UInt32(k)); _ = play(0.2)
            let ok = tm_state().track == k
            tm_key(7, true); let v = play(0.4); tm_key(7, false); _ = play(4)
            check("piste \(k + 1), \(tm_state().engines[k]) : choisie, elle sonne (\(db(Double(v))))", ok && v > 0.005)
        }
        tm_select(0); _ = play(0.3)
        let home = screen()
        tap(TB_EDIT); _ = play(0.3)
        let edit = screen()
        check("EDIT change l'écran", edit != home)
        tm_encoder(UInt32(TE_K1), 5); _ = play(0.4)
        check("KNOB 1 change l'écran, et la musique est modifiée", screen() != edit && tm_state().changed)
        let was = tm_state().engines
        tap(TB_HOME); tm_encoder(UInt32(TE_PRESET), 40); _ = play(0.5)
        print("      (PRESETS +40 : \(was[0]) → \(tm_state().engines[0]))")
        check("PRESETS change le son", tm_state().engines[0] != was[0] || screen() != home)

        tm_test_song(); _ = play(0.3)
        tm_button(UInt32(TB_PLAY), true); tm_button(UInt32(TB_PLAY), false)
        check("PLAY très bref : la machine joue", play(2) > 0.02 && tm_state().playing)
        let t = CFAbsoluteTimeGetCurrent(); _ = play(30)
        print(String(format: "      (30 s d'un morceau lourd en %.2f s, %.0f fois le temps réel)", CFAbsoluteTimeGetCurrent() - t, 30 / (CFAbsoluteTimeGetCurrent() - t)))
        let bpm = tm_state().bpm
        tm_encoder(UInt32(TE_SELECT), 7); _ = play(0.2)
        check("SELECT règle le tempo : \(bpm) → \(tm_state().bpm)", tm_state().bpm == bpm + 7)
        tm_save(1); _ = play(0.2)
        check("en lecture, elle refuse d'enregistrer", tm_state().slot == -1)
        tap(TB_PLAY); _ = play(5)
        check("PLAY : elle s'arrête", !tm_state().playing)
        check("MASTER à zéro : silence", { tm_master(0); _ = play(1); tm_key(5, true); let v = play(0.4); tm_key(5, false); tm_master(700); _ = play(3); return v < 0.001 }())

        // les vrais gestes de la vue : clavier, clic droit, relâchement quand la fenêtre perd la main
        let v = PanelView(frame: CGRect(origin: .zero, size: PanelView.design))
        let w = NSWindow(contentRect: v.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        w.contentView = v
        func key(_ code: UInt16, _ down: Bool) {
            let e = NSEvent.keyEvent(with: down ? .keyDown : .keyUp, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: w.windowNumber,
                                     context: nil, characters: " ", charactersIgnoringModifiers: " ", isARepeat: false, keyCode: code)!
            if down { v.keyDown(with: e) } else { v.keyUp(with: e) }
        }
        func mouse(_ type: NSEvent.EventType, _ r: CGRect) -> NSEvent {
            let p = CGPoint(x: r.midX + PanelView.margin, y: v.bounds.height - r.midY - PanelView.margin)
            return NSEvent.mouseEvent(with: type, location: p, modifierFlags: [], timestamp: 0, windowNumber: w.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
        }
        key(49, true); key(49, false); _ = play(0.3)
        check("Espace lance la lecture", tm_state().playing)
        key(49, true); key(49, false); _ = play(4)
        check("Espace l'arrête", !tm_state().playing)
        v.mouseDown(with: mouse(.leftMouseDown, Panel.part(2))); _ = play(0.2)
        check("un clic sur la piste 3 la choisit", tm_state().track == 2)
        let calm = screen()
        v.rightMouseDown(with: mouse(.rightMouseDown, Panel.box[.button(Int(TB_GLO))]!)); _ = play(1)
        check("clic droit sur GLO : ses raccourcis restent ouverts", screen() != calm)
        v.releaseAll(); _ = play(1)
        let keys = Panel.keyboard.values.filter { if case .key = $0 { return true }; return false }
        check("les 27 touches sont au clavier", Set(keys).count == 27)
        let fixed = Panel.boxes.map { $0.1 } + (0..<4).map(Panel.part) + [Panel.input, Panel.send, Panel.output, Panel.vu, Panel.bezel]
        check("rien ne se chevauche sur la façade", fixed.indices.allSatisfy { a in fixed.indices.allSatisfy { a == $0 || !fixed[a].intersects(fixed[$0]) } })
        check("tout tient dans la façade", fixed.allSatisfy { CGRect(origin: .zero, size: Panel.size).contains($0) })
        return verdict()
    }

    // MARK: la mémoire, d'un allumage à l'autre

    static func memory(_ step: String) -> Int32 {
        let b = step == "tout" ? box() : nil, memory = Memory()
        func keep() -> Int32 { tm_keep(); _ = play(0.1); return tm_keep_result() }
        switch step {
        case "tout":
            defer { try? FileManager.default.removeItem(at: b!) }
            func again(_ s: String) -> Int32 {
                let p = Process()
                p.executableURL = Bundle.main.executableURL; p.arguments = ["--selftest-memoire", s]
                do { try p.run() } catch { print(error); return 1 }
                p.waitUntilExit(); return p.terminationStatus
            }
            for s in ["ecrire", "relire", "abimer"] {
                if s == "abimer" { try? Data("abîmé".utf8).write(to: memory.file) }
                fails += again(s)
            }
        case "ecrire":
            memory.boot(); _ = play(1)
            tm_test_song(); tm_encoder(UInt32(TE_SELECT), 13); _ = play(0.5)
            tm_save(2); _ = play(0.5)
            check("projet enregistré dans C", tm_state().slot == 2 && !tm_state().changed)
            tm_encoder(UInt32(TE_SELECT), 4); _ = play(0.5)
            check("puis modifié : \(tm_state().bpm) BPM", tm_state().changed && tm_state().bpm == 137)
            tap(TB_PLAY); _ = play(1)
            check("quitter en pleine lecture : la musique est gardée", keep() == 1 && !tm_state().playing)
            check("le fichier est écrit", memory.flush() && FileManager.default.fileExists(atPath: memory.file.path))
        case "relire":
            memory.boot(); _ = play(2)
            var s = [tm_slot_t](repeating: tm_slot_t(), count: 4); tm_slots(&s)
            check("rallumage : la musique modifiée est revenue, \(tm_state().bpm) BPM, \(tm_state().engines.joined(separator: ", "))", tm_state().bpm == 137 && tm_state().engines == ["FM6", "PHYS", "GRAIN", "DRUM"])
            check("le projet C est là, les autres sont vides", s.map(\.filled) == [false, false, true, false])
            tap(TB_PLAY); check("elle joue", play(2) > 0.02); tap(TB_PLAY); _ = play(5)
            let d = try? Data(contentsOf: memory.file)
            check("rien n'a changé : garder n'écrit rien", keep() == 1 && memory.flush() && (try? Data(contentsOf: memory.file)) == d)
        default:
            memory.boot(); _ = play(1)
            let all = (try? FileManager.default.contentsOfDirectory(atPath: Memory.folder.path)) ?? []
            check("un fichier abîmé est mis de côté, pas écrasé", all.contains { $0.hasPrefix("memoire-illisible") } && tm_state().bpm == 120)
        }
        return step == "tout" ? verdict() : fails
    }

    // MARK: les prises

    static func takes() -> Int32 {
        let b = box()
        defer { try? FileManager.default.removeItem(at: b) }
        func onDisk() -> Int { ((try? FileManager.default.contentsOfDirectory(atPath: Recorder.folder.path)) ?? []).count }
        tm_boot(nil); _ = play(1); tm_test_song(); _ = play(0.5)
        let r = Recorder()
        var got: [URL] = []
        r.onTake = { got.append($0) }
        func wait(_ s: Double) { RunLoop.main.run(until: Date(timeIntervalSinceNow: s)) }
        /// fait tourner la machine bien plus vite que le temps réel, en gardant ce qu'elle sort
        func roll(_ seconds: Double) -> [Float] {
            var out: [Float] = [], l = [Float](repeating: 0, count: 512), r = l
            for k in 0..<Int(seconds * 44_100 / 512) {
                tm_render(&l, &r, 512, 0)
                for i in 0..<512 { out.append(l[i]); out.append(r[i]) }
                if k % 40 == 0 { wait(0.02) }
            }
            return out
        }
        func samples(_ u: URL) -> [Float] {
            guard let d = try? Data(contentsOf: u), d.count > 44 else { return [] }
            return stride(from: 44, to: d.count - 2, by: 3).map { i in Float((Int32(d[i]) << 8 | Int32(d[i + 1]) << 16 | Int32(d[i + 2]) << 24) >> 8) / 8_388_608 }
        }
        func rms(_ a: [Float]) -> Double { (a.reduce(0.0) { $0 + Double($1) * Double($1) } / Double(max(1, a.count))).squareRoot() }
        r.start(); wait(0.1); _ = roll(1)
        check("armé, sans son : il attend, aucun fichier", r.state.phase == .waiting && onDisk() == 0)
        tm_button(UInt32(TB_PLAY), true); tm_button(UInt32(TB_PLAY), false)
        var truth = roll(10)
        check("PLAY : la prise part", r.state.phase == .running)
        r.stop(); wait(0.1); truth += roll(1); wait(0.3)
        check("une seule prise rangée : \(got.first?.lastPathComponent ?? "?")", got.count == 1 && onDisk() == 1 && r.state.phase == .idle)
        let s = got.first.map(samples) ?? []
        let start = stride(from: 0, to: min(truth.count, 44_100), by: 2).first { o in o + s.count <= truth.count && (0..<min(4000, s.count)).allSatisfy { truth[o + $0] == s[$0] } }
        check("identique à la sortie, échantillon par échantillon (\(s.count / 2) trames)", s.count / 2 > 9 * 44_100 && start.map { o in s.indices.allSatisfy { truth[o + $0] == s[$0] } } == true)
        check("macOS la lit", got.first.flatMap { try? AVAudioFile(forReading: $0) }.map { Int($0.length) == s.count / 2 && $0.fileFormat.sampleRate == 44_100 } == true)
        r.start(); r.stop(); wait(0.1); _ = roll(1); wait(0.2)
        check("armer puis annuler : aucun fichier", r.state.phase == .idle && onDisk() == 1)

        func files(_ u: URL) -> [String: [Float]] {
            let d = (try? FileManager.default.contentsOfDirectory(at: Recorder.stemFolder(u), includingPropertiesForKeys: nil)) ?? []
            return Dictionary(uniqueKeysWithValues: d.map { ($0.deletingPathExtension().lastPathComponent, samples($0)) })
        }
        func take(_ seconds: Double) -> URL {
            let n = got.count
            r.start(); wait(0.1); _ = roll(seconds); r.stop(); wait(0.1); _ = roll(0.2)
            let end = Date(timeIntervalSinceNow: 20)
            while r.state.phase != .idle, Date() < end { wait(0.05) }
            wait(0.1)
            if let p = r.state.problem { print("      (" + p + ")") }
            return got.count == n + 1 ? got[n] : URL(fileURLWithPath: "/rien")
        }
        var grain = 0.0         // le pire écart, dans l'unité du firmware (son mix est en entiers de 16 bits)
        func gap(_ u: URL, _ stems: [String: [Float]], shift: Int = 0) -> Double {
            let mix = samples(u)
            var sum = [Float](repeating: 0, count: mix.count)
            for s in stems.values { for i in 0..<min(s.count, sum.count - 2 * shift) { sum[i + 2 * shift] += s[i] } }
            // la saturation douce du mix, seule chose que les pistes n'ont pas
            let d = zip(mix, sum).map { $0 - tanh(2 * $1) / 2 }
            grain = Double(d.map(abs).max() ?? 9) * 65_536
            return rms(d) / max(rms(mix), 1e-9)
        }
        func levels(_ all: [String: [Float]]) -> String { all.sorted { $0.key < $1.key }.map { "\($0.key) \(db(Double($0.value.map(abs).max() ?? 0)))" }.joined(separator: ", ") }
        tm_master(350); _ = roll(1)                     // assez bas pour que le limiteur du mix ne touche à rien
        r.split = true
        let u = take(6), all = files(u)
        print("      (\(levels(all)))")
        check("quatre pistes et les effets, de la longueur du mix", all.count == 5 && all.values.allSatisfy { $0.count == samples(u).count })
        let e = gap(u, all), worst = grain, late = gap(u, all, shift: 1), dry = gap(u, all.filter { !$0.key.hasPrefix("5") })
        print("      (somme contre mix : écart \(db(e)), au pire \(String(format: "%.1f", worst)) unités sur 65 536 ; décalée d'un échantillon : \(db(late)) ; sans les effets : \(db(dry)))")
        check("remises ensemble, elles refont le mix", e < 0.003 && worst < 5 && e < late / 4)
        tm_button(UInt32(TB_PLAY), true); _ = roll(0.06); tm_button(UInt32(TB_PLAY), false); _ = roll(8)
        tm_select(1); _ = roll(0.3)
        r.start(); wait(0.1); tm_key(7, true); _ = roll(2); tm_key(7, false); _ = roll(0.5); r.stop(); wait(0.1); _ = roll(0.2); wait(0.5)
        let solo = got.last.map(files) ?? [:]
        check("une seule piste jouée : les muettes ne laissent pas de fichier (\(levels(solo)))", solo.keys.filter { !$0.hasPrefix("5") } == ["2 PHYS"])
        check("et elle refait le mix avec ses effets", got.last.map { gap($0, solo) < 0.01 && grain < 5 } == true)
        tm_master(1023); _ = roll(1); tm_button(UInt32(TB_PLAY), true); _ = roll(0.06); tm_button(UInt32(TB_PLAY), false); _ = roll(1)
        let loud = files(take(4))
        print("      (MASTER à fond : \(levels(loud)))")
        check("MASTER à fond, aucune piste n'écrête", loud.count == 5 && loud.values.allSatisfy { ($0.map(abs).max() ?? 1) < 0.999 })
        return verdict()
    }

    // MARK: MIDI

    static func midi() -> Int32 {
        var tb = mach_timebase_info(); mach_timebase_info(&tb)
        let tick = 1e9 / 44_100 * Double(tb.denom) / Double(tb.numer), zero = mach_absolute_time()
        struct Msg { var at: Int, st: Int, d1: Int, d2: Int; var ch: Int { st & 15 }; var on: Bool { st >> 4 == 9 }; var off: Bool { st >> 4 == 8 } }
        var clock = 0
        /// fait tourner la machine ; rend le son, et les messages avec leur place dans ce son
        func roll(_ seconds: Double) -> ([Float], [Msg]) {
            var l = [Float](repeating: 0, count: 256), r = l, all: [Float] = [], out: [Msg] = [], got = [tm_out_t](repeating: tm_out_t(), count: 256)
            let start = clock
            for _ in 0..<Int(seconds * 44_100 / 256) {
                tm_render(&l, &r, 256, zero + UInt64(Double(clock) * tick)); clock += 256
                all += zip(l, r).map { max(abs($0), abs($1)) }
                let n = Int(tm_out_read(&got, 256))
                for e in got.prefix(n) {
                    out.append(Msg(at: Int((Double(Int64(bitPattern: e.time &- zero)) / tick).rounded()) - start, st: Int(e.packet >> 8 & 255), d1: Int(e.packet >> 16 & 127), d2: Int(e.packet >> 24 & 127)))
                }
            }
            return (all, out)
        }
        func press(_ b: Int) { tm_button(UInt32(b), true); _ = roll(0.06); tm_button(UInt32(b), false) }
        func send(_ st: UInt32, _ a: UInt32, _ b: UInt32) { tm_midi(st >> 4 | st << 8 | a << 16 | b << 24, zero + UInt64(Double(clock) * tick)) }
        func closed(_ m: [Msg]) -> Bool { Dictionary(grouping: m) { $0.ch * 128 + $0.d1 }.values.allSatisfy { $0.filter(\.on).count == $0.filter(\.off).count } }
        tm_boot(nil); _ = roll(2)
        check("au repos, rien ne part", roll(1).1.isEmpty)

        for ch in 0..<4 {
            send(0x90 + UInt32(ch), ch == 3 ? 36 : 60, 100)
            let (heard, echo) = roll(0.5)
            check("une note reçue sur le canal \(ch + 1) sonne (\(db(Double(heard.max()!)))), et n'est pas renvoyée", heard.max()! > 0.005 && echo.isEmpty)
            send(0x80 + UInt32(ch), ch == 3 ? 36 : 60, 0)
            let rest = roll(4)
            check("relâchée, elle s'éteint", rest.1.isEmpty && rest.0.suffix(4410).max()! < 0.02)
        }
        check("les messages reçus sont comptés", tm_state().midi_seen == 8)

        tm_select(1); _ = roll(0.3)
        for k in [0, 4, 7] { tm_key(UInt32(k), true) }
        let down = roll(0.8).1
        for k in [0, 4, 7] { tm_key(UInt32(k), false) }
        let up = roll(0.3).1
        check("un accord tenu : trois notes, canal 2, refermées au lâcher", down.filter(\.on).count == 3 && down.allSatisfy { $0.ch == 1 && $0.on } && up.filter(\.off).count == 3 && closed(down + up))
        for mode in 1...3 {
            tm_test_mono(1, UInt32(mode)); _ = roll(0.3)
            tm_key(0, true); var m = roll(0.3).1; tm_key(5, true); m += roll(0.3).1; tm_key(5, false); m += roll(0.3).1; tm_key(0, false); m += roll(0.3).1
            let ons = m.filter(\.on)
            check("\(["MONO", "LEGATO", "UNISON"][mode - 1]) : do, fa, retour au do, une note à la fois (vélocités \(ons.map(\.d2)))", ons.count == 3 && ons[0].d1 == ons[2].d1 && ons[1].d1 == ons[0].d1 + 5 && ons.allSatisfy { $0.d2 > 60 } && closed(m))
        }
        tm_test_mono(1, 0); _ = roll(3)

        // le séquenceur : trois pistes d'accords de quatre notes, une de batterie
        tm_test_song(); _ = roll(0.5)
        tm_button(UInt32(TB_PLAY), true)
        var (sound, m) = roll(1.98)                             // une mesure à 120, moins un cheveu
        tm_button(UInt32(TB_PLAY), false)
        let by = (0..<4).map { c in m.filter { $0.on && $0.ch == c } }
        print("      (notes par piste sur une mesure : \(by.map(\.count)))")
        check("chaque piste joue sur son canal", by.allSatisfy { !$0.isEmpty } && m.allSatisfy { $0.ch < 4 })
        let bd = by[3].filter { $0.d1 == 36 }.map(\.at), step = 44_100.0 / 8
        check("quatre grosses caisses, une par temps, à l'échantillon \(bd)", bd.count == 4 && zip(bd, bd.dropFirst()).allSatisfy { abs(Double($1 - $0) - 4 * step) <= 32 })
        check("22 coups de batterie en tout", by[3].count == 22)
        let first = m.map(\.at).min() ?? -1, heard = sound.firstIndex { $0 > 0.0005 } ?? 99_999
        check("la première note part avec le son (écart \(heard - first) échantillons)", (0...64).contains(heard - first))
        press(TB_PLAY); m += roll(1).1
        check("à l'arrêt, toutes les notes sont refermées", closed(m))
        _ = roll(4); sound = []

        // l'horloge du Mac : 90 à la noire
        tm_follow_clock(true); _ = roll(0.2)
        send(0xFA, 0, 0)
        var steps: [Msg] = []
        let gap = 44_100.0 * 60 / 90 / 24
        var next = Double(clock)
        for _ in 0..<700 {
            while next <= Double(clock) { tm_midi(0xF | 0xF8 << 8, zero + UInt64(next * tick)); next += gap }
            let base = clock
            steps += roll(0.0059).1.map { var x = $0; x.at += base; return x }
        }
        check("il suit : lecture, \(tm_state().bpm) BPM mesurés", tm_state().playing && tm_state().clock == 1 && abs(Int(tm_state().bpm) - 90) <= 1)
        let beats = steps.filter { $0.on && $0.ch == 3 && $0.d1 == 36 }.map(\.at), d = zip(beats, beats.dropFirst()).map { Double($1 - $0) / 44_100 * 1000 }
        print("      (écart entre grosses caisses, en ms : \(d.map { String(format: "%.0f", $0) }.joined(separator: " ")) ; 667 attendues)")
        check("les temps tombent avec elle", d.count >= 3 && d.dropFirst().allSatisfy { abs($0 - 666.7) < 15 })
        send(0xFC, 0, 0); _ = roll(0.3)
        check("STOP l'arrête", !tm_state().playing)
        return verdict()
    }

    /// La fenêtre dans une image, sans l'ouvrir.
    static func snapshot(_ path: String) -> Int32 {
        let b = box()
        defer { try? FileManager.default.removeItem(at: b) }
        tm_boot(nil); _ = play(1); tm_test_song()
        let desk = Desk(frame: CGRect(origin: .zero, size: Desk.design)), v = desk.machine
        let w = NSWindow(contentRect: desk.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        w.contentView = desk
        v.output = "Haut-parleurs du Mac"; v.input = "Toutes"; v.target = "Virtuel"
        tm_save(0); _ = play(0.5); tap(TB_PLAY); _ = play(1)
        desk.shelf.recorder.split = CommandLine.arguments.contains("--pistes")
        for n in 0..<2 {
            desk.shelf.recorder.start(); RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.2)); _ = play(4 + 2 * Double(n))
            desk.shelf.recorder.stop(); RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.2)); _ = play(0.2)
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 1))
        }
        for k in CommandLine.arguments.last.flatMap({ $0.hasPrefix("tap:") ? $0.dropFirst(4).split(separator: ",").compactMap { Int($0) } : nil }) ?? [] { tap(k) }
        _ = play(0.63)
        v.tick()
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(desk.bounds.width) * 2, pixelsHigh: Int(desk.bounds.height) * 2, bitsPerSample: 8,
                                         samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return 1 }
        rep.size = desk.bounds.size
        desk.cacheDisplay(in: desk.bounds, to: rep)
        do { try rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: path)) } catch { print(error); return 1 }
        return 0
    }
}
