import XCTest
@testable import GateGlanceCore

final class ProfileChangePolicyTests: XCTestCase {
    private let certA = String(repeating: "0a", count: 32)
    private let certB = String(repeating: "0b", count: 32)

    private func base(certs: [String] = []) -> VPNProfile {
        VPNProfile(name: "Deneme", host: "vpn.example.com", port: 443, username: "deneme", trustedCerts: certs, realm: nil, probeAddress: nil)
    }

    private func needs(_ existing: VPNProfile?, _ new: VPNProfile, password: Bool) -> Bool {
        ProfileChangePolicy.requiresApproval(existing: existing, new: new, newPasswordGiven: password)
    }

    func testNewProfileNeedsNoApproval() {
        XCTAssertFalse(needs(nil, base(certs: [certA]), password: true))
        XCTAssertFalse(needs(nil, base(), password: false))
    }

    func testSameValuesNeedNoApproval() {
        XCTAssertFalse(needs(base(), base(), password: false))
        XCTAssertFalse(needs(base(certs: [certA]), base(certs: [certA]), password: false))
    }

    func testNameAndProbeChangesNeedNoApproval() {
        var changed = base(certs: [certA])
        changed.name = "Başka ad"
        changed.probeAddress = "10.0.0.1:443"
        XCTAssertFalse(needs(base(certs: [certA]), changed, password: false))
    }

    // Her sunucu alanı için ayrı: şifre korunurken onay ister, yeni şifreyle istemez.

    func testHostChangeWithKeptPasswordNeedsApproval() {
        var changed = base(); changed.host = "baska.example.com"
        XCTAssertTrue(needs(base(), changed, password: false))
        XCTAssertFalse(needs(base(), changed, password: true))
    }

    func testPortChangeWithKeptPasswordNeedsApproval() {
        var changed = base(); changed.port = 10443
        XCTAssertTrue(needs(base(), changed, password: false))
        XCTAssertFalse(needs(base(), changed, password: true))
    }

    func testUsernameChangeWithKeptPasswordNeedsApproval() {
        var changed = base(); changed.username = "baska"
        XCTAssertTrue(needs(base(), changed, password: false))
        XCTAssertFalse(needs(base(), changed, password: true))
    }

    func testRealmChangeWithKeptPasswordNeedsApproval() {
        var added = base(); added.realm = "alan"
        XCTAssertTrue(needs(base(), added, password: false))
        XCTAssertFalse(needs(base(), added, password: true))
        var other = base(); other.realm = "baska"
        XCTAssertTrue(needs(added, other, password: false))
        XCTAssertTrue(needs(added, base(), password: false), "realm silmek de değişikliktir")
    }

    func testFirstFingerprintWithKeptPasswordNeedsApprovalButNotWithNewPassword() {
        XCTAssertTrue(needs(base(), base(certs: [certA]), password: false), "boştan doluya")
        XCTAssertFalse(needs(base(), base(certs: [certA]), password: true), "yeni şifreyle ilk parmak izi serbest")
    }

    func testReplacingOrRemovingFingerprintAlwaysNeedsApproval() {
        for password in [false, true] {
            XCTAssertTrue(needs(base(certs: [certA]), base(certs: [certB]), password: password), "değiştirme, şifre \(password)")
            XCTAssertTrue(needs(base(certs: [certA]), base(), password: password), "doludan boşa, şifre \(password)")
            XCTAssertTrue(needs(base(certs: [certA]), base(certs: [certA, certB]), password: password), "ekleme, şifre \(password)")
        }
    }

    func testChangedServerFieldsListsExactlyTheChangedOnes() {
        var changed = base(certs: [certA])
        changed.host = "x.example.com"
        changed.realm = "r"
        XCTAssertEqual(
            Set(ProfileChangePolicy.changedServerFields(existing: base(certs: [certA]), new: changed)),
            [.host, .realm]
        )
        XCTAssertEqual(ProfileChangePolicy.changedServerFields(existing: base(), new: base()), [])
    }

    func testDeniedMessageText() {
        XCTAssertEqual(ProfileChangePolicy.deniedMessage, "Adres değişti: şifreyi yeniden girin ya da onaylayın.")
    }
}
