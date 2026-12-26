// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "GateGlance",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "GateGlance", targets: ["GateGlance"])
    ],
    targets: [
        // Saf mantık: AppKit/SwiftUI içermez.
        .target(
            name: "GateGlanceCore",
            path: "Sources/GateGlanceCore"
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
        )
    ]
)
