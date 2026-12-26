import Foundation
import XCTest
@testable import GateGlanceSSH

final class SSHKeyBypassTests: XCTestCase {
    private var home: URL!
    private var config: URL!

    override func setUpWithError() throws {
        home = try makeShortTempDirectory("ggkey")
        try FileManager.default.createDirectory(at: home.appendingPathComponent(".ssh"), withIntermediateDirectories: true)
        config = home.appendingPathComponent(".ssh/config")
        // Yalnız varlığı denetlenir; içerik okunmaz.
        try Data("anahtar".utf8).write(to: home.appendingPathComponent(".ssh/sunucu_anahtari"))
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: home)
    }

    private func check(_ text: String, host: String = "10.1.2.3", user: String = "ali") throws -> Bool {
        try text.write(to: config, atomically: true, encoding: .utf8)
        return SSHKeyBypassCheck.hasUsableKey(configPath: config.path, host: host, port: 22, username: user,
                                              homeDirectory: home.path, localUser: "yerel")
    }

    func testAliasPointingToSameAddressWithExistingKey() throws {
        XCTAssertTrue(try check("Host eski\n  HostName 10.1.2.3\n  User ali\n  IdentityFile ~/.ssh/sunucu_anahtari\n"))
        XCTAssertTrue(try check("Host eski\n  HostName 10.1.2.3\nHost eski\n  IdentityFile %d/.ssh/sunucu_anahtari\n"),
                      "aynı takma adın ayrı bloğundaki anahtar da sayılır")
    }

    func testPatternMatchingAddress() throws {
        XCTAssertTrue(try check("Host 10.1.*\n  IdentityFile ~/.ssh/sunucu_anahtari\n"))
        XCTAssertFalse(try check("Host 10.1.* !10.1.2.3\n  IdentityFile ~/.ssh/sunucu_anahtari\n"), "olumsuz desen")
        XCTAssertTrue(try check("IdentityFile ~/.ssh/sunucu_anahtari\n"), "genel ayar her adrese uyar")
    }

    func testMissingKeyDifferentUserOrNoneIsFalse() throws {
        XCTAssertFalse(try check("Host eski\n  HostName 10.1.2.3\n  IdentityFile ~/.ssh/yok\n"))
        XCTAssertFalse(try check("Host eski\n  HostName 10.1.2.3\n  User veli\n  IdentityFile ~/.ssh/sunucu_anahtari\n"))
        XCTAssertFalse(try check("Host eski\n  HostName 10.9.9.9\n  IdentityFile ~/.ssh/sunucu_anahtari\n"))
        XCTAssertFalse(try check("Host *\n  IdentityFile none\n"))
        XCTAssertFalse(try check(""))
    }

    func testMatchExecIsNeverExecuted() throws {
        let marker = home.appendingPathComponent("calisti")
        let text = "Match exec \"touch \(marker.path)\" host 10.1.2.3\n  IdentityFile ~/.ssh/sunucu_anahtari\n"
        XCTAssertTrue(try check(text), "değerlendirilemeyen koşul uyabilir sayılır")
        XCTAssertFalse(FileManager.default.fileExists(atPath: marker.path), "Match exec çalıştırılmamalı")
        XCTAssertFalse(try check("Match host 10.9.9.9 exec \"touch \(marker.path)\"\n  IdentityFile ~/.ssh/sunucu_anahtari\n"),
                       "bilinen ölçüt tutmuyorsa blok uymaz")
        XCTAssertFalse(FileManager.default.fileExists(atPath: marker.path))
    }

    func testIncludedFilesAreFollowed() throws {
        let included = home.appendingPathComponent(".ssh/ek.conf")
        try "Host eski\n  HostName 10.1.2.3\n  IdentityFile ~/.ssh/sunucu_anahtari\n".write(to: included, atomically: true, encoding: .utf8)
        XCTAssertTrue(try check("Include ek.conf\n"))
        XCTAssertTrue(try check("Include \(home.path)/.ssh/e*.conf\n"))
    }

    func testDefaultIdentityFilesCountByExistenceOnly() throws {
        XCTAssertFalse(try check(""), "varsayılan anahtar yokken uyarı yok")
        let ssh = home.appendingPathComponent(".ssh")
        try Data("yalnız açık anahtar".utf8).write(to: ssh.appendingPathComponent("id_ed25519.pub"))
        try Data("başka dosya".utf8).write(to: ssh.appendingPathComponent("id_ornek"))
        XCTAssertFalse(try check(""), ".pub ve varsayılan olmayan adlar sayılmaz")
        try FileManager.default.createDirectory(at: ssh.appendingPathComponent("id_rsa"), withIntermediateDirectories: false)
        XCTAssertFalse(try check(""), "klasör sayılmaz")
        try Data("içerik okunmaz".utf8).write(to: ssh.appendingPathComponent("id_ed25519"))
        XCTAssertTrue(try check(""), "varsayılan özel anahtar dosyası uyarı sayılır")
        XCTAssertTrue(try check("Host baska\n  HostName 10.9.9.9\n"), "ayarda kayıt olmasa da varsayılan anahtar sayılır")
        // İçerik okunmuyorsa okunamayan dosya da sayılır.
        chmod(ssh.appendingPathComponent("id_ed25519").path, 0)
        XCTAssertTrue(try check(""))
    }
}
