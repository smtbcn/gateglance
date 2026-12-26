// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "GateGlance",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "GateGlance", targets: ["GateGlance"]),
        .executable(name: "gateglance-helper", targets: ["gateglance-helper"]),
        .executable(name: "gg-ssh", targets: ["gg-ssh"])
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
        // SSH oturum katmanı (uygulama tarafı): ana bağlantılar, gg-ssh soketi, ssh ayarı üretici ve bağlayıcı.
        .target(
            name: "GateGlanceSSH",
            dependencies: ["GateGlanceCore"],
            path: "Sources/GateGlanceSSH"
        ),
        // ssh ile uygulama arasındaki küçük aracı. Yalnız Darwin kullanır: her `ssh` çağrısında çalışır, hızlı açılmalı.
        .executableTarget(
            name: "gg-ssh",
            path: "Sources/gg-ssh"
        ),
        .executableTarget(
            name: "GateGlance",
            dependencies: ["GateGlanceCore", "GateGlanceSSH"],
            path: "Sources/GateGlance"
        ),
        .testTarget(
            name: "GateGlanceTests",
            dependencies: ["GateGlance", "GateGlanceCore"],
            path: "Tests/GateGlanceTests"
        ),
        .testTarget(
            name: "GateGlanceCoreTests",
            dependencies: ["GateGlanceCore"],
            path: "Tests/GateGlanceCoreTests"
        ),
        // gg-ssh bağımlılığı, testlerin gerçek ikiliyi (`.build/.../gg-ssh`) kullanabilmesi için derletir.
        .testTarget(
            name: "GateGlanceSSHTests",
            dependencies: ["GateGlanceSSH", "GateGlanceCore", "gg-ssh"],
            path: "Tests/GateGlanceSSHTests"
        ),
        .testTarget(
            name: "GateGlanceHelperCoreTests",
            dependencies: ["GateGlanceHelperCore", "GateGlanceCore"],
            path: "Tests/GateGlanceHelperCoreTests"
        )
    ]
)
