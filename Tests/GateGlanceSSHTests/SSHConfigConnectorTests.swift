import Darwin
import Foundation
import XCTest
@testable import GateGlanceCore
@testable import GateGlanceSSH

/// `~/.ssh/config` bağlayıcısı yalnız geçici klasörde denenir; gerçek `~/.ssh` okunmaz ve yazılmaz.
final class SSHConfigConnectorTests: XCTestCase {
    private var directory: URL!
    private var sshDirectory: URL!
    private var config: URL!
    private let userConfig = "# kullanıcının ayarı\nHost eski\n  HostName 192.0.2.10\n  User ben\n"

    override func setUpWithError() throws {
        directory = try makeShortTempDirectory("ggcon")
        sshDirectory = directory.appendingPathComponent(".ssh")
        config = sshDirectory.appendingPathComponent("config")
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    /// `environment` verilmezse denetime yalnız geçici ev klasörü geçer (gerçek HOME kullanılmaz).
    private func connector(app: String = "/Applications/Gate Glance.app/Contents/MacOS/gg-ssh", ssh: String = "/usr/bin/ssh",
                           environment: [String: String]? = nil) -> SSHConfigConnector {
        SSHConfigConnector(configPath: config.path, ggSSHPath: app, runDirectory: directory.path + "/b/run", sshPath: ssh,
                           environment: environment ?? ["HOME": directory.path])
    }

    /// Sahte `ssh` (sh betiği): `-V`'ye verilen sürümü yazar; diğer çağrıları gerçek ssh'a geçirir, istenirse işaret
    /// satırını süzer (Include'u okumayan ssh benzetimi).
    private func fakeSSH(version: String, versionExit: Int = 0, hideInclude: Bool = false) throws -> String {
        let path = directory.appendingPathComponent("ssh-\(UUID().uuidString.prefix(6))").path
        let script = """
        #!/bin/sh
        if [ "$1" = "-V" ]; then echo '\(version)' >&2; exit \(versionExit); fi
        \(hideInclude ? "/usr/bin/ssh \"$@\" | grep -v '^hostname gg-isaret'" : "exec /usr/bin/ssh \"$@\"")
        """
        try script.write(toFile: path, atomically: true, encoding: .utf8)
        chmod(path, 0o700)
        return path
    }

    private func makeSSHDirectory() throws {
        try FileManager.default.createDirectory(at: sshDirectory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    }

    private func mode(_ path: String) -> mode_t { (PrivateFiles.lstatInfo(path)?.st_mode ?? 0) & 0o7777 }

    private func backups() -> [String] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: sshDirectory.path)) ?? []
        return names.filter { $0.contains(".gateglance-yedek-") }.map { sshDirectory.path + "/" + $0 }
    }

    func testInstallCreatesMissingFileAndRemoveDeletesIt() throws {
        let connector = connector()
        XCTAssertEqual(connector.status(), .notInstalled)
        XCTAssertNil(try connector.install(), "dosya yokken yedek alınmaz")
        XCTAssertEqual(connector.status(), .installed)
        XCTAssertEqual(mode(config.path), 0o600)
        XCTAssertEqual(mode(sshDirectory.path), 0o700)
        XCTAssertEqual(try String(contentsOf: config, encoding: .utf8), try connector.expectedBlock())
        try connector.remove()
        XCTAssertFalse(FileManager.default.fileExists(atPath: config.path), "kurmanın oluşturduğu dosya geri silinir")
        XCTAssertEqual(connector.status(), .notInstalled)
    }

    func testMissingSSHDirectoryIsCreatedAndRemovedAgain() throws {
        XCTAssertFalse(FileManager.default.fileExists(atPath: sshDirectory.path))
        let connector = connector()
        try connector.install()
        XCTAssertEqual(mode(sshDirectory.path), 0o700)
        XCTAssertEqual(mode(config.path), 0o600)
        XCTAssertNil(try connector.remove(), "yedeklenecek kullanıcı içeriği yok")
        XCTAssertFalse(FileManager.default.fileExists(atPath: sshDirectory.path), "bizim yarattığımız boş klasör de silinir: eski hâl")
        XCTAssertTrue(backups().isEmpty)
    }

    func testExistingSSHDirectoryIsKeptWhenWeDidNotCreateIt() throws {
        try makeSSHDirectory()
        let connector = connector()
        try connector.install()
        try connector.remove()
        XCTAssertTrue(FileManager.default.fileExists(atPath: sshDirectory.path), "klasör bizim değildi")
        XCTAssertFalse(FileManager.default.fileExists(atPath: config.path))
    }

    func testCreatedSSHDirectoryStaysWhenItHasOtherFiles() throws {
        let connector = connector()
        try connector.install()
        try "k".write(to: sshDirectory.appendingPathComponent("id_x"), atomically: true, encoding: .utf8)
        try connector.remove()
        XCTAssertTrue(FileManager.default.fileExists(atPath: sshDirectory.appendingPathComponent("id_x").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: config.path))
    }

    func testCreatedConfigWithUserEditsIsKeptOnRemove() throws {
        let connector = connector()
        try connector.install()
        let installed = try String(contentsOf: config, encoding: .utf8)
        try (installed + userConfig).write(to: config, atomically: true, encoding: .utf8)
        try connector.remove()
        XCTAssertEqual(try String(contentsOf: config, encoding: .utf8), userConfig)
        XCTAssertTrue(FileManager.default.fileExists(atPath: sshDirectory.path))
    }

    func testInstallPrependsKeepsModeAndBackupThenRemoveRestoresBytes() throws {
        try makeSSHDirectory()
        let original = Data((userConfig + "Host *\n  ServerAliveInterval 30").utf8)  // son satırda satır sonu yok
        try original.write(to: config)
        chmod(config.path, 0o644)
        let connector = connector()
        let backup = try XCTUnwrap(try connector.install())
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: backup)), original)
        XCTAssertEqual(mode(backup), 0o600)
        XCTAssertEqual(mode(config.path), 0o644, "izin korunur")
        let installed = try Data(contentsOf: config)
        XCTAssertTrue(installed.starts(with: Data(try connector.expectedBlock().utf8)), "blok dosyanın başında")
        XCTAssertEqual(installed.suffix(original.count), original)
        XCTAssertEqual(connector.status(), .installed)

        // İki kez kurma: tek blok, yeni yedek yok.
        XCTAssertNil(try connector.install())
        XCTAssertEqual(try Data(contentsOf: config), installed)
        XCTAssertEqual(backups().count, 1)

        try connector.remove()
        XCTAssertEqual(try Data(contentsOf: config), original, "dosya eski baytlarına döner")
        XCTAssertEqual(mode(config.path), 0o644)
        XCTAssertEqual(connector.status(), .notInstalled)
    }

    func testRemoveKeepsUserEditsMadeAfterInstall() throws {
        try makeSSHDirectory()
        try userConfig.write(to: config, atomically: true, encoding: .utf8)
        let connector = connector()
        try connector.install()
        let handle = try FileHandle(forWritingTo: config)
        handle.seekToEndOfFile()
        handle.write(Data("Host yeni\n  User o\n".utf8))
        try handle.close()
        try connector.remove()
        XCTAssertEqual(try String(contentsOf: config, encoding: .utf8), userConfig + "Host yeni\n  User o\n")
    }

    func testSymlinkTargetIsUpdatedAndLinkKept() throws {
        try makeSSHDirectory()
        let target = directory.appendingPathComponent("dotfiles/ssh_config")
        try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        try userConfig.write(to: target, atomically: true, encoding: .utf8)
        try FileManager.default.createSymbolicLink(atPath: config.path, withDestinationPath: target.path)
        let connector = connector()
        try connector.install()
        XCTAssertEqual(PrivateFiles.lstatInfo(config.path).map { $0.st_mode & S_IFMT }, S_IFLNK, "bağ yerinde kalır")
        XCTAssertTrue(try String(contentsOf: target, encoding: .utf8).hasPrefix(SSHConfigBuilder.blockBegin))
        XCTAssertEqual(connector.status(), .installed)
        try connector.remove()
        XCTAssertEqual(try String(contentsOf: target, encoding: .utf8), userConfig)
        XCTAssertEqual(PrivateFiles.lstatInfo(config.path).map { $0.st_mode & S_IFMT }, S_IFLNK)
    }

    func testDamagedBlockIsNeverTouched() throws {
        try makeSSHDirectory()
        let connector = connector()
        let block = try connector.expectedBlock()
        let edited = block.replacingOccurrences(of: "Match all", with: "Match all\n  User x") + userConfig
        let moved = userConfig + block
        let duplicated = block + block + userConfig
        let halfMarker = SSHConfigBuilder.blockBegin + "\n" + userConfig
        for (name, text) in [("düzenlenmiş", edited), ("tekrarlı", duplicated), ("yarım", halfMarker)] {
            try text.write(to: config, atomically: true, encoding: .utf8)
            let before = try Data(contentsOf: config)
            XCTAssertEqual(connector.status(), .damaged, name)
            XCTAssertThrowsError(try connector.install(), name) { XCTAssertEqual($0 as? SSHConnectorError, .damaged) }
            XCTAssertThrowsError(try connector.remove(), name) { XCTAssertEqual($0 as? SSHConnectorError, .damaged) }
            XCTAssertEqual(try Data(contentsOf: config), before, name)
        }
        // Başta olmayan ama sağlam blok: kurulu sayılmaz, ayrı iletiyle; kurma dokunmaz; kaldırma yalnız kendi baytlarını siler.
        try moved.write(to: config, atomically: true, encoding: .utf8)
        XCTAssertEqual(connector.status(), .notAtStart)
        XCTAssertThrowsError(try connector.install()) { XCTAssertEqual($0 as? SSHConnectorError, .notAtStart) }
        XCTAssertEqual(try String(contentsOf: config, encoding: .utf8), moved)
        XCTAssertTrue(SSHConnectorError.notAtStart.message.contains("Kaldır ile silip yeniden kurun"))
        try connector.remove()
        XCTAssertEqual(try String(contentsOf: config, encoding: .utf8), userConfig)
        XCTAssertTrue(backups().count >= 1)
    }

    func testOldApplicationPathIsReportedAndReplacedInPlace() throws {
        try makeSSHDirectory()
        let old = connector(app: "/Users/ad/Downloads/GateGlance.app/Contents/MacOS/gg-ssh")
        try userConfig.write(to: config, atomically: true, encoding: .utf8)
        try old.install()
        let current = connector()
        XCTAssertEqual(current.status(), .damaged, "uygulama yolu eski")
        try current.install()
        XCTAssertEqual(current.status(), .installed)
        XCTAssertEqual(try String(contentsOf: config, encoding: .utf8), try current.expectedBlock() + userConfig)
    }

    func testBrokenResultIsNotWritten() throws {
        try makeSSHDirectory()
        let broken = userConfig + "BuAyarYok evet\n"
        try broken.write(to: config, atomically: true, encoding: .utf8)
        let connector = connector()
        XCTAssertThrowsError(try connector.install()) { XCTAssertEqual($0 as? SSHConnectorError, .validationFailed) }
        XCTAssertEqual(try String(contentsOf: config, encoding: .utf8), broken)
        XCTAssertTrue(backups().isEmpty, "denetimden geçmeyen yazma için yedek de alınmaz")
        XCTAssertFalse((try FileManager.default.contentsOfDirectory(atPath: sshDirectory.path)).contains { $0.hasPrefix(".gateglance-denetim") })
    }

    func testInvalidApplicationPathIsRefused() throws {
        for path in ["/a'b/gg-ssh", "/a\"b/gg-ssh", "/a$b/gg-ssh", "gg-ssh", "/a\nb/gg-ssh"] {
            XCTAssertThrowsError(try connector(app: path).install(), path) { XCTAssertEqual($0 as? SSHConnectorError, .invalidPath) }
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: config.path))
    }

    func testUnreadableWhenConfigIsNotAFile() throws {
        try FileManager.default.createDirectory(at: config, withIntermediateDirectories: true)
        XCTAssertEqual(connector().status(), .unreadable)
        XCTAssertThrowsError(try connector().install()) { XCTAssertEqual($0 as? SSHConnectorError, .unreadable) }
    }

    // MARK: CRLF

    func testCRLFBlockIsRecognisedAndRemovedExactly() throws {
        try makeSSHDirectory()
        let connector = connector()
        let crlfUser = userConfig.replacingOccurrences(of: "\n", with: "\r\n")
        let crlfBlock = try connector.expectedBlock().replacingOccurrences(of: "\n", with: "\r\n")
        try Data((crlfBlock + crlfUser).utf8).write(to: config)
        let before = try Data(contentsOf: config)
        XCTAssertEqual(connector.status(), .installed)
        XCTAssertNil(try connector.install(), "kurulu: dokunulmaz, yedek alınmaz")
        XCTAssertEqual(try Data(contentsOf: config), before)
        XCTAssertTrue(backups().isEmpty)
        try connector.remove()
        XCTAssertEqual(try Data(contentsOf: config), Data(crlfUser.utf8), "kalan baytlar aynı")

        // Yalnız bloğu CRLF'li, gerisi LF: yine tanınır, kalan bayt bayt aynı.
        try Data((crlfBlock + userConfig).utf8).write(to: config)
        XCTAssertEqual(connector.status(), .installed)
        try connector.remove()
        XCTAssertEqual(try Data(contentsOf: config), Data(userConfig.utf8))
    }

    // MARK: ssh sürümü

    func testVersionParsing() {
        let cases: [(String, Int?, Int?)] = [
            ("OpenSSH_9.9p1, LibreSSL 3.3.6", 9, 9), ("OpenSSH_10.3p1, LibreSSL 3.3.6\n", 10, 3), ("OpenSSH_9.8p1", 9, 8),
            ("OpenSSH_8.10", 8, 10), ("", nil, nil), ("ssh: bilinmeyen", nil, nil), ("OpenSSH_9", nil, nil), ("OpenSSH_.9", nil, nil),
            ("OpenSSH_99999.1", nil, nil), ("OpenSSH_9.", nil, nil),
        ]
        for (text, major, minor) in cases {
            let parsed = SSHConfigConnector.parseVersion(text)
            XCTAssertEqual(parsed?.major, major, text)
            XCTAssertEqual(parsed?.minor, minor, text)
        }
    }

    func testOldOrUnreadableSSHIsNeverInstalledOrReportedInstalled() throws {
        try makeSSHDirectory()
        try userConfig.write(to: config, atomically: true, encoding: .utf8)
        let olds = [("OpenSSH_9.8p1, LibreSSL 3.3.6", 0, "9.8"), ("OpenSSH_8.10p1", 0, "8.10"), ("bozuk çıktı", 0, "okunamadı"),
                    ("OpenSSH_9.9p1", 1, "okunamadı")]
        for (version, exit, expected) in olds {
            let connector = connector(ssh: try fakeSSH(version: version, versionExit: exit))
            XCTAssertThrowsError(try connector.install(), version) { error in
                guard case .unsupportedSSH(let reason) = error as? SSHConnectorError else { return XCTFail("\(error)") }
                XCTAssertTrue(reason.contains(expected) && reason.contains("9.9"), reason)
            }
            XCTAssertEqual(try String(contentsOf: config, encoding: .utf8), userConfig, version)
            guard case .unsupported(let reason) = connector.status() else { return XCTFail(version) }
            XCTAssertTrue(reason.contains("9.9"), reason)
        }
        let missing = connector(ssh: directory.appendingPathComponent("yok").path)
        XCTAssertThrowsError(try missing.install())
        guard case .unsupported = missing.status() else { return XCTFail("ssh yok") }
        XCTAssertTrue(backups().isEmpty)

        // Blok kuruluyken ssh eskiyse "Kurulu" denmez; kaldırma sürümden bağımsız çalışır.
        XCTAssertNotNil(try connector().install())
        XCTAssertEqual(connector().status(), .installed)
        let old = connector(ssh: try fakeSSH(version: "OpenSSH_9.8p1"))
        guard case .unsupported = old.status() else { return XCTFail("eski ssh kurulu görünmemeli") }
        try old.remove()
        XCTAssertEqual(try String(contentsOf: config, encoding: .utf8), userConfig)
    }

    // MARK: Ortam değişkenleri (ssh -G denetimi)

    /// `${HOME}` ve `${SSH_AUTH_SOCK}` kullanan ayar: denetime uygulamanın kendi değerleri geçer, kurulum yapılır.
    func testConfigUsingHomeAndAgentSocketInstalls() throws {
        try makeSSHDirectory()
        let text = userConfig + "Host *\n  IdentityAgent ${SSH_AUTH_SOCK}\n  UserKnownHostsFile ${HOME}/.ssh/known_hosts\n"
        try text.write(to: config, atomically: true, encoding: .utf8)
        let connector = connector(environment: ["HOME": directory.path, "SSH_AUTH_SOCK": directory.path + "/ajan.sock"])
        XCTAssertNotNil(try connector.install())
        XCTAssertEqual(connector.status(), .installed)
        XCTAssertTrue(try String(contentsOf: config, encoding: .utf8).hasSuffix(text), "kullanıcının ayarı olduğu gibi kalır")
    }

    /// Başka değişken denetime geçmez (verilen ortamda olsa bile); ret iletisi değişkenin adını söyler, dosya değişmez.
    func testOtherVariableIsNotPassedAndReasonIsReported() throws {
        try makeSSHDirectory()
        let text = userConfig + "Host *\n  IdentityAgent ${GG_DENEME_DEGISKENI}\n"
        try text.write(to: config, atomically: true, encoding: .utf8)
        let connector = connector(environment: ["HOME": directory.path, "GG_DENEME_DEGISKENI": directory.path + "/x"])
        XCTAssertThrowsError(try connector.install()) { error in
            XCTAssertEqual(error as? SSHConnectorError, .undefinedVariable("GG_DENEME_DEGISKENI"))
            let message = (error as? SSHConnectorError)?.message ?? ""
            XCTAssertTrue(message.contains("${GG_DENEME_DEGISKENI}"), message)
            XCTAssertTrue(message.contains("HOME") && message.contains("SSH_AUTH_SOCK"), message)
        }
        XCTAssertEqual(try String(contentsOf: config, encoding: .utf8), text)
        XCTAssertTrue(backups().isEmpty)
    }

    /// Uygulamanın ortamında SSH_AUTH_SOCK yoksa ret yine nedenini söyler.
    func testMissingAgentSocketIsReportedByName() throws {
        try makeSSHDirectory()
        let text = userConfig + "Host *\n  IdentityAgent ${SSH_AUTH_SOCK}\n"
        try text.write(to: config, atomically: true, encoding: .utf8)
        XCTAssertThrowsError(try connector(environment: ["HOME": directory.path]).install()) {
            XCTAssertEqual($0 as? SSHConnectorError, .undefinedVariable("SSH_AUTH_SOCK"))
        }
        XCTAssertEqual(try String(contentsOf: config, encoding: .utf8), text)
    }

    func testOwnEnvironmentCarriesOnlyHomeAndAgentSocket() {
        XCTAssertTrue(Set(SSHConfigConnector.ownEnvironment().keys).isSubset(of: ["HOME", "SSH_AUTH_SOCK"]))
    }

    // MARK: Ayarlardaki hata metni

    /// Nedeni belli olan hata kendi iletisini gösterir; "yazılabilir mi?" yalnız yazma/okuma sorunlarında kalır.
    func testConnectorErrorsShowTheirOwnReason() {
        let own: [SSHConnectorError] = [
            .validationFailed, .notAtStart, .damaged, .undefinedVariable("GG_X"),
            .unsupportedSSH("Bu Mac'teki ssh OpenSSH 9.8; terminal bağlantısı OpenSSH 9.9 ya da sonrasını gerektirir."),
        ]
        for action in [SSHPresentation.Action.installConnector, .removeConnector] {
            for error in own {
                let text = SSHConnectorError.displayText(for: error, action: action)
                XCTAssertEqual(text, error.message, "\(error)")
                XCTAssertFalse(text.contains("yazılabilir mi"), "\(error)")
            }
            let generic: [Error] = [SSHConnectorError.io("atomik yazma başarısız"), CocoaError(.fileWriteUnknown)]
            for error in generic {
                XCTAssertEqual(SSHConnectorError.displayText(for: error, action: action), SSHPresentation.failureText(error, action: action))
            }
        }
    }

    func testIncludeThatIsNotReadFailsValidation() throws {
        try makeSSHDirectory()
        try userConfig.write(to: config, atomically: true, encoding: .utf8)
        // Sürümü 9.9 diyen ama Include'daki %n dosyasını okumayan ssh: işaret çıktıda yok.
        let connector = connector(ssh: try fakeSSH(version: "OpenSSH_9.9p1", hideInclude: true))
        XCTAssertThrowsError(try connector.install()) { XCTAssertEqual($0 as? SSHConnectorError, .validationFailed) }
        XCTAssertEqual(try String(contentsOf: config, encoding: .utf8), userConfig)
        XCTAssertTrue(backups().isEmpty)
        // Aynı betik süzmeden: kurulur (deneme yolunun kendisi çalışıyor).
        XCTAssertNotNil(try self.connector(ssh: try fakeSSH(version: "OpenSSH_9.9p1")).install())
        let leftovers = (try FileManager.default.contentsOfDirectory(atPath: NSTemporaryDirectory())).filter { $0.hasPrefix("gg-dogrulama.") }
        XCTAssertEqual(leftovers, [], "deneme klasörü silinir")
    }
}
