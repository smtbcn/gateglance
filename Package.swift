// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "GateGlance",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "GateGlance", targets: ["GateGlance"]),
        .executable(name: "gateglance-helper", targets: ["gateglance-helper"])
    ],
    targets: [
        // Saf mantık: AppKit/SwiftUI içermez.
        .target(
            name: "GateGlanceCore",
            path: "Sources/GateGlanceCore"
        ),
        // Yetkili yardımcının mantığı: kasa, tünel denetleyicisi, XPC. Tüm yollar `HelperPaths` ile gelir.
        .target(
            name: "GateGlanceHelperCore",
            dependencies: ["GateGlanceCore"],
            path: "Sources/GateGlanceHelperCore"
        ),
        // Yalnız `main`: servis kipinde yollar sabittir, ortam ya da argümanla değişmez, root değilse çıkar.
        // Tek ek kip salt okunur onay hakkı denetimidir (--hak-denetle, --hak-denetle-dosya).
        .executableTarget(
            name: "gateglance-helper",
            dependencies: ["GateGlanceHelperCore"],
            path: "Sources/gateglance-helper"
        ),
        .executableTarget(
            name: "GateGlance",
            dependencies: ["GateGlanceCore"],
            path: "Sources/GateGlance"
        ),
        .testTarget(
            name: "GateGlanceCoreTests",
            dependencies: ["GateGlanceCore"],
            path: "Tests/GateGlanceCoreTests"
        ),
        .testTarget(
            name: "GateGlanceHelperCoreTests",
            dependencies: ["GateGlanceHelperCore", "GateGlanceCore"],
            path: "Tests/GateGlanceHelperCoreTests"
        )
    ]
)
