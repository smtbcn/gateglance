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

    private func connector(app: String = "/Applications/Gate Glance.app/Contents/MacOS/gg-ssh") -> SSHConfigConnector {
        SSHConfigConnector(configPath: config.path, ggSSHPath: app, runDirectory: directory.path + "/b/run")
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
        // Başta olmayan ama sağlam blok: kurulu sayılmaz, kurma dokunmaz; kaldırma yalnız kendi baytlarını siler.
        try moved.write(to: config, atomically: true, encoding: .utf8)
        XCTAssertEqual(connector.status(), .damaged)
        XCTAssertThrowsError(try connector.install())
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
}
