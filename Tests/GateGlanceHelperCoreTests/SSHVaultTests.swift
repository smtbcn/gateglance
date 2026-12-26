import CryptoKit
import XCTest
@testable import GateGlanceCore
@testable import GateGlanceHelperCore

/// 1c yardımcısının yazdığı kasa içeriğinin biçimi: yalnız sürüm ve VPN profilleri.
private struct VersionOneContents: Codable {
    var version = 1
    var profiles: [StoredProfile]
}

final class SSHVaultTests: XCTestCase {
    var fixture: SSHHelperFixture!
    let vpnPassword = "vpn-gizli-6020"
    let serverPassword = "sunucu-gizli-7171"
    let passphrase = "parola-gizli-8282"

    override func setUpWithError() throws { fixture = try SSHHelperFixture() }
    override func tearDown() async throws { await fixture?.shutdown() }

    private var paths: HelperPaths { fixture.root.paths }

    /// Kasayı 1c yardımcısının yazacağı gibi yazar: sürüm 1, `servers` alanı yok.
    private func writeVersionOneVault(profile: VPNProfile) throws {
        let key = try KeyManager(file: paths.keyFile, providers: [FileKeyProvider()]).loadOrCreateKey()
        let sealed = try VaultCrypto(key: key).seal(Secret(vpnPassword), for: profile.id)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let plain = try encoder.encode(VersionOneContents(profiles: [StoredProfile(profile: profile, sealedPassword: sealed)]))
        XCTAssertNil(plain.range(of: Data("servers".utf8)))
        let box = try AES.GCM.seal(plain, using: key, authenticating: Data("GateGlance vault v1".utf8))
        try FileSecurity.ensureDirectory(paths.supportDir)
        try FileSecurity.writeAtomically(Data("GGV1".utf8) + box.combined!, to: paths.vaultFile)
    }

    private func privateKeyText() throws -> String { try SSHTestKeys.pair("ed25519").privateKey }

    // MARK: Sürüm

    func testVersionOneVaultIsReadAndUpgradedOnNextWrite() async throws {
        let profile = sampleProfile()
        try writeVersionOneVault(profile: profile)
        let before = fixture.vaultBytes

        // Okuma: profil ve şifresi yerinde, sunucu yok, dosya değişmez.
        let profiles = try await fixture.service.profiles()
        XCTAssertEqual(profiles, [ProfileEntry(profile: profile, hasPassword: true)])
        let servers = try await fixture.service.servers()
        XCTAssertEqual(servers, [])
        XCTAssertEqual(try fixture.vault.openPassword(for: profile.id)?.revealed(), vpnPassword)
        XCTAssertEqual(fixture.vaultBytes, before, "okuma kasayı yazmamalı")
        XCTAssertEqual(try fixture.plainVersion(), 1)

        // İlk yazma sürüm 2'ye yükseltir; VPN kaydı ve şifresi korunur.
        let server = sampleServer()
        try await fixture.service.saveServer(server, credentials: SSHCredentialChanges(password: .set(Secret(serverPassword))))
        XCTAssertEqual(try fixture.plainVersion(), 2)
        XCTAssertEqual(VaultContents.currentVersion, 2)
        let reopened = VaultStore(paths: paths, keys: KeyManager(file: paths.keyFile, providers: [FileKeyProvider()]))
        XCTAssertEqual(try reopened.storedProfiles().map(\.profile), [profile])
        XCTAssertEqual(try reopened.openPassword(for: profile.id)?.revealed(), vpnPassword)
        XCTAssertEqual(try reopened.storedServers().map(\.server), [server])
    }

    /// Sürüm 1 yardımcısı `version > 1` gördüğünde `newerVersion` ile reddeder; bu sürüm de kendisinden yenisini reddeder
    /// ve üzerine yazmaz. Sunucu kaydedilmiş kasa sürüm 2 olarak yazılır, yani eski yardımcı onu açmaz.
    func testNewerVersionThanTwoIsRefusedUntouched() async throws {
        try await fixture.service.saveServer(sampleServer(), credentials: SSHCredentialChanges())
        XCTAssertEqual(try fixture.plainVersion(), 2, "sürüm 1 yardımcısı bu dosyayı newerVersion ile reddeder")

        let key = try KeyManager(file: paths.keyFile, providers: [FileKeyProvider()]).loadKey()
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: fixture.plainVault()) as? [String: Any])
        object["version"] = 3
        let plain = try JSONSerialization.data(withJSONObject: object)
        let blob = Data("GGV1".utf8) + (try AES.GCM.seal(plain, using: key, authenticating: Data("GateGlance vault v1".utf8)).combined!)
        try FileSecurity.writeAtomically(blob, to: paths.vaultFile)

        XCTAssertThrowsError(try fixture.vault.read()) { XCTAssertEqual($0 as? VaultError, .newerVersion) }
        let listError = await sshRefusal { _ = try await self.fixture.service.servers() }
        XCTAssertEqual(listError, .vaultUnavailable)
        let saveError = await sshRefusal { try await self.fixture.service.saveServer(sampleServer(alias: "x"), credentials: SSHCredentialChanges()) }
        XCTAssertEqual(saveError, .vaultUnavailable)
        XCTAssertEqual(fixture.vaultBytes, blob, "yeni sürüm kasanın üzerine yazılmamalı")
    }

    // MARK: Mühürler

    /// Her sır kendi alanına ve kaydına bağlı: başka alanın, başka kaydın ya da VPN şifresinin bağlamıyla açılmaz.
    func testSealsAreBoundToFieldAndRecord() throws {
        let key = SymmetricKey(size: .bits256)
        let crypto = VaultCrypto(key: key)
        let id = UUID()
        let other = UUID()
        for field in SealedField.allCases {
            let blob = try crypto.seal(Secret("deger"), field: field, id: id)
            XCTAssertEqual(try crypto.open(blob, field: field, id: id).revealed(), "deger")
            XCTAssertThrowsError(try crypto.open(blob, field: field, id: other), "\(field): başka kayıt")
            for wrong in SealedField.allCases where wrong != field {
                XCTAssertThrowsError(try crypto.open(blob, field: wrong, id: id), "\(field) → \(wrong)")
            }
        }
        // VPN şifresinin mührü (sürüm 1'den beri aynı bağlam) SSH şifresi olarak açılmaz; aynı kimlikle bile.
        let vpn = try crypto.seal(Secret("vpn"), for: id)
        XCTAssertThrowsError(try crypto.open(vpn, field: .sshPassword, id: id))
        XCTAssertEqual(try crypto.open(vpn, field: .vpnPassword, id: id).revealed(), "vpn")
        XCTAssertEqual(VaultCrypto.context(.vpnPassword, id), Data("GateGlance password \(id.uuidString)".utf8))
        XCTAssertEqual(Set(SealedField.allCases.map { VaultCrypto.context($0, id) }).count, SealedField.allCases.count)
    }

    private func passwordlessServer(id: UUID = UUID(), alias: String = "sunucu1") -> SSHServer {
        sampleServer(id: id, alias: alias, mode: .passwordless, hostKeys: [testHostKey()])
    }

    /// Kasada mühürler yer değiştirirse `loginSecret` sırrı açamaz ve başka sırrı vermez.
    func testSwappedSealsInVaultCannotBeOpened() async throws {
        let first = passwordlessServer(alias: "birinci")
        let second = passwordlessServer(alias: "ikinci")
        let profile = sampleProfile()
        try await fixture.service.save(profile, newPassword: Secret(vpnPassword))
        try await fixture.service.saveServer(first, credentials: SSHCredentialChanges(
            password: .set(Secret(serverPassword)), privateKey: .set(Secret(try privateKeyText())), passphrase: .set(Secret(passphrase))
        ))
        try await fixture.service.saveServer(second, credentials: SSHCredentialChanges(password: .set(Secret("ikinci-sifre"))))
        let opened = try await fixture.service.loginSecret(id: first.id)
        XCTAssertEqual(opened.password?.revealed(), serverPassword)
        XCTAssertEqual(opened.passphrase?.revealed(), passphrase)
        let pristine = fixture.vaultBytes

        let swaps: [(String, (inout VaultContents) -> Void, UUID)] = [
            ("iki sunucunun şifresi", { contents in
                let blob = contents.servers[0].sealedPassword
                contents.servers[0].sealedPassword = contents.servers[1].sealedPassword
                contents.servers[1].sealedPassword = blob
            }, first.id),
            ("şifre ↔ özel anahtar", { contents in
                let blob = contents.servers[0].sealedPassword
                contents.servers[0].sealedPassword = contents.servers[0].sealedPrivateKey
                contents.servers[0].sealedPrivateKey = blob
            }, first.id),
            ("anahtar parolası → şifre", { contents in
                contents.servers[0].sealedPassword = contents.servers[0].sealedPassphrase
            }, first.id),
            ("VPN şifresi → sunucu şifresi", { contents in
                contents.servers[1].sealedPassword = contents.profiles[0].sealedPassword
            }, second.id),
        ]
        for (name, swap, id) in swaps {
            try FileSecurity.writeAtomically(pristine, to: paths.vaultFile)
            try fixture.vault.update { contents, _ in swap(&contents) }
            let error = await sshRefusal { _ = try await self.fixture.service.loginSecret(id: id) }
            XCTAssertEqual(error, .vaultUnavailable, name)
        }

        // Sunucunun mührü VPN profiline taşınırsa VPN bağlantısı için de açılmaz.
        try FileSecurity.writeAtomically(pristine, to: paths.vaultFile)
        try fixture.vault.update { contents, _ in contents.profiles[0].sealedPassword = contents.servers[0].sealedPassword }
        XCTAssertThrowsError(try fixture.vault.openPassword(for: profile.id))
    }

    /// Aynı kimliği taşıyan VPN profili ve sunucu bile birbirinin sırrını açamaz.
    func testSameIDForProfileAndServerKeepsSecretsApart() async throws {
        let id = UUID()
        try await fixture.service.save(sampleProfile(id: id), newPassword: Secret(vpnPassword))
        try await fixture.service.saveServer(passwordlessServer(id: id), credentials: SSHCredentialChanges(password: .set(Secret(serverPassword))))
        try fixture.vault.update { contents, _ in contents.servers[0].sealedPassword = contents.profiles[0].sealedPassword }
        let error = await sshRefusal { _ = try await self.fixture.service.loginSecret(id: id) }
        XCTAssertEqual(error, .vaultUnavailable)
        XCTAssertEqual(try fixture.vault.openPassword(for: id)?.revealed(), vpnPassword)
    }

    // MARK: Düz görünmeme

    func testSecretsNeverAppearInVaultFilesOrPlainJSON() async throws {
        let key = try privateKeyText()
        let keyLine = try XCTUnwrap(key.components(separatedBy: "\n").dropFirst().first)
        try await fixture.service.save(sampleProfile(), newPassword: Secret(vpnPassword))
        try await fixture.service.saveServer(passwordlessServer(), credentials: SSHCredentialChanges(
            password: .set(Secret(serverPassword)), privateKey: .set(Secret(key)), passphrase: .set(Secret(passphrase))
        ))
        let plain = try fixture.plainVault()
        for secret in [vpnPassword, serverPassword, passphrase, keyLine] {
            XCTAssertEqual(filesContaining(secret, under: fixture.root.directory), [], "kasa ve günlük dosyaları")
            XCTAssertNil(plain.range(of: Data(secret.utf8)), "çözülmüş kasa JSON'u")
            XCTAssertNil(fixture.vaultBytes.range(of: Data(secret.utf8)))
        }
        XCTAssertNil(fixture.vaultBytes.range(of: Data("sunucu1.example.com".utf8)), "sırsız alanlar da şifreli")
        let entries = try await fixture.service.servers()
        let json = String(decoding: try JSONEncoder().encode(entries), as: UTF8.self)
        for secret in [serverPassword, passphrase, keyLine] { XCTAssertFalse(json.contains(secret)) }
        XCTAssertFalse(String(describing: entries).contains(serverPassword))
    }
}
