// SPDX-License-Identifier: GPL-3.0-only
import AppKit

let app = NSApplication.shared
let args = CommandLine.arguments
func after(_ flag: String) -> String? { args.firstIndex(of: flag).flatMap { $0 + 1 < args.count ? args[$0 + 1] : nil } }
if args.contains("--selftest") { exit(SelfTest.run()) }
if args.contains("--selftest-prises") { exit(SelfTest.takes()) }
if args.contains("--selftest-midi") { exit(SelfTest.midi()) }
if let f = after("--selftest-memoire") { exit(SelfTest.memory(f)) }
if let f = after("--snapshot") { exit(SelfTest.snapshot(f)) }
// une vérification inconnue ne doit jamais ouvrir l'app sur la vraie mémoire
if let a = args.dropFirst().first(where: { $0.hasPrefix("--") }) { print("option inconnue : \(a)"); exit(2) }
let delegate = AppDelegate()
app.setActivationPolicy(.regular)
app.mainMenu = AppDelegate.menu(delegate)
app.delegate = delegate
app.run()
