import Darwin
import Foundation
import XCTest
@testable import GateGlanceCore
@testable import GateGlanceSSH

/// İçe aktar → kaydet → dene → Kur → `ssh ad` ile giriş; geçici HOME'da, gerçek `sshd` (anahtar yolu) ve sahte `ssh`
/// (şifre yolu; şifreyi doğrulayan gerçek bir sshd root olmadan kurulamaz) ile. Arayüz katmanı burada yoktur.
final class SSHImportFlowTests: XCTestCase {
    private var context: SSHTestContext!
    private var ssh: String { context.home.path + "/.ssh" }

    override func setUpWithError() throws {
        try TestSSHD.shared.require()
    }

    override func tearDown() async throws {
        await context?.cleanup()
    }

    private func write(_ text: String, _ name: String, mode: mode_t = 0o600) throws {
        try text.write(toFile: ssh + "/" + name, atomically: true, encoding: .utf8)
        chmod(ssh + "/" + name, mode)
    }

    private func importer() -> SSHHomeImporter {
        SSHHomeImporter(home: context.home.path, workDirectory: context.configuration.layout.base.path, confineToHome: true)
    }

    func testKeyFlowImportSaveTryInstallAndLogin() async throws {
        let sshd = TestSSHD.shared
        context = try SSHTestContext()
        try await context.manager.start()
        try write("Host dev\n  HostName 127.0.0.1\n  Port \(sshd.port)\n  User \(context.currentUser)\n  IdentityFile \(ssh)/id_dev\n", "config")
        try write("[127.0.0.1]:\(sshd.port) \(sshd.hostKeyLine)\n", "known_hosts")
        try (String(data: sshd.userKey, encoding: .utf8) ?? "").write(toFile: ssh + "/id_dev", atomically: true, encoding: .utf8)
        chmod(ssh + "/id_dev", 0o600)

        // 1) Listele ve parmak izini known_hosts ile karşılaştır.
        let importer = importer()
        let listing = await importer.listCandidates()
        let candidate = try XCTUnwrap(listing.candidates.first)
        XCTAssertEqual(candidate.name, "dev")
        XCTAssertEqual(candidate.identityFile, ssh + "/id_dev")
        let state = SSHImportKeyState(try await importer.inspectHostKeys(candidate))
        let keys = try XCTUnwrap(state.savableKeys, "known_hosts'taki anahtar aynı: onay gerekmez")

        // 2) Ekle: anahtar yalnız burada okunur ve kasaya (taklit hizmet) gider.
        let data = try importer.readKey(path: try XCTUnwrap(candidate.identityFile))
        XCTAssertEqual(SSHKeyFile.check(data), .ok)
        XCTAssertFalse(SSHKeyFile.isPassphraseProtected(data))
        let alias = SSHImportAlias.suggest(for: candidate.name, taken: [])
        XCTAssertEqual(alias, "gg-dev")
        let server = SSHServer(
            alias: alias, host: candidate.host, port: candidate.port, username: candidate.user, mode: .passwordless,
            hostKeys: SSHHostKeyComparison.lines(from: keys)
        )
        context.service.add(server, privateKey: data)
        await context.syncEntries()

        // 3) Dene: ana bağlantı açılır, sunucuda komut çalıştırılmaz.
        let opened = await context.manager.open(id: server.id)
        XCTAssertEqual(SSHTryResult(state: opened).text, "Çalışıyor")

        // 4) Kur ve terminalden gir.
        let connectorBefore = await context.manager.connectorStatus()
        XCTAssertEqual(connectorBefore, .notInstalled)
        try await context.manager.installConnector()
        let connectorAfter = await context.manager.connectorStatus()
        XCTAssertEqual(connectorAfter, .installed)
        let login = context.ssh(["-o", "BatchMode=yes", "gg-dev", "echo tamam"])
        XCTAssertEqual(login.status, 0, login.output)
        XCTAssertTrue(login.output.contains("tamam"))
        // Kullanıcının kendi ayarı ve adı bozulmadı.
        let config = try String(contentsOfFile: ssh + "/config", encoding: .utf8)
        XCTAssertTrue(config.hasSuffix("IdentityFile \(ssh)/id_dev\n"))
        XCTAssertTrue(config.contains("Host dev\n"))
    }

    /// Kabul denemesi: boş HOME (`~/.ssh` yok), yalnız "adres, kullanıcı, özel anahtar" metni → ayrıştır → parmak izi
    /// onayı → kaydet → dene → Kur (klasör ve dosya oluşur) → gerçek `ssh <ad>` → Kaldır (ilk hâle dönülür).
    func testEmptyHomePasteKeyFlowEndToEnd() async throws {
        let sshd = TestSSHD.shared
        context = try SSHTestContext()
        try FileManager.default.removeItem(atPath: ssh)
        try await context.manager.start()

        let pem = String(data: sshd.userKey, encoding: .utf8) ?? ""
        let text = "IP: 127.0.0.1\nKullanıcı: \(context.currentUser)\n\(pem)"
        let form = SSHPaste.form(from: ConnectionPasteParser.server(from: text), taken: [])
        XCTAssertEqual(form.host, "127.0.0.1")
        XCTAssertEqual(form.username, context.currentUser)
        let pastedKey = try XCTUnwrap(form.privateKey, "anahtar metinden alındı")
        XCTAssertTrue(form.missing.isEmpty, "\(form.missing)")

        // Parmak izi: metinde yok, known_hosts yok: kullanıcıya sorulur (tek onay).
        let scanned = try await SSHHostKeyScanner.scan(host: "127.0.0.1", port: sshd.port)
        XCTAssertEqual(SSHPaste.firstConnect(scanned: scanned, pasted: form.fingerprints), .needsApproval)

        let data = Data(pastedKey.utf8)
        XCTAssertEqual(SSHKeyFile.check(data), .ok)
        let server = SSHServer(
            alias: form.alias, host: form.host, port: sshd.port, username: form.username, mode: .passwordless,
            hostKeys: SSHHostKeyComparison.lines(from: scanned)
        )
        context.service.add(server, privateKey: data)
        await context.syncEntries()
        let opened = await context.manager.open(id: server.id)
        XCTAssertEqual(SSHTryResult(state: opened).text, "Çalışıyor")

        XCTAssertFalse(FileManager.default.fileExists(atPath: ssh), "Kur'a kadar ~/.ssh yok")
        try await context.manager.installConnector()
        var info = stat()
        XCTAssertEqual(stat(ssh, &info), 0)
        XCTAssertEqual(info.st_mode & 0o777, 0o700)
        XCTAssertEqual(stat(ssh + "/config", &info), 0)
        XCTAssertEqual(info.st_mode & 0o777, 0o600)
        let login = context.ssh(["-o", "BatchMode=yes", form.alias, "echo tamam"])
        XCTAssertEqual(login.status, 0, login.output)
        XCTAssertTrue(login.output.contains("tamam"))

        try await context.manager.removeConnector()
        XCTAssertFalse(FileManager.default.fileExists(atPath: ssh), "Kaldır ilk hâle döndürür")
    }

    func testChangedKnownHostsKeyCannotBeSaved() async throws {
        let sshd = TestSSHD.shared
        context = try SSHTestContext()
        try await context.manager.start()
        try write("Host dev\n  HostName 127.0.0.1\n  Port \(sshd.port)\n  User \(context.currentUser)\n", "config")
        try write("[127.0.0.1]:\(sshd.port) \(sshd.otherHostKeyLine)\n", "known_hosts")
        let listing = await importer().listCandidates()
        let candidate = try XCTUnwrap(listing.candidates.first)
        let inspection = try await importer().inspectHostKeys(candidate)
        let state = SSHImportKeyState(inspection)
        guard case .mismatch = state else { return XCTFail("\(state)") }
        XCTAssertNil(state.savableKeys, "uyuşmayan anahtar kaydedilemez")
    }

    func testPasswordFlowWithFakeSSHOpensMaster() async throws {
        let sshd = TestSSHD.shared
        let fakeDirectory = try makeShortTempDirectory("ggfakeimp")
        addTeardownBlock { try? FileManager.default.removeItem(at: fakeDirectory) }
        let fake = try FakeSSH.install(in: fakeDirectory, expectedPassword: "gizli-sifre")
        context = try SSHTestContext(sshPath: fake, openTimeout: 8)
        try await context.manager.start()
        // Yapıştırılan "IP, kullanıcı, şifre" metni (etiketli) → form → kayıt.
        let form = SSHPaste.form(from: ConnectionPasteParser.server(from: "IP: 127.0.0.1\nKullanıcı: \(context.currentUser)\nŞifre: gizli-sifre"), taken: [])
        XCTAssertTrue(form.missing.isEmpty)
        let scanned = try await SSHHostKeyScanner.scan(host: "127.0.0.1", port: sshd.port)
        XCTAssertEqual(SSHPaste.firstConnect(scanned: scanned, pasted: form.fingerprints), .needsApproval)
        let server = SSHServer(
            alias: form.alias, host: form.host, port: sshd.port, username: form.username, mode: .passwordless,
            hostKeys: SSHHostKeyComparison.lines(from: scanned)
        )
        context.service.add(server, password: form.password)
        await context.syncEntries()
        let opened = await context.manager.open(id: server.id)
        XCTAssertEqual(SSHTryResult(state: opened).text, "Çalışıyor")
        // Yanlış şifre: nedeni söyler.
        try FakeSSH.setExpected("baska", in: fakeDirectory)
        await context.manager.close(id: server.id)
        let refused = await context.manager.open(id: server.id)
        XCTAssertEqual(SSHTryResult(state: refused), .failed(SSHSessionFailure.wrongCredentials.message))
    }

    func testPromptServerOnlyChecksReachabilityAndKey() async throws {
        let sshd = TestSSHD.shared
        let scanned = try await SSHHostKeyScanner.scan(host: "127.0.0.1", port: sshd.port)
        XCTAssertEqual(SSHTryResult(scan: .success(scanned), stored: [sshd.hostKeyLine]).text, "Ulaşılıyor; şifre terminalde sorulacak")
        XCTAssertFalse(SSHTryResult(scan: .success(scanned), stored: [sshd.otherHostKeyLine]).isSuccess)
        do {
            _ = try await SSHHostKeyScanner.scan(host: "127.0.0.1", port: SSHTestPorts.closedPort())
            XCTFail("kapalı port")
        } catch {
            XCTAssertFalse(SSHTryResult(scan: .failure(error), stored: []).isSuccess)
        }
    }

    func testOpenRefusesPromptModeAndUnknownServer() async throws {
        context = try SSHTestContext()
        try await context.manager.start()
        let prompt = context.service.add(SSHServer(alias: "sifreli", host: "127.0.0.1", port: 22, username: "x"))
        await context.syncEntries()
        let refused = await context.manager.open(id: prompt.id)
        XCTAssertFalse(SSHTryResult(state: refused).isSuccess)
        let unknown = await context.manager.open(id: UUID())
        XCTAssertFalse(SSHTryResult(state: unknown).isSuccess)
    }
}

enum SSHTestPorts {
    /// Dinleyen olmayan bir port: soket açılıp hemen kapatılır.
    static func closedPort() -> Int { TestSSHD.freePort() }
}
