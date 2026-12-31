// SPDX-License-Identifier: GPL-3.0-only
import Accelerate
import CTartane
import Foundation

/// Un WAV 24 bits stéréo à 44,1 kHz : exactement ce que calcule la machine. L'en-tête est remis à jour chaque seconde,
/// donc un fichier interrompu reste lisible.
final class WavFile {
    static let rate = 44_100, frameBytes = 6
    let url: URL
    private let handle: FileHandle
    private(set) var frames = 0
    private var headed = 0

    init(_ url: URL) throws {
        self.url = url
        try WavFile.header(0).write(to: url, options: .withoutOverwriting)
        handle = try FileHandle(forWritingTo: url)
        try handle.seekToEnd()
    }
    private static func header(_ frames: Int) -> Data {
        var d = Data()
        func u32(_ v: Int) { withUnsafeBytes(of: UInt32(v).littleEndian) { d.append(contentsOf: $0) } }
        func u16(_ v: Int) { withUnsafeBytes(of: UInt16(v).littleEndian) { d.append(contentsOf: $0) } }
        let bytes = frames * frameBytes
        d.append(contentsOf: Array("RIFF".utf8)); u32(36 + bytes); d.append(contentsOf: Array("WAVEfmt ".utf8))
        u32(16); u16(1); u16(2); u32(rate); u32(rate * frameBytes); u16(frameBytes); u16(24)
        d.append(contentsOf: Array("data".utf8)); u32(bytes)
        return d
    }
    func write(_ samples: UnsafeBufferPointer<Float>) throws {
        var d = Data(count: samples.count * 3)
        d.withUnsafeMutableBytes { (o: UnsafeMutableRawBufferPointer) in
            for (i, v) in samples.enumerated() {
                let s = max(-8_388_608, min(8_388_607, Int32((v * 8_388_608).rounded())))
                o[3 * i] = UInt8(truncatingIfNeeded: s); o[3 * i + 1] = UInt8(truncatingIfNeeded: s >> 8); o[3 * i + 2] = UInt8(truncatingIfNeeded: s >> 16)
            }
        }
        try handle.write(contentsOf: d)
        frames += samples.count / 2
        if frames - headed >= WavFile.rate { try stamp() }
    }
    private func stamp() throws {
        headed = frames
        try handle.seek(toOffset: 0)
        try handle.write(contentsOf: WavFile.header(frames))
        try handle.seekToEnd()
    }
    func close() throws { try stamp(); try handle.close() }
}

/// L'enregistreur. Il attend le premier son ou PLAY, pour que la prise commence net, puis écrit sur son propre fil.
final class Recorder {
    enum Phase { case idle, waiting, running }
    struct Live { var phase = Phase.idle, seconds = 0.0, peaks: [Float] = [], problem: String? }

    static let folder: URL = {
        if let p = ProcessInfo.processInfo.environment["TARTANE_SUPPORT"] { return URL(fileURLWithPath: p, isDirectory: true).appendingPathComponent("Prises", isDirectory: true) }
        return FileManager.default.urls(for: .musicDirectory, in: .userDomainMask)[0].appendingPathComponent("Tartane", isDirectory: true)
    }()
    /// Une prise vient d'être rangée (fil principal).
    var onTake: ((URL) -> Void)?
    /// Une piste a dépassé le maximum d'un WAV 24 bits (fil principal).
    var onClip: ((String) -> Void)?
    /// Écrire aussi chaque piste à part. Lu au départ d'une prise.
    var split: Bool { get { lock.lock(); defer { lock.unlock() }; return wantsSplit } set { lock.lock(); wantsSplit = newValue; lock.unlock() } }
    private var wantsSplit = false

    /// Les pistes d'une prise, dans un dossier du même nom à côté d'elle.
    static func stemFolder(_ take: URL) -> URL { take.deletingLastPathComponent().appendingPathComponent(take.deletingPathExtension().lastPathComponent + " pistes", isDirectory: true) }
    private struct Stem { let file: WavFile; var peak: Float = 0 }
    private var stems: [Stem] = []

    private let queue = DispatchQueue(label: "tartane.prises", qos: .userInitiated), lock = NSLock()
    private var timer: DispatchSourceTimer?, file: WavFile?, live = Live()
    private var sent: UInt32 = 0, stopping = false, binPeak: Float = 0, binFrames = 0
    private var buffer = [Float](repeating: 0, count: 2 * 16_384), splitting = false
    private static let bin = 1024, longest = 4 * 3600 * WavFile.rate      // 4 h : sous la limite de 4 Go d'un WAV

    var state: Live { lock.lock(); defer { lock.unlock() }; return live }
    private func update(_ f: (inout Live) -> Void) { lock.lock(); f(&live); lock.unlock() }

    func toggle() { state.phase == .idle ? start() : stop() }

    func start() {
        queue.async { [self] in
            guard timer == nil else { return }
            update { $0 = Live(phase: .waiting) }
            stopping = false; binPeak = 0; binFrames = 0; splitting = split
            sent = tm_record(true)
            let t = DispatchSource.makeTimerSource(queue: queue)
            t.schedule(deadline: .now(), repeating: .milliseconds(40))
            t.setEventHandler { [weak self] in self?.drain() }
            timer = t
            t.resume()
        }
    }
    func stop() { queue.async { [self] in requestStop() } }
    private func requestStop() {
        guard timer != nil, !stopping else { return }
        stopping = true
        sent = tm_record(false)
    }
    /// Avant de quitter : termine la prise en cours et attend qu'elle soit écrite.
    func finish() {
        stop()
        let end = Date(timeIntervalSinceNow: 2)
        while queue.sync(execute: { timer != nil }), Date() < end { RunLoop.current.run(mode: .default, before: Date(timeIntervalSinceNow: 0.02)) }
        queue.sync { if timer != nil { close(nil) } }
    }

    private func drain() {
        let last = stopping && tm_record_done() == sent      // lu avant de vider : après, plus rien n'arrive
        while true {
            let n = min(Int(tm_record_ready()), buffer.count / 2)
            if n == 0 { break }
            do {
                if file == nil { try create(); update { $0.phase = .running } }
                for k in stems.indices {
                    tm_record_stem(UInt32(k), &buffer, UInt32(n))
                    try buffer.withUnsafeBufferPointer { try stems[k].file.write(UnsafeBufferPointer(rebasing: $0[0..<(2 * n)])) }
                    var top: Float = 0
                    vDSP_maxmgv(buffer, 1, &top, vDSP_Length(2 * n))
                    stems[k].peak = max(stems[k].peak, top)
                }
                _ = tm_record_read(&buffer, UInt32(n))
                try buffer.withUnsafeBufferPointer { try file!.write(UnsafeBufferPointer(rebasing: $0[0..<(2 * n)])) }
            } catch {
                _ = tm_record(false)
                return close("PRISE ARRÊTÉE : " + error.localizedDescription)
            }
            for i in 0..<n {
                binPeak = max(binPeak, abs(buffer[2 * i]), abs(buffer[2 * i + 1]))
                binFrames += 1
                if binFrames == Recorder.bin { let p = binPeak; update { $0.peaks.append(p) }; binPeak = 0; binFrames = 0 }
            }
            let s = Double(file!.frames) / Double(WavFile.rate)
            update { $0.seconds = s }
        }
        if tm_record_lost() > 0 { _ = tm_record(false); return close("PRISE ARRÊTÉE : LE DISQUE NE SUIT PAS") }
        if last { return close(nil) }
        if let f = file, f.frames >= Recorder.longest { requestStop() }
    }

    private func close(_ problem: String?) {
        timer?.cancel()
        timer = nil
        var p = problem
        if let f = file {
            do { try f.close() } catch { p = p ?? "PRISE INCOMPLÈTE : " + error.localizedDescription }
            let u = f.url
            for s in stems { do { try s.file.close() } catch { p = p ?? "PISTES INCOMPLÈTES : " + error.localizedDescription } }
            // une piste restée muette ne laisse pas de fichier vide derrière elle
            for s in stems where s.peak < 1e-5 { try? FileManager.default.removeItem(at: s.file.url) }
            let clipped = stems.filter { $0.peak > 1 }.map { $0.file.url.deletingPathExtension().lastPathComponent }
            if !clipped.isEmpty { DispatchQueue.main.async { self.onClip?(clipped.joined(separator: ", ")) } }
            if !stems.isEmpty { rmdir(Recorder.stemFolder(u).path) }        // ne retire qu'un dossier vide
            DispatchQueue.main.async { self.onTake?(u) }
        }
        file = nil; stems = []
        update { $0 = Live(problem: p) }
    }

    private func create() throws {
        try FileManager.default.createDirectory(at: Recorder.folder, withIntermediateDirectories: true)
        let s = tm_state(), f = DateFormatter()
        f.locale = Locale(identifier: "fr_FR"); f.dateFormat = "yyyy-MM-dd HH'h'mm ss"
        let name = (s.projectName ?? s.letter).map { Recorder.clean($0) + " " } ?? ""
        let base = "Tartane " + name + "\(s.bpm) BPM " + f.string(from: Date())
        let u = Recorder.free(base, in: Recorder.folder)
        file = try WavFile(u)
        guard splitting else { return }
        let d = Recorder.stemFolder(u)
        try FileManager.default.createDirectory(at: d, withIntermediateDirectories: false)
        let names = s.engines.enumerated().map { "\($0 + 1) \($1)" } + ["5 EFFETS"]
        for n in names { stems.append(Stem(file: try WavFile(d.appendingPathComponent(Recorder.clean(n) + ".wav")))) }
    }
    static func clean(_ n: String) -> String { n.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-") }
    static func free(_ base: String, in folder: URL) -> URL {
        var u = folder.appendingPathComponent(base + ".wav"), n = 2
        while FileManager.default.fileExists(atPath: u.path) || FileManager.default.fileExists(atPath: stemFolder(u).path) { u = folder.appendingPathComponent("\(base) (\(n)).wav"); n += 1 }
        return u
    }
}
