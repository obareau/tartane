// SPDX-License-Identifier: GPL-3.0-only
import CTartane

extension tm_state_t {
    var lights: [UInt8] { withUnsafeBytes(of: light) { Array($0) } }
    var engines: [String] { withUnsafeBytes(of: engine) { b in (0..<4).map { tm_text(b[($0 * 12)..<($0 * 12 + 12)]) } } }
    var projectName: String? { let n = withUnsafeBytes(of: name) { tm_text($0[...]) }; return n.isEmpty ? nil : n }
    var letter: String? { slot >= 0 ? ["A", "B", "C", "D"][Int(slot) & 3] : nil }
}
func tm_text(_ b: Slice<UnsafeRawBufferPointer>) -> String { String(decoding: b.prefix { $0 != 0 }, as: UTF8.self) }
