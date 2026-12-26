import CryptoKit
import XCTest
@testable import GateGlanceCore
@testable import GateGlanceHelperCore

/// Kullanılamaz bir sağlayıcı (Secure Enclave yokmuş gibi).
private struct BrokenProvider: KeyProvider {
    var kind: KeyKind = .secureEnclave
    func create() throws -> (key: SymmetricKey, record: KeyRecord) { throw KeyError.secureEnclaveFailed }
    func load(_ record: KeyRecord) throws -> SymmetricKey { throw KeyError.secureEnclaveFailed }
}

/// Anahtarı yalnız bellekte tutan, `.secureEnclave` türünde kayıt yazan sağlayıcı (ilk oluşturma sonrası çalışmaz hale getirilir).
private final class ToggleProvider: KeyProvider, @unchecked Sendable {
    let kind = KeyKind.secureEnclave
    var works = true
    func create() throws -> (key: SymmetricKey, record: KeyRecord) {
        guard works else { throw KeyError.secureEnclaveFailed }
        let key = SymmetricKey(size: .bits256)
        let raw = key.withUnsafeBytes { Data($0) }
        return (key, KeyRecord(kind: .secureEnclave, fileKey: raw, wrapped: nil))
    }
    func load(_ record: KeyRecord) throws -> SymmetricKey {
        guard works, let raw = record.fileKey else { throw KeyError.secureEnclaveFailed }
        return SymmetricKey(data: raw)
    }
}

/// Kayıt üretir ama kaydı geri açamaz (Secure Enclave anahtarı üretilip sonra kullanılamıyormuş gibi).
private struct CreateOnlyProvider: KeyProvider {
    let kind = KeyKind.secureEnclave
    func create() throws -> (key: SymmetricKey, record: KeyRecord) {
        let key = SymmetricKey(size: .bits256)
        return (key, KeyRecord(kind: .secureEnclave, fileKey: nil, wrapped: nil))
    }
    func load(_ record: KeyRecord) throws -> SymmetricKey { throw KeyError.secureEnclaveFailed }
}

/// Kaydı açar ama başka bir anahtar verir.
private struct MismatchProvider: KeyProvider {
    let kind = KeyKind.secureEnclave
    func create() throws -> (key: SymmetricKey, record: KeyRecord) {
        (SymmetricKey(size: .bits256), KeyRecord(kind: .secureEnclave, fileKey: Data(count: 32), wrapped: nil))
    }
    func load(_ record: KeyRecord) throws -> SymmetricKey { SymmetricKey(data: record.fileKey ?? Data(count: 32)) }
}

final class KeyManagerTests: XCTestCase {
    var root: TestRoot!

    override func setUpWithError() throws { root = try TestRoot() }
    override func tearDown() { root?.cleanup() }

    private func manager(_ providers: [KeyProvider]) -> KeyManager {
        KeyManager(file: root.paths.keyFile, providers: providers)
    }

    func testFileKeyRoundTripAndPermissions() throws {
        let manager = manager([FileKeyProvider()])
        XCTAssertFalse(manager.exists)
        let created = try manager.loadOrCreateKey()
        XCTAssertTrue(manager.exists)
        var info = stat()
        XCTAssertEqual(stat(root.paths.keyFile.path, &info), 0)
        XCTAssertEqual(info.st_mode & 0o777, 0o600)
        let before = try Data(contentsOf: root.paths.keyFile)

        // İkinci çağrı aynı anahtarı verir ve dosyayı yeniden yazmaz.
        let again = try manager.loadOrCreateKey()
        XCTAssertEqual(created.withUnsafeBytes { Data($0) }, again.withUnsafeBytes { Data($0) })
        XCTAssertEqual(try Data(contentsOf: root.paths.keyFile), before)
    }

    func testFirstCreationFallsBackToFileAndRecordsIt() throws {
        let first = manager([BrokenProvider(), FileKeyProvider()])
        _ = try first.loadOrCreateKey()
        let record = try JSONDecoder().decode(KeyRecord.self, from: Data(contentsOf: root.paths.keyFile))
        XCTAssertEqual(record.kind, .file)
        // Sonra Secure Enclave "düzelse" bile kayıtlı tür dosyadır.
        XCTAssertNoThrow(try manager([ToggleProvider(), FileKeyProvider()]).loadKey())
    }

    func testLaterFailureOfRecordedProviderDoesNotFallBackSilently() throws {
        let toggle = ToggleProvider()
        let key = try manager([toggle, FileKeyProvider()]).loadOrCreateKey()
        XCTAssertEqual(try manager([toggle, FileKeyProvider()]).loadKey().withUnsafeBytes { Data($0) }, key.withUnsafeBytes { Data($0) })

        toggle.works = false
        let before = try Data(contentsOf: root.paths.keyFile)
        XCTAssertThrowsError(try manager([toggle, FileKeyProvider()]).loadOrCreateKey()) {
            XCTAssertEqual($0 as? KeyError, .secureEnclaveFailed)
        }
        XCTAssertEqual(try Data(contentsOf: root.paths.keyFile), before, "anahtar dosyası değişmemeli")
    }

    /// Yeni kayıt yazılmadan önce geri açılıp karşılaştırılır: açılamayan ya da başka anahtar veren kayıt yazılmaz,
    /// sıradaki sağlayıcıya (dosya) düşülür. Yazılsaydı kasa kalıcı olarak kilitlenirdi (seçim sonradan değişmez).
    func testRecordThatCannotBeReopenedIsNeverWritten() throws {
        for (name, broken) in [("açılamıyor", CreateOnlyProvider() as KeyProvider), ("başka anahtar", MismatchProvider())] {
            unlink(root.paths.keyFile.path)
            let key = try manager([broken, FileKeyProvider()]).loadOrCreateKey()
            let record = try JSONDecoder().decode(KeyRecord.self, from: Data(contentsOf: root.paths.keyFile))
            XCTAssertEqual(record.kind, .file, name)
            let reopened = try manager([broken, FileKeyProvider()]).loadKey()
            XCTAssertEqual(reopened.withUnsafeBytes { Data($0) }, key.withUnsafeBytes { Data($0) }, name)
        }
    }

    func testNoRecordIsWrittenWhenEveryProviderFailsTheCheck() throws {
        XCTAssertThrowsError(try manager([CreateOnlyProvider(), MismatchProvider()]).loadOrCreateKey())
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.paths.keyFile.path), "doğrulanamayan anahtar yazılmamalı")
    }

    func testRecordedKindWithoutMatchingProviderFails() throws {
        _ = try manager([ToggleProvider()]).loadOrCreateKey()
        XCTAssertThrowsError(try manager([FileKeyProvider()]).loadKey()) {
            XCTAssertEqual($0 as? KeyError, .providerUnavailable(.secureEnclave))
        }
    }

    func testCorruptKeyFileIsNotRegenerated() throws {
        _ = try manager([FileKeyProvider()]).loadOrCreateKey()
        try Data("bozuk".utf8).write(to: root.paths.keyFile)
        chmod(root.paths.keyFile.path, 0o600)
        XCTAssertThrowsError(try manager([FileKeyProvider()]).loadOrCreateKey()) { XCTAssertEqual($0 as? KeyError, .corrupt) }
        XCTAssertEqual(try Data(contentsOf: root.paths.keyFile), Data("bozuk".utf8))
    }

    func testLooseKeyFilePermissionsAreRefused() throws {
        _ = try manager([FileKeyProvider()]).loadOrCreateKey()
        chmod(root.paths.keyFile.path, 0o644)
        XCTAssertThrowsError(try manager([FileKeyProvider()]).loadKey())
    }

    /// Gerçek Secure Enclave bu ortamda yoksa ya da izin vermiyorsa atlanır.
    func testSecureEnclaveRoundTripIfAvailable() throws {
        guard SecureEnclave.isAvailable else { throw XCTSkip("Secure Enclave yok") }
        let provider = SecureEnclaveKeyProvider()
        let created: (key: SymmetricKey, record: KeyRecord)
        do { created = try provider.create() } catch { throw XCTSkip("Secure Enclave anahtarı üretilemedi: \(error)") }
        let loaded = try provider.load(created.record)
        XCTAssertEqual(created.key.withUnsafeBytes { Data($0) }, loaded.withUnsafeBytes { Data($0) })
        let encoded = try JSONEncoder().encode(created.record)
        XCTAssertNil(encoded.range(of: created.key.withUnsafeBytes { Data($0) }), "kayıt ham anahtarı taşımamalı")
    }
}

final class VaultTests: XCTestCase {
    var root: TestRoot!
    private let password = "vault-gizli-3141"

    override func setUpWithError() throws { root = try TestRoot() }
    override func tearDown() { root?.cleanup() }

    private func store(_ providers: [KeyProvider] = [FileKeyProvider()]) -> VaultStore {
        VaultStore(paths: root.paths, keys: KeyManager(file: root.paths.keyFile, providers: providers))
    }

    func testKeyKindReflectsRecordedProvider() throws {
        let vault = store()
        XCTAssertEqual(try vault.keyKind(), .notCreated)
        try put(vault, sampleProfile())
        XCTAssertEqual(try vault.keyKind(), .file)

        // Kayıt Secure Enclave diyorsa sağlayıcı olmasa da tür okunur (anahtar açılmaz, sessizce değişmez).
        let record = KeyRecord(kind: .secureEnclave, fileKey: nil, wrapped: nil)
        try FileSecurity.writeAtomically(try JSONEncoder().encode(record), to: root.paths.keyFile)
        XCTAssertEqual(try vault.keyKind(), .secureEnclave)
        XCTAssertThrowsError(try vault.read(), "Secure Enclave kaydı dosya sağlayıcıyla açılmamalı (sessiz geri dönüş yok)")

        try FileSecurity.writeAtomically(Data("bozuk".utf8), to: root.paths.keyFile)
        XCTAssertThrowsError(try vault.keyKind())
    }

    private func put(_ vault: VaultStore, _ profile: VPNProfile, password: String? = nil) throws {
        try vault.update { contents, crypto in
            contents.profiles.append(StoredProfile(profile: profile, sealedPassword: try crypto.seal(Secret(password ?? self.password), for: profile.id)))
        }
    }

    private var vaultBytes: Data { (try? Data(contentsOf: root.paths.vaultFile)) ?? Data() }

    func testRoundTripAndPermissions() throws {
        let profile = sampleProfile()
        try put(store(), profile)

        var info = stat()
        XCTAssertEqual(stat(root.paths.vaultFile.path, &info), 0)
        XCTAssertEqual(info.st_mode & 0o777, 0o600)

        let reopened = store()
        let stored = try reopened.storedProfiles()
        XCTAssertEqual(stored.map(\.profile), [profile])
        XCTAssertEqual(try reopened.openPassword(for: profile.id)?.revealed(), password)
    }

    func testFileIsEncrypted() throws {
        try put(store(), sampleProfile())
        let bytes = vaultBytes
        XCTAssertNil(bytes.range(of: Data(password.utf8)))
        XCTAssertNil(bytes.range(of: Data("vpn.example.com".utf8)))
        XCTAssertNil(bytes.range(of: Data("deneme".utf8)))
        XCTAssertEqual(bytes.prefix(4), Data("GGV1".utf8))
    }

    func testEmptyVaultReadsWithoutCreatingFilesOrKey() throws {
        let vault = store()
        XCTAssertEqual(try vault.storedProfiles(), [])
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.paths.vaultFile.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.paths.keyFile.path), "okuma anahtar üretmemeli")
    }

    func testWrongKeyFailsAndNeverOverwrites() throws {
        try put(store(), sampleProfile())
        let before = vaultBytes
        // Aynı kasa, başka bir anahtarla.
        let other = KeyManager(file: root.directory.appendingPathComponent("other.key"), providers: [FileKeyProvider()])
        _ = try other.loadOrCreateKey()
        let wrong = VaultStore(paths: root.paths, keys: other)
        XCTAssertThrowsError(try wrong.storedProfiles()) { XCTAssertEqual($0 as? VaultError, .cannotOpen) }
        XCTAssertThrowsError(try wrong.update { contents, _ in contents.profiles.removeAll() })
        XCTAssertEqual(vaultBytes, before, "kasa değişmemeli")
    }

    func testCorruptFilesAreNeverReplacedWithEmptyVault() throws {
        try put(store(), sampleProfile())
        let good = vaultBytes
        let variants: [(String, Data)] = [
            ("rastgele", Data((0..<200).map { UInt8($0 % 251) })),
            ("sihirli bayt var, gövde bozuk", Data("GGV1".utf8) + Data(repeating: 7, count: 100)),
            ("yarım yazılmış", good.prefix(good.count / 2)),
            ("tek bayt değişmiş", { var copy = good; copy[copy.count - 5] ^= 0xFF; return copy }()),
            ("çok kısa", Data("GG".utf8)),
        ]
        for (name, bytes) in variants {
            try bytes.write(to: root.paths.vaultFile)
            chmod(root.paths.vaultFile.path, 0o600)
            let vault = store()
            XCTAssertThrowsError(try vault.storedProfiles(), name)
            XCTAssertThrowsError(try vault.update { contents, _ in contents.profiles.append(StoredProfile(profile: sampleProfile(), sealedPassword: nil)) }, name)
            XCTAssertEqual(vaultBytes, bytes, "\(name): kasa dosyasının üzerine yazılmamalı")
        }
    }

    func testLeftoverTempFileDoesNotAffectVault() throws {
        let profile = sampleProfile()
        try put(store(), profile)
        // Yarım kalmış bir yazmanın artığı.
        let leftover = root.paths.supportDir.appendingPathComponent(".vault.bin.tmp.DEAD")
        try Data("yarım".utf8).write(to: leftover)
        XCTAssertEqual(try store().storedProfiles().map(\.profile), [profile])
        try put(store(), sampleProfile())
        XCTAssertEqual(try store().storedProfiles().count, 2)
    }

    func testLoosePermissionsAreRefused() throws {
        try put(store(), sampleProfile())
        let before = vaultBytes
        chmod(root.paths.vaultFile.path, 0o644)
        XCTAssertThrowsError(try store().storedProfiles()) { XCTAssertEqual($0 as? VaultError, .insecurePermissions) }
        XCTAssertThrowsError(try store().update { _, _ in })
        XCTAssertEqual(vaultBytes, before)
    }

    func testMissingKeyDoesNotCreateNewKeyForExistingVault() throws {
        try put(store(), sampleProfile())
        try FileManager.default.removeItem(at: root.paths.keyFile)
        let before = vaultBytes
        XCTAssertThrowsError(try store().storedProfiles()) { XCTAssertEqual($0 as? VaultError, .keyMissing) }
        XCTAssertThrowsError(try store().update { _, _ in }) { XCTAssertEqual($0 as? VaultError, .keyMissing) }
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.paths.keyFile.path), "yeni anahtar üretilmemeli")
        XCTAssertEqual(vaultBytes, before)
    }

    func testNewerVersionIsRefused() throws {
        try put(store(), sampleProfile())
        let key = try KeyManager(file: root.paths.keyFile, providers: [FileKeyProvider()]).loadKey()
        var contents = VaultContents()
        contents.version = 99
        let plain = try JSONEncoder().encode(contents)
        let sealed = try AES.GCM.seal(plain, using: key, authenticating: Data("GateGlance vault v1".utf8))
        let blob = Data("GGV1".utf8) + sealed.combined!
        try blob.write(to: root.paths.vaultFile)
        chmod(root.paths.vaultFile.path, 0o600)
        XCTAssertThrowsError(try store().storedProfiles()) { XCTAssertEqual($0 as? VaultError, .newerVersion) }
        XCTAssertThrowsError(try store().update { _, _ in })
        XCTAssertEqual(vaultBytes, blob)
    }

    func testSealedPasswordIsBoundToProfile() throws {
        let first = sampleProfile()
        let second = sampleProfile()
        let vault = store()
        try put(vault, first, password: "birinci-sifre")
        try put(vault, second, password: "ikinci-sifre")
        // Mühürleri yer değiştir: açılamamalı.
        try vault.update { contents, _ in
            let blob0 = contents.profiles[0].sealedPassword
            contents.profiles[0].sealedPassword = contents.profiles[1].sealedPassword
            contents.profiles[1].sealedPassword = blob0
        }
        XCTAssertThrowsError(try vault.openPassword(for: first.id))
        XCTAssertThrowsError(try vault.openPassword(for: second.id))
    }

    func testPasswordNeverAppearsInPlainJSON() throws {
        let vault = store()
        try put(vault, sampleProfile())
        // Anahtarla çözülmüş düz içerik de şifreyi taşımamalı (yalnız mühürlü blob).
        let key = try KeyManager(file: root.paths.keyFile, providers: [FileKeyProvider()]).loadKey()
        let blob = vaultBytes.dropFirst(4)
        let plain = try AES.GCM.open(try AES.GCM.SealedBox(combined: blob), using: key, authenticating: Data("GateGlance vault v1".utf8))
        XCTAssertNil(plain.range(of: Data(password.utf8)))
        XCTAssertNil(plain.range(of: Data(password.utf8.reversed())))
    }
}
