// SPDX-License-Identifier: GPL-3.0-only
import CTartane
import Foundation

/// La mémoire de la machine (musique en cours, projets A à D, presets, samples, réglages), dans un fichier de 1 Mo identique à la flash du FM-1.
final class Memory {
    static let folder: URL = {
        if let p = ProcessInfo.processInfo.environment["TARTANE_SUPPORT"] { return URL(fileURLWithPath: p, isDirectory: true) }
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Tartane", isDirectory: true)
    }()
    let file = Memory.folder.appendingPathComponent("memoire.bin")
    private(set) var problem: String?
    private var buffer = [UInt8](repeating: 0xFF, count: Int(TM_FLASH))
    private var pending = false

    func boot() {
        if let d = try? Data(contentsOf: file), d.count == Int(TM_FLASH) {
            [UInt8](d).withUnsafeBufferPointer { tm_boot($0.baseAddress) }
            return
        }
        // Un fichier illisible n'est jamais écrasé : il est mis de côté.
        if FileManager.default.fileExists(atPath: file.path) {
            let aside = Memory.folder.appendingPathComponent("memoire-illisible-\(Int(Date().timeIntervalSince1970)).bin")
            try? FileManager.default.moveItem(at: file, to: aside)
        }
        tm_boot(nil)
    }

    /// Écrit le fichier si la machine a écrit dans sa mémoire. Un échec est gardé et retenté au passage suivant.
    @discardableResult func flush() -> Bool {
        if tm_take_flash(&buffer) { pending = true }
        guard pending else { return true }
        do {
            try FileManager.default.createDirectory(at: Memory.folder, withIntermediateDirectories: true)
            try Data(buffer).write(to: file, options: .atomic)
            pending = false
            problem = nil
        } catch { problem = "ÉCRITURE IMPOSSIBLE : " + error.localizedDescription }
        return !pending
    }
}
