import AppKit
import GateGlanceCore
import XCTest
@testable import GateGlance

@MainActor
final class GateIconTests: XCTestCase {
    private static let states: [(name: String, kind: StatusIconKind, frame: Int)] = [
        ("profil yok", .noProfile, 0), ("kapalı", .off, 0), ("açılıyor 1", .connecting, 0), ("açılıyor 2", .connecting, 1),
        ("açık", .on, 0), ("kapanıyor 1", .disconnecting, 0), ("kapanıyor 2", .disconnecting, 1), ("koptu", .dropped, 0),
        ("hata", .failed, 0), ("dışarıdan açık", .external, 0), ("yanıt yok", .noResponse, 0),
    ]

    /// Görselin verilen ölçekteki saydamlık kanalı.
    private func alpha(_ image: NSImage, scale: Int) throws -> [UInt8] {
        let side = Int(GateIcon.grid) * scale
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        try pixels.withUnsafeMutableBytes { buffer in
            let context = try XCTUnwrap(CGContext(
                data: buffer.baseAddress, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ))
            NSGraphicsContext.saveGraphicsState()
            defer { NSGraphicsContext.restoreGraphicsState() }
            NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
            image.draw(in: NSRect(x: 0, y: 0, width: side, height: side))
        }
        return stride(from: 3, to: pixels.count, by: 4).map { pixels[$0] }
    }

    func testEveryStateIsAnEighteenPointTemplateWithLabel() {
        for state in Self.states {
            let image = StatusIcon.image(for: state.kind, frame: state.frame, accessibilityLabel: state.name)
            XCTAssertTrue(image.isTemplate, state.name)
            XCTAssertEqual(image.size, NSSize(width: 18, height: 18), state.name)
            XCTAssertEqual(image.accessibilityDescription, state.name)
        }
    }

    /// Durumlar renksiz çizilir; her ikili, 1x'te bile en az 8 pikselde belirgin biçimde ayrılmalı.
    func testEveryPairOfStatesDiffersInShape() throws {
        for scale in [1, 2] {
            let drawn = try Self.states.map { ($0.name, try alpha(StatusIcon.image(for: $0.kind, frame: $0.frame), scale: scale)) }
            for i in drawn.indices {
                XCTAssertGreaterThan(drawn[i].1.filter { $0 > 200 }.count, 40 * scale * scale, "\(drawn[i].0) boş")
                for j in drawn.indices where j > i {
                    let differing = zip(drawn[i].1, drawn[j].1).filter { abs(Int($0) - Int($1)) > 128 }.count
                    XCTAssertGreaterThanOrEqual(differing, 8 * scale * scale, "\(drawn[i].0) / \(drawn[j].0) @\(scale)x")
                }
            }
        }
    }

    /// Kare yalnız açılıyor ve kapanıyor durumlarında görüntüyü değiştirir.
    func testOnlyTransitionsAnimate() {
        for state in Self.states where state.frame == 0 {
            let same = GateIcon.path(for: state.kind, frame: 0) == GateIcon.path(for: state.kind, frame: 1)
            XCTAssertEqual(!same, StatusIcon.animates(state.kind), state.name)
        }
    }

    /// icns bütün boyları içermeli (nokta boyu, piksel).
    func testAppIconContainsEverySize() throws {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("../../Resources/AppIcon.icns").standardizedFileURL
        let data = try Data(contentsOf: url)
        XCTAssertEqual(data.prefix(4), Data("icns".utf8))
        let found = Set(NSBitmapImageRep.imageReps(with: data).map { "\(Int($0.size.width))/\($0.pixelsWide)" })
        XCTAssertEqual(found, [
            "16/16", "16/32", "32/32", "32/64", "128/128", "128/256", "256/256", "256/512", "512/512", "512/1024",
        ])
    }
}
