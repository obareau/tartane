// SPDX-License-Identifier: GPL-3.0-only
import CTartane
import CoreMIDI
import Foundation

/// L'entrée et la sortie MIDI. Les messages reçus partent tels quels vers le firmware, avec leur heure d'arrivée.
/// Un port virtuel « Tartane » est toujours ouvert : les autres apps (Logic, Arpège…) peuvent y envoyer.
final class MIDI {
    struct Source: Equatable { let ref: MIDIEndpointRef, id: Int32, name: String }
    enum Choice: Equatable { case all, none, one(Int32, String) }

    private var client = MIDIClientRef(), port = MIDIPortRef(), inlet = MIDIEndpointRef()
    private var connected: [Source] = []
    private(set) var problem: String?

    var choice: Choice = MIDI.stored() { didSet { MIDI.store(choice); connect() } }

    // Une seule horloge à la fois : la première qui bat garde la main tant qu'elle ne se tait pas une seconde.
    private let clockLock = NSLock()
    private var clockOwner = 0, clockSeen: UInt64 = 0
    private static let second: UInt64 = {
        var t = mach_timebase_info(); mach_timebase_info(&t)
        return 1_000_000_000 * UInt64(t.denom) / UInt64(t.numer)
    }()

    func start() {
        let e = MIDIClientCreateWithBlock("Tartane" as CFString, &client) { [weak self] n in
            if n.pointee.messageID == .msgSetupChanged { DispatchQueue.main.async { self?.connect() } }
        }
        guard e == noErr else { problem = "MIDI INDISPONIBLE"; return }
        MIDIInputPortCreateWithProtocol(client, "Entrée" as CFString, ._1_0, &port) { [weak self] list, from in
            self?.receive(list, Int(bitPattern: from))
        }
        MIDIDestinationCreateWithProtocol(client, "Tartane" as CFString, ._1_0, &inlet) { [weak self] list, _ in self?.receive(list, -1) }
        MIDIObjectSetIntegerProperty(inlet, kMIDIPropertyUniqueID, 0x54415254)       // toujours les mêmes : Logic les reconnaît d'une fois sur l'autre
        MIDIOutputPortCreate(client, "Sortie" as CFString, &outPort)
        MIDISourceCreateWithProtocol(client, "Tartane" as CFString, ._1_0, &outlet)
        MIDIObjectSetIntegerProperty(outlet, kMIDIPropertyUniqueID, 0x54415255)
        connect()
        let t = Thread { [weak self] in self?.pump() }
        t.name = "tartane.midi"; t.qualityOfService = .userInteractive
        running = true
        t.start()
    }
    /// À appeler machine arrêtée : les notes restées ouvertes sont fermées.
    func stop() {
        guard client != 0 else { return }
        if running { lock.lock(); running = false; lock.unlock(); _ = ended.wait(timeout: .now() + 1) }
        MIDIClientDispose(client); client = 0
    }

    // MARK: envoi

    /// Où partent les notes, en plus du port virtuel « Tartane » toujours ouvert.
    var target: Choice = ProcessInfo.processInfo.environment["TARTANE_MUTE"] == "1" ? .none : MIDI.stored("midi.vers", else: .none) {
        didSet { MIDI.store(target, "midi.vers"); connect() }
    }
    private var outPort = MIDIPortRef(), running = false
    private(set) var outlet = MIDIEndpointRef()
    private var reach: Source?                              // sous lock : l'appareil branché
    private let lock = NSLock(), ended = DispatchSemaphore(value: 0)

    static func destinations() -> [Source] { list(MIDIGetNumberOfDestinations(), MIDIGetDestination) }

    private static func words(_ p: UInt32) -> UInt32 {      // paquet USB-MIDI → message
        let st = (p >> 8) & 0xFF
        return p & 15 == 15 ? 1 << 28 | st << 16 : 2 << 28 | st << 16 | ((p >> 16) & 0x7F) << 8 | (p >> 24) & 0x7F
    }
    private static func event(_ word: UInt32, _ time: UInt64, _ body: (UnsafePointer<MIDIEventList>) -> Void) {
        var l = MIDIEventList(), w = word
        let p = MIDIEventListInit(&l, ._1_0)
        _ = MIDIEventListAdd(&l, MemoryLayout<MIDIEventList>.size, p, time, 1, &w)
        body(&l)
    }
    /// Le fil d'envoi. À un appareil, le message part en avance avec son heure : CoreMIDI le retient jusque-là.
    /// Au port virtuel il est remis d'un coup : c'est donc ici qu'on attend l'heure.
    private func pump() {
        var got = [tm_out_t](repeating: tm_out_t(), count: 256), late: [tm_out_t] = [], to: Source?, open = Set<UInt32>()
        let ms = MIDI.second / 1000
        func note(_ w: UInt32, _ set: inout Set<UInt32>) {
            let id = (w >> 16 & 15) << 8 | (w >> 8) & 0x7F
            if w >> 20 == 0x209 { set.insert(id) } else if w >> 20 == 0x208 { set.remove(id) }
        }
        func close(_ d: Source, _ set: Set<UInt32>) {
            for id in set { MIDI.event(2 << 28 | 0x80 << 16 | (id >> 8) << 16 | (id & 0x7F) << 8, mach_absolute_time() + 30 * ms) { _ = MIDISendEventList(outPort, d.ref, $0) } }
        }
        while true {
            lock.lock(); let go = running, now = reach; lock.unlock()
            if now != to { if let d = to { close(d, open) }; open = []; to = now }
            let n = Int(tm_out_read(&got, 256))
            for e in got.prefix(n) {
                let w = MIDI.words(e.packet)
                if let d = to { MIDI.event(w, e.time) { _ = MIDISendEventList(outPort, d.ref, $0) }; note(w, &open) }
            }
            late += got.prefix(n)
            let t = mach_absolute_time()
            var sent = 0
            while sent < late.count, late[sent].time <= t || !go { MIDI.event(MIDI.words(late[sent].packet), late[sent].time) { _ = MIDIReceivedEventList(outlet, $0) }; note(MIDI.words(late[sent].packet), &virtual); sent += 1 }
            late.removeFirst(sent)
            if !go {
                if let d = to { close(d, open) }
                for id in virtual { MIDI.event(2 << 28 | 0x80 << 16 | (id >> 8) << 16 | (id & 0x7F) << 8, t) { _ = MIDIReceivedEventList(outlet, $0) } }
                virtual = []
                Thread.sleep(forTimeInterval: 0.06)         // le temps que les derniers messages partent
                ended.signal()
                return
            }
            let rest = late.first.map { $0.time > t ? Double($0.time - t) / Double(ms) * 1000 : 0 } ?? 100_000
            // les attentes du système débordent d'une milliseconde : la fin se fait à l'horloge
            if rest < 2_000, let d = late.first?.time { mach_wait_until(d) } else { tm_out_wait(UInt32(min(100_000, rest - 1_500))) }
        }
    }
    private var virtual = Set<UInt32>()

    var targetLabel: String {
        if let p = problem { return p }
        guard case .one(_, let n) = target else { return "Virtuel" }
        lock.lock(); defer { lock.unlock() }
        return reach == nil ? n + " (débranchée)" : n
    }

    // MARK: réception

    static func sources() -> [Source] { list(MIDIGetNumberOfSources(), MIDIGetSource) }
    /// Sans nos propres ports : la machine se répondrait à elle-même.
    private static func list(_ n: Int, _ at: (Int) -> MIDIEndpointRef) -> [Source] {
        (0..<n).map { i in
            let e = at(i)
            var s: Unmanaged<CFString>?, id: Int32 = 0
            MIDIObjectGetStringProperty(e, kMIDIPropertyDisplayName, &s)
            MIDIObjectGetIntegerProperty(e, kMIDIPropertyUniqueID, &id)
            return Source(ref: e, id: id, name: (s?.takeRetainedValue() as String?) ?? "Sans nom")
        }.filter { $0.name != "Tartane" }
    }
    /// Un bus IAC rend ce qu'on lui donne : y envoyer et l'écouter à la fois doublerait chaque frappe.
    private static func bus(_ e: MIDIEndpointRef) -> MIDIEntityRef? {
        var s: Unmanaged<CFString>?, n = MIDIEntityRef()
        MIDIObjectGetStringProperty(e, kMIDIPropertyDriverOwner, &s)
        guard (s?.takeRetainedValue() as String?)?.contains("IAC") == true, MIDIEndpointGetEntity(e, &n) == noErr else { return nil }
        return n
    }

    private func connect() {
        guard port != 0 else { return }
        var d: Source?
        if case .one(let id, _) = target { d = MIDI.destinations().first { $0.id == id } }
        lock.lock(); reach = d; lock.unlock()
        let loop = d.flatMap { MIDI.bus($0.ref) }
        let want = MIDI.sources().filter { s in
            switch choice { case .all: return loop == nil || MIDI.bus(s.ref) != loop; case .none: return false; case .one(let id, _): return s.id == id }
        }
        for s in connected where !want.contains(s) { MIDIPortDisconnectSource(port, s.ref) }
        for s in want where !connected.contains(s) { MIDIPortConnectSource(port, s.ref, UnsafeMutableRawPointer(bitPattern: Int(s.ref))) }
        connected = want
    }

    var label: String {
        if let p = problem { return p }
        switch choice {
        case .all: return "Toutes"
        case .none: return "Aucune"
        case .one(_, let n): return connected.isEmpty ? n + " (débranchée)" : n
        }
    }

    private static func stored(_ key: String = "midi", else other: Choice = .all) -> Choice {
        let d = UserDefaults.standard
        if let n = d.string(forKey: key + ".nom") { return .one(Int32(truncatingIfNeeded: d.integer(forKey: key + ".id")), n) }
        return d.bool(forKey: key + ".aucune") ? .none : other
    }
    private static func store(_ c: Choice, _ key: String = "midi") {
        let d = UserDefaults.standard
        d.removeObject(forKey: key + ".nom"); d.removeObject(forKey: key + ".id"); d.set(c == .none, forKey: key + ".aucune")
        if case .one(let id, let n) = c { d.set(n, forKey: key + ".nom"); d.set(Int(id), forKey: key + ".id") }
    }

    // MARK: réception (fil CoreMIDI)

    private func receive(_ list: UnsafePointer<MIDIEventList>, _ from: Int) {
        for p in list.unsafeSequence() {
            let time = p.pointee.timeStamp == 0 ? mach_absolute_time() : p.pointee.timeStamp, n = Int(p.pointee.wordCount)
            withUnsafeBytes(of: p.pointee.words) { raw in
                let words = raw.bindMemory(to: UInt32.self)
                var i = 0
                while i < min(n, words.count) {
                    let w = words[i], kind = w >> 28, status = (w >> 16) & 0xFF, d1 = (w >> 8) & 0x7F, d2 = w & 0x7F
                    if kind == 1, [0xF8, 0xFA, 0xFB, 0xFC].contains(status), ownsClock(from, time) {
                        tm_midi(0xF | status << 8, time)
                    } else if kind == 2 {
                        tm_midi(status >> 4 | status << 8 | d1 << 16 | d2 << 24, time)
                    }
                    i += kind < 3 ? 1 : kind < 5 ? 2 : 4        // la longueur d'un message dépend de son type
                }
            }
        }
    }
    private func ownsClock(_ from: Int, _ t: UInt64) -> Bool {
        clockLock.lock(); defer { clockLock.unlock() }
        if from != clockOwner, clockSeen != 0, t < clockSeen + MIDI.second { return false }
        clockOwner = from
        clockSeen = t
        return true
    }
}
