import XCTest
@testable import GateGlanceCore

final class SecretTests: XCTestCase {
    private let value = "deneme-gizli-9876"

    func testPrintDumpAndInterpolationDoNotLeak() {
        let secret = Secret(value)
        var printed = ""
        print(secret, to: &printed)
        var dumped = ""
        dump(secret, to: &dumped)
        let outputs = [
            "\(secret)", String(describing: secret), String(reflecting: secret),
            printed, dumped, "\(Mirror(reflecting: secret).children.count)",
        ]
        for output in outputs {
            XCTAssertFalse(output.contains(value), output)
            XCTAssertFalse(output.contains("9876"), output)
        }
    }

    func testSecretInsideOtherValuesDoesNotLeak() {
        struct Holder { var label: String; var password: Secret }
        let holder = Holder(label: "x", password: Secret(value))
        var dumped = ""
        dump(holder, to: &dumped)
        XCTAssertFalse(dumped.contains(value))
        XCTAssertFalse("\(holder)".contains(value))
        XCTAssertFalse("\([holder])".contains(value))
        XCTAssertFalse("\(Optional(holder.password) as Any)".contains(value))
    }

    func testRevealAndSize() {
        let secret = Secret(value)
        XCTAssertEqual(secret.revealed(), value)
        XCTAssertEqual(secret.byteCount, value.utf8.count)
        XCTAssertTrue(Secret("").isEmpty)
    }

    func testProfileAndEntryCarryNoPasswordField() {
        let profile = VPNProfile(name: "Ofis VPN", host: "vpn.example.com", username: "deneme")
        let labels = Mirror(reflecting: profile).children.compactMap { $0.label }
        XCTAssertFalse(labels.contains { $0.lowercased().contains("pass") || $0.lowercased().contains("secret") })
        let entry = ProfileEntry(profile: profile, hasPassword: true)
        let entryLabels = Mirror(reflecting: entry).children.compactMap { $0.label }
        XCTAssertEqual(Set(entryLabels), ["profile", "hasPassword"])
    }
}
