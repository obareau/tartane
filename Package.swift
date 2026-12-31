// swift-tools-version:5.10
// Tartane — le synthé Felucca (firmware du FM-1) en app macOS native.
import PackageDescription

let package = Package(
    name: "Tartane",
    platforms: [.macOS("12.3")],
    targets: [
        // Le firmware d'origine, compilé tel quel : engine.c inclut ses sources, les autres .c ne se compilent pas seuls.
        .target(
            name: "CTartane", path: "Sources/CTartane", exclude: ["upstream"], sources: ["engine.c", "bridge.c"],
            cSettings: [.headerSearchPath("upstream"), .headerSearchPath("upstream/gen"), .headerSearchPath("upstream/firmware/src"), .headerSearchPath("upstream/firmware/hal"),
                        .headerSearchPath("upstream/firmware/bsp/chip"), .headerSearchPath("upstream/firmware/bsp/boards/fm1"),
                        .unsafeFlags(["-O2", "-w", "-ffp-contract=off"])]),
        .executableTarget(name: "Tartane", dependencies: ["CTartane"], path: "Sources/Tartane"),
    ]
)
