// SPDX-License-Identifier: GPL-3.0-only
import Carbon.HIToolbox
import CTartane
import Foundation

enum Control: Hashable {
    case button(Int), key(Int), encoder(Int), master
    var isKnob: Bool { switch self { case .encoder, .master: return true; default: return false } }
}

/// La géométrie de la façade et ce que fait chaque commande.
enum Panel {
    static let size = CGSize(width: 1200, height: 760)
    static let lcd = CGRect(x: 420, y: 46, width: 360, height: 360)
    static let bezel = lcd.insetBy(dx: -18, dy: -18)
    static let vu = CGRect(x: 846, y: 172, width: 308, height: 30)
    static let buttonTray = CGRect(x: 834, y: 220, width: 332, height: 122)
    static let octTray = CGRect(x: 66, y: 346, width: 298, height: 60)
    static let input = CGRect(x: 834, y: 378, width: 163, height: 24), send = CGRect(x: 1003, y: 378, width: 163, height: 24)
    static let output = CGRect(x: 834, y: 407, width: 332, height: 24)
    /// Les quatre pistes et leur moteur ; un clic choisit la piste.
    static func part(_ k: Int) -> CGRect { CGRect(x: 834 + CGFloat(k) * 84, y: 14, width: 80, height: 36) }
    static let keyTray = CGRect(x: 28, y: 440, width: 1144, height: 296)

    static let buttonNames = ["FX", "SCL", "ENV", "LFO", "EDIT", "GLO", "HOME", "SAVE", "ARP", "SEQ", "PLAY", "REC", "OCT-", "OCT+"]
    static let encoderNames = ["SELECT", "ALGORITHM", "PRESETS", "KNOB 1", "KNOB 2", "KNOB 3", "KNOB 4"]
    static let blackKeys: Set<Int> = Set((0..<27).filter { [1, 3, 5, 8, 10].contains($0 % 12) })  // fa en bas
    static let whiteKeys = (0..<27).filter { !blackKeys.contains($0) }

    static let boxes: [(Control, CGRect)] = {
        var out: [(Control, CGRect)] = []
        for b in 0..<12 { out.append((.button(b), CGRect(x: 843 + CGFloat(b % 6) * 53, y: 229 + CGFloat(b / 6) * 54, width: 49, height: 49))) }
        out.append((.button(12), CGRect(x: 76, y: 355, width: 108, height: 42)))
        out.append((.button(13), CGRect(x: 246, y: 355, width: 108, height: 42)))
        for (i, k) in whiteKeys.enumerated() { out.append((.key(k), CGRect(x: 46 + CGFloat(i) * 70, y: 576, width: 58, height: 132))) }
        for k in blackKeys.sorted() {
            let left = whiteKeys.firstIndex(of: k - 1)!
            out.append((.key(k), CGRect(x: 40 + CGFloat(left + 1) * 70 - 27, y: 454, width: 54, height: 108)))
        }
        func knob(_ c: Control, _ x: CGFloat, _ y: CGFloat, _ r: CGFloat) { out.append((c, CGRect(x: x - r, y: y - r, width: 2 * r, height: 2 * r))) }
        knob(.master, 130, 126, 38); knob(.encoder(0), 300, 126, 38)
        knob(.encoder(2), 130, 270, 38); knob(.encoder(1), 300, 270, 38)
        for i in 0..<4 { knob(.encoder(3 + i), 883 + CGFloat(i) * 78, 116, 31) }
        return out
    }()
    static let box = Dictionary(uniqueKeysWithValues: boxes)

    static func hit(_ p: CGPoint) -> Control? {
        boxes.first { c, r in c.isKnob ? hypot(p.x - r.midX, p.y - r.midY) <= r.width / 2 + 6 : r.contains(p) }?.0
    }

    private static let buttonHints = [
        "SLICER, INSERT, distorsion, départs ; tenir : les effets de scène sur les touches",
        "gammes, accords, mode touches blanches ; tenir : les raccourcis de gamme",
        "l'enveloppe et ses destinations",
        "LFO, LFO 2, destinations, matrice ; tenir et tourner un bouton : changement passager",
        "le son : moteur, voix ; tenir : choisir le moteur sur les touches",
        "SONG ; tenir : mutes, solos, niveaux, TAP, MIDI LEARN",
        "HOME, MIXER, CLOCK (tempo, swing, horloge) ; tenir : le menu",
        "sons, motifs, PROJECT (A à D), outils ; tenir : annuler",
        "l'arpégiateur",
        "les pas, le détail, l'automation ; tenir : outils de pas",
        "lecture / arrêt ; avec GLO : reprendre du début",
        "arme la piste ; tenir : effacer, clic, décompte",
        "octave plus bas ; dans les pages d'action : retour",
        "octave plus haut ; dans les pages d'action : valider",
    ]
    private static let encoderHints = [
        "le tempo ; dans les listes : la ligne", "choisit la piste, sur toutes les pages", "essaie les sons d'usine et les tiens",
        "règle la 1re valeur de l'écran", "règle la 2e valeur de l'écran", "règle la 3e valeur de l'écran", "règle la 4e valeur de l'écran",
    ]
    static func hint(_ c: Control) -> String {
        switch c {
        case .master: return "MASTER — le volume"
        case .encoder(let e): return "\(encoderNames[e]) — \(encoderHints[e])"
        case .button(let b): return "\(buttonNames[b]) — \(buttonHints[b])"
        case .key(let k):
            let names = ["FA", "FA#", "SOL", "SOL#", "LA", "LA#", "SI", "DO", "DO#", "RÉ", "RÉ#", "MI"]
            var s = names[k % 12]
            if let i = whiteKeys.firstIndex(of: k) { s += " — ou le pas \(i + 1) sur la grille de batterie" }
            return s
        }
    }

    /// La touche physique, quelle que soit la disposition : deux rangées de piano, et les deux rangées de boutons à droite.
    static let keyboard: [Int: Control] = {
        var m: [Int: Control] = [:]
        let piano = [kVK_ANSI_Z, kVK_ANSI_S, kVK_ANSI_X, kVK_ANSI_D, kVK_ANSI_C, kVK_ANSI_F, kVK_ANSI_V, kVK_ANSI_B, kVK_ANSI_H,
                     kVK_ANSI_N, kVK_ANSI_J, kVK_ANSI_M, kVK_ANSI_Comma, kVK_ANSI_L, kVK_ANSI_Period, kVK_ANSI_Semicolon, kVK_ANSI_Slash,
                     kVK_ANSI_Quote, kVK_ANSI_Q, kVK_ANSI_W, kVK_ANSI_3, kVK_ANSI_E, kVK_ANSI_4, kVK_ANSI_R, kVK_ANSI_T, kVK_ANSI_6, kVK_ANSI_Y]
        for (n, c) in piano.enumerated() { m[c] = .key(n) }
        let buttons = [kVK_ANSI_7, kVK_ANSI_8, kVK_ANSI_9, kVK_ANSI_0, kVK_ANSI_Minus, kVK_ANSI_Equal,
                       kVK_ANSI_U, kVK_ANSI_I, kVK_ANSI_O, kVK_ANSI_P, kVK_ANSI_LeftBracket, kVK_ANSI_RightBracket]
        for (n, c) in buttons.enumerated() { m[c] = .button(n) }
        m[kVK_Space] = .button(Int(TB_PLAY)); m[kVK_Return] = .button(Int(TB_REC)); m[kVK_Escape] = .button(Int(TB_HOME))
        m[kVK_LeftArrow] = .button(Int(TB_OCTDN)); m[kVK_RightArrow] = .button(Int(TB_OCTUP))
        return m
    }()

    /// Le caractère gravé sur la touche du clavier de l'ordinateur, selon sa disposition (AZERTY, QWERTY…).
    static func legends() -> [Control: String] {
        var out: [Control: String] = [:]
        guard let src = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(),
              let p = TISGetInputSourceProperty(src, kTISPropertyUnicodeKeyLayoutData) else { return out }
        let data = Unmanaged<CFData>.fromOpaque(p).takeUnretainedValue() as Data
        data.withUnsafeBytes { raw in
            guard let layout = raw.bindMemory(to: UCKeyboardLayout.self).baseAddress else { return }
            for (code, c) in keyboard where code != kVK_Space && code != kVK_Return && code != kVK_Escape && code < 0x7B {
                var dead: UInt32 = 0, n = 0, chars = [UniChar](repeating: 0, count: 4)
                let ok = UCKeyTranslate(layout, UInt16(code), UInt16(kUCKeyActionDisplay), 0, UInt32(LMGetKbdType()),
                                        OptionBits(kUCKeyTranslateNoDeadKeysMask), &dead, 4, &n, &chars)
                if ok == noErr, n > 0 { out[c] = String(utf16CodeUnits: chars, count: n).uppercased() }
            }
        }
        out[.button(Int(TB_OCTDN))] = "←"; out[.button(Int(TB_OCTUP))] = "→"
        return out
    }
}
