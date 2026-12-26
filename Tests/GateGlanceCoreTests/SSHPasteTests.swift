import XCTest
@testable import GateGlanceCore

/// Form doldurma ve ilk bağlanış kararı. Ayrıştırıcının kendi testleri ayrıdır (taslak ayrıştırıcı yalnız akışı sürer).
final class SSHPasteTests: XCTestCase {
    private let ed25519 = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAICZdTohRRip8NetbGAAZBQFLygoLZTQLsKkWY2LPqqbd"
    private let rsa = "ssh-rsa AAAAB3NzaC1yc2EAAAADAQABAAABAQDF1ehL0x1NBGI+gsSKGzVfwD2rcXNTijvDppO7bhgW2mcFx+/35kPUGvpkiZqesrQdXgHcL5wAbQP9pqZaw0rGyWjM8vSC48HMHjdeqEQsA5r2WZm1Kq8I7n6wGki/F9ihiiHk/lZBwWHCaET9p9v74gNKzd0AwHAcQya/JdDtqMfMfsqqSKj39knA6K3ePUzQtUdE8uAqP/h80eGgTm4lh+KEytZiCiES0RI/r3hTTM9N2VkAmO/VDWUNP6dztO82GKKANaNTDG3BbYwTLVmHEJTjafX6nA1+mFjqU3Fn2Yx2XjEy9cYFNF1Sc5MyQF4cTPSOjkGKR0eBVQKbN/Q9"

    private func key(_ line: String) -> SSHHostKey {
        SSHHostKey(line: line, fingerprint: SSHHostKeyFormat.fingerprint(line) ?? "")
    }

    func testIPUserPasswordTextFillsEverythingElseIsAsked() {
        let pasted = ConnectionPasteParser.server(from: "IP: 10.20.30.40\nKullanıcı: deneme\nŞifre: gizli-sifre")
        let form = SSHPaste.form(from: pasted, taken: [])
        XCTAssertEqual(form.host, "10.20.30.40")
        XCTAssertEqual(form.username, "deneme")
        XCTAssertEqual(form.password, "gizli-sifre")
        XCTAssertEqual(form.port, "22", "port yoksa 22")
        XCTAssertEqual(form.alias, "sunucu-10-20-30-40", "ad yoksa adresten öneri")
        XCTAssertTrue(form.missing.isEmpty)
        XCTAssertNil(SSHServerValidator.aliasIssue(form.alias))
    }

    func testMissingFieldsAreListedAndUncertainOnesFlagged() {
        let onlyHost = SSHPaste.form(from: ConnectionPasteParser.server(from: "Sunucu: sunucu1.example.com"), taken: [])
        XCTAssertEqual(onlyHost.missing, [.username, .password])
        XCTAssertEqual(onlyHost.alias, "sunucu1")
        var pasted = PastedServer()
        pasted.host = PastedValue(value: "a.example.com", isCertain: true)
        pasted.username = PastedValue(value: "ali", isCertain: false)
        pasted.port = PastedValue(value: 2200, isCertain: false)
        pasted.password = PastedValue(value: "p", isCertain: true)
        let form = SSHPaste.form(from: pasted, taken: [])
        XCTAssertEqual(form.uncertain, [.username, .port])
        XCTAssertEqual(form.port, "2200")
        XCTAssertTrue(form.missing.isEmpty)
    }

    func testPrivateKeyInTextSatisfiesCredential() {
        var pasted = PastedServer()
        pasted.host = PastedValue(value: "a.example.com", isCertain: true)
        pasted.username = PastedValue(value: "ali", isCertain: true)
        pasted.privateKey = "-----BEGIN OPENSSH PRIVATE KEY-----\nxx\n-----END OPENSSH PRIVATE KEY-----\n"
        XCTAssertTrue(SSHPaste.form(from: pasted, taken: []).missing.isEmpty)
        pasted.isPuTTYKey = true
        pasted.privateKey = nil
        let putty = SSHPaste.form(from: pasted, taken: [])
        XCTAssertTrue(putty.isPuTTYKey)
        XCTAssertTrue(SSHPaste.puttyMessage.contains("Export OpenSSH key"))
    }

    func testAliasSuggestionAvoidsTakenNames() {
        XCTAssertEqual(SSHPaste.suggestAlias(host: "web.example.com", taken: ["web"]), "web-2")
        XCTAssertEqual(SSHPaste.suggestAlias(host: "", taken: []), "")
        XCTAssertNil(SSHServerValidator.aliasIssue(SSHPaste.suggestAlias(host: "2001:db8::1", taken: [])))
        XCTAssertNil(SSHServerValidator.aliasIssue(SSHPaste.suggestAlias(host: "çğ.example.com", taken: [])))
    }

    func testFirstConnectDecision() {
        let keys = [key(rsa), key(ed25519)]
        XCTAssertEqual(SSHPaste.firstConnect(scanned: keys, pasted: []), .needsApproval)
        XCTAssertEqual(SSHPaste.firstConnect(scanned: keys, pasted: [key(ed25519).fingerprint]), .autoApproved([key(ed25519)]))
        XCTAssertEqual(SSHPaste.firstConnect(scanned: keys, pasted: [key(ed25519).fingerprint + "="]), .autoApproved([key(ed25519)]), "dolgu atılır")
        XCTAssertEqual(SSHPaste.firstConnect(scanned: keys, pasted: ["SHA256:" + String(repeating: "A", count: 43)]), .mismatch)
    }

    func testPrimaryKeyPrefersEd25519() {
        XCTAssertEqual(SSHPaste.primary([key(rsa), key(ed25519)])?.type, "ssh-ed25519")
        XCTAssertEqual(SSHPaste.primary([key(rsa)])?.type, "ssh-rsa")
        XCTAssertNil(SSHPaste.primary([SSHHostKey]()))
        XCTAssertEqual(SSHPaste.primary([SSHHostKeyDisplay(type: "ssh-rsa", fingerprint: "a"), SSHHostKeyDisplay(type: "ssh-ed25519", fingerprint: "b")])?.fingerprint, "b")
    }

    func testVPNPasteFillsDraftAndAsksOnlyMissing() {
        var pasted = PastedVPN()
        pasted.host = PastedValue(value: "vpn.example.com", isCertain: true)
        pasted.username = PastedValue(value: "ali", isCertain: false)
        pasted.trustedCertificates = [String(repeating: "ab", count: 32)]
        let form = VPNPasteForm(from: pasted)
        XCTAssertEqual(form.draft.host, "vpn.example.com")
        XCTAssertEqual(form.draft.name, "vpn")
        XCTAssertEqual(form.draft.port, "443")
        XCTAssertEqual(form.uncertain, [.username])
        XCTAssertEqual(form.missing, [.password])
        XCTAssertEqual(form.draft.trustedCerts, String(repeating: "ab", count: 32))
        // Sertifika izi elle girilenle aynı doğrulayıcıdan geçer.
        XCTAssertTrue(ProfileValidator.validate(form.draft).errors[.trustedCerts] == nil)
    }
}
