import XCTest
@testable import GateGlanceCore

final class SSHImportTests: XCTestCase {
    private let home = "/Users/ornek"
    private let ed25519 = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAICZdTohRRip8NetbGAAZBQFLygoLZTQLsKkWY2LPqqbd"
    private let other = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIBhYlG1l0tQeUq3kZf9m3x0o8nV2cH7sPqRjD4tWuAeK"
    private let rsa = "ssh-rsa AAAAB3NzaC1yc2EAAAADAQABAAABAQDF1ehL0x1NBGI+gsSKGzVfwD2rcXNTijvDppO7bhgW2mcFx+/35kPUGvpkiZqesrQdXgHcL5wAbQP9pqZaw0rGyWjM8vSC48HMHjdeqEQsA5r2WZm1Kq8I7n6wGki/F9ihiiHk/lZBwWHCaET9p9v74gNKzd0AwHAcQya/JdDtqMfMfsqqSKj39knA6K3ePUzQtUdE8uAqP/h80eGgTm4lh+KEytZiCiES0RI/r3hTTM9N2VkAmO/VDWUNP6dztO82GKKANaNTDG3BbYwTLVmHEJTjafX6nA1+mFjqU3Fn2Yx2XjEy9cYFNF1Sc5MyQF4cTPSOjkGKR0eBVQKbN/Q9"

    private func key(_ line: String) -> SSHHostKey {
        SSHHostKey(line: line, fingerprint: SSHHostKeyFormat.fingerprint(line) ?? "")
    }

    // MARK: ssh -G çıktısı

    func testResolvedOutputBecomesCandidate() {
        let output = """
        host dev
        user ali
        hostname sunucu1.example.com
        port 2222
        identityfile ~/.ssh/yok
        identityfile ~/.ssh/ozel
        userknownhostsfile ~/.ssh/known_hosts ~/.ssh/known_hosts2
        hostkeyalias takma
        proxyjump none
        proxycommand none
        """
        let candidate = SSHResolvedConfig.candidate(name: "dev", output: output, home: home) { $0 == self.home + "/.ssh/ozel" }
        XCTAssertEqual(candidate.host, "sunucu1.example.com")
        XCTAssertEqual(candidate.port, 2222)
        XCTAssertEqual(candidate.user, "ali")
        XCTAssertEqual(candidate.identityFile, home + "/.ssh/ozel", "var olan ilk dosya")
        XCTAssertEqual(candidate.hostKeyAlias, "takma")
        XCTAssertEqual(candidate.knownHostsFiles, [home + "/.ssh/known_hosts", home + "/.ssh/known_hosts2"])
        XCTAssertNil(candidate.unsupportedReason)
        XCTAssertEqual(candidate.target, "ali@sunucu1.example.com:2222")
    }

    func testDefaultKeyIsUsedWhenConfiguredOneIsMissing() {
        let output = "hostname a.example.com\nuser u\nport 22\nidentityfile ~/.ssh/yok\n"
        let candidate = SSHResolvedConfig.candidate(name: "a", output: output, home: home) { $0 == self.home + "/.ssh/id_ed25519" }
        XCTAssertEqual(candidate.identityFile, home + "/.ssh/id_ed25519")
        let none = SSHResolvedConfig.candidate(name: "a", output: output, home: home) { _ in false }
        XCTAssertNil(none.identityFile)
    }

    func testProxyAndInvalidValuesAreUnsupported() {
        let jump = SSHResolvedConfig.candidate(name: "j", output: "hostname a.example.com\nuser u\nport 22\nproxyjump kapi\n", home: home) { _ in false }
        XCTAssertNotNil(jump.unsupportedReason)
        let command = SSHResolvedConfig.candidate(name: "c", output: "hostname a.example.com\nuser u\nport 22\nproxycommand nc %h %p\n", home: home) { _ in false }
        XCTAssertNotNil(command.unsupportedReason)
        let badHost = SSHResolvedConfig.candidate(name: "h", output: "hostname -oProxy\nuser u\nport 22\n", home: home) { _ in false }
        XCTAssertNotNil(badHost.unsupportedReason)
        let badUser = SSHResolvedConfig.candidate(name: "u", output: "hostname a.example.com\nuser a b\nport 22\n", home: home) { _ in false }
        XCTAssertNotNil(badUser.unsupportedReason)
    }

    func testIdentityTokensAndRelativePaths() {
        XCTAssertEqual(SSHResolvedConfig.expand("%d/.ssh/k", home: home), home + "/.ssh/k")
        XCTAssertNil(SSHResolvedConfig.expand("%h/k", home: home), "başka belirteç atlanır")
        XCTAssertNil(SSHResolvedConfig.expand("k", home: home), "göreli yol atlanır")
    }

    // MARK: Ad önerisi

    func testAliasSuggestion() {
        XCTAssertEqual(SSHImportAlias.suggest(for: "web-1", taken: []), "gg-web-1")
        XCTAssertEqual(SSHImportAlias.suggest(for: "web-1", taken: ["gg-web-1"]), "gg-web-1-2")
        XCTAssertEqual(SSHImportAlias.suggest(for: "web-1", taken: ["gg-web-1", "gg-web-1-2"]), "gg-web-1-3")
        XCTAssertEqual(SSHImportAlias.suggest(for: "GG-Web", taken: []), "gg-GG-Web")
        XCTAssertNil(SSHServerValidator.aliasIssue(SSHImportAlias.suggest(for: "çok/tuhaf ad..x", taken: [])))
        XCTAssertNil(SSHServerValidator.aliasIssue(SSHImportAlias.suggest(for: String(repeating: "a", count: 200), taken: [])))
    }

    func testAlreadyAddedMatchesAddressPortAndUser() {
        let candidate = SSHImportCandidate(name: "x", host: "Sunucu1.example.com", port: 22, user: "ali")
        let same = SSHServer(alias: "a", host: "sunucu1.example.com", port: 22, username: "ali")
        XCTAssertTrue(SSHImportAlias.isAdded(candidate, among: [same]))
        var otherPort = same; otherPort.port = 2222
        var otherUser = same; otherUser.username = "veli"
        XCTAssertFalse(SSHImportAlias.isAdded(candidate, among: [otherPort, otherUser]))
    }

    func testConfigShadowWarning() {
        XCTAssertNotNil(SSHServerValidator.configShadowWarning(alias: "Dev", configHosts: ["dev"]))
        XCTAssertNil(SSHServerValidator.configShadowWarning(alias: "gg-dev", configHosts: ["dev"]))
        XCTAssertNil(SSHServerValidator.configShadowWarning(alias: "", configHosts: [""]))
    }

    // MARK: known_hosts

    func testLookupName() {
        XCTAssertEqual(SSHKnownHosts.lookupName(host: "a.example.com", port: 22, alias: nil), "a.example.com")
        XCTAssertEqual(SSHKnownHosts.lookupName(host: "a.example.com", port: 2222, alias: nil), "[a.example.com]:2222")
        XCTAssertEqual(SSHKnownHosts.lookupName(host: "a.example.com", port: 22, alias: "takma"), "takma")
        XCTAssertEqual(SSHKnownHosts.lookupName(host: "a.example.com", port: 2222, alias: "takma"), "[takma]:2222")
    }

    func testParseFoundHandlesCommentsHashedNamesAndMarkers() {
        let output = """
        # Host a.example.com found: line 3
        |1|c2FsdA==|aGFzaA== \(ed25519)
        # Host a.example.com found: line 4
        @revoked a.example.com \(other)
        @cert-authority *.example.com \(rsa) yorum
        @bilinmeyen a \(rsa)
        a.example.com,10.0.0.1 \(rsa) kullanıcı yorumu
        """
        let entries = SSHKnownHosts.parseFound(output)
        XCTAssertEqual(entries.map(\.marker), [.none, .revoked, .certAuthority, .none])
        XCTAssertEqual(entries[0].key, ed25519)
        XCTAssertEqual(entries[3].key, rsa)
    }

    func testDecisionMatchingSameTypeKeepsOnlyMatchingKeys() {
        let scanned = [key(ed25519), key(rsa)]
        let verdict = SSHKnownHosts.decide(scanned: scanned, known: [SSHKnownHostsEntry(marker: .none, key: ed25519)])
        XCTAssertEqual(verdict, .matches([key(ed25519)]), "yalnız eşleşen anahtar kaydedilir")
    }

    func testDecisionUnknownWhenNoEntries() {
        XCTAssertEqual(SSHKnownHosts.decide(scanned: [key(ed25519)], known: []), .unknown)
        XCTAssertEqual(SSHKnownHosts.decide(scanned: [key(ed25519)], known: [SSHKnownHostsEntry(marker: .certAuthority, key: ed25519)]), .unknown)
    }

    func testDecisionMismatchWhenSameTypeDiffers() {
        let verdict = SSHKnownHosts.decide(scanned: [key(ed25519)], known: [SSHKnownHostsEntry(marker: .none, key: other)])
        XCTAssertEqual(verdict, .mismatch(known: [other]))
    }

    func testDecisionMismatchWhenNoTypeOverlapOrPartialConflict() {
        XCTAssertEqual(SSHKnownHosts.decide(scanned: [key(ed25519)], known: [SSHKnownHostsEntry(marker: .none, key: rsa)]), .mismatch(known: [rsa]))
        let partial = SSHKnownHosts.decide(
            scanned: [key(ed25519), key(rsa)],
            known: [SSHKnownHostsEntry(marker: .none, key: ed25519), SSHKnownHostsEntry(marker: .none, key: SSHHostKeyFormat.normalize("ssh-rsa AAAAB3NzaC1yc2EAAAADAQABAAAAgQDXXXX") ?? "ssh-rsa AAAAB3NzaC1yc2EAAAADAQABAAAAgQDXXXX")]
        )
        XCTAssertEqual(partial, .mismatch(known: [ed25519, "ssh-rsa AAAAB3NzaC1yc2EAAAADAQABAAAAgQDXXXX"]), "bir tür uyuşmuyorsa kısmi eşleşme güven vermez")
    }

    func testDecisionRevokedWinsOverMatch() {
        let verdict = SSHKnownHosts.decide(
            scanned: [key(ed25519)],
            known: [SSHKnownHostsEntry(marker: .none, key: ed25519), SSHKnownHostsEntry(marker: .revoked, key: ed25519)]
        )
        XCTAssertEqual(verdict, .revoked)
        // Sunucunun göstermediği iptal edilmiş anahtar sorun değildir.
        XCTAssertEqual(SSHKnownHosts.decide(scanned: [key(ed25519)], known: [SSHKnownHostsEntry(marker: .revoked, key: other)]), .unknown)
    }

    func testKeyStateFromInspection() {
        let keys = [key(ed25519)]
        XCTAssertEqual(SSHImportKeyState(SSHHostKeyInspection(scanned: keys, verdict: .matches(keys))).savableKeys, keys)
        XCTAssertNil(SSHImportKeyState(SSHHostKeyInspection(scanned: keys, verdict: .unknown)).savableKeys, "onaysız kaydedilemez")
        XCTAssertNil(SSHImportKeyState(SSHHostKeyInspection(scanned: keys, verdict: .mismatch(known: [other]))).savableKeys)
        XCTAssertNil(SSHImportKeyState(SSHHostKeyInspection(scanned: keys, verdict: .revoked)).savableKeys)
        XCTAssertEqual(SSHImportKeyState.approved(keys).savableKeys, keys)
    }

    // MARK: Anahtar dosyası ve deneme

    func testPassphraseProtectionIsReadFromHeader() {
        func container(cipher: String) -> Data {
            func string(_ text: String) -> Data { var d = Data(); d.append(contentsOf: withUnsafeBytes(of: UInt32(text.utf8.count).bigEndian, Array.init)); d.append(Data(text.utf8)); return d }
            var data = Data("openssh-key-v1\u{0}".utf8)
            data += string(cipher) + string(cipher == "none" ? "none" : "bcrypt") + string("") 
            data.append(contentsOf: [0, 0, 0, 1])
            return data
        }
        func pem(_ data: Data) -> Data { Data(("-----BEGIN OPENSSH PRIVATE KEY-----\n" + data.base64EncodedString() + "\n-----END OPENSSH PRIVATE KEY-----\n").utf8) }
        XCTAssertTrue(SSHKeyFile.isPassphraseProtected(pem(container(cipher: "aes256-ctr"))))
        XCTAssertFalse(SSHKeyFile.isPassphraseProtected(pem(container(cipher: "none"))))
        XCTAssertFalse(SSHKeyFile.isPassphraseProtected(Data("rastgele".utf8)))
    }

    func testTryResultTexts() {
        XCTAssertEqual(SSHTryResult(state: .open).text, "Çalışıyor")
        XCTAssertEqual(SSHTryResult(state: .failed(.unreachable)).text, SSHSessionFailure.unreachable.message)
        XCTAssertFalse(SSHTryResult(state: .failed(.wrongCredentials)).isSuccess)
        XCTAssertEqual(SSHTryResult(scan: .success([key(ed25519)]), stored: [ed25519]).text, "Ulaşılıyor; şifre terminalde sorulacak")
        XCTAssertEqual(SSHTryResult(scan: .success([key(ed25519)]), stored: []), .reachable)
        XCTAssertEqual(SSHTryResult(scan: .success([key(other)]), stored: [ed25519]), .failed(SSHSessionFailure.hostKeyChanged.message))
        struct E: Error {}
        XCTAssertFalse(SSHTryResult(scan: .failure(E()), stored: []).isSuccess)
    }
}
