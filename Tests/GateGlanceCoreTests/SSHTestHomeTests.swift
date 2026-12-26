import Darwin
import Foundation
import XCTest
@testable import GateGlanceCore

final class SSHTestHomeTests: XCTestCase {
    private var root: String!
    private var fakeReal: String!

    override func setUpWithError() throws {
        var template = Array("/tmp/ggth.XXXXXX".utf8CString)
        guard let made = mkdtemp(&template) else { throw NSError(domain: "test", code: Int(errno)) }
        root = realpath(String(cString: made), nil).map { pointer in
            defer { free(pointer) }
            return String(cString: pointer)
        }
        chmod(root, 0o700)
        // Gerçek ev klasörünün yerine geçen, içinde .ssh ve .gateglance olan klasör.
        fakeReal = root + "/gercek"
        for path in [fakeReal!, fakeReal + "/.ssh", fakeReal + "/.gateglance"] {
            try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        }
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(atPath: root)
    }

    private func makeHome(_ name: String = "deneme") throws -> String {
        let path = root + "/" + name
        try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        return path
    }

    func testAcceptsSeparateOwnedDirectory() throws {
        let home = try makeHome()
        XCTAssertEqual(SSHTestHome.validate(home, realHomes: [fakeReal]), .success(home))
    }

    func testRejectsRelativeMissingAndNonDirectory() throws {
        XCTAssertEqual(SSHTestHome.validate("deneme", realHomes: []), .failure(.notAbsolute))
        XCTAssertEqual(SSHTestHome.validate(root + "/yok", realHomes: []), .failure(.missing))
        let file = root + "/dosya"
        FileManager.default.createFile(atPath: file, contents: Data())
        XCTAssertEqual(SSHTestHome.validate(file, realHomes: []), .failure(.notDirectory))
    }

    func testRejectsRealHomeAndLinksToIt() throws {
        XCTAssertEqual(SSHTestHome.validate(fakeReal, realHomes: [fakeReal]), .failure(.realHome))
        XCTAssertEqual(SSHTestHome.validate(fakeReal + "/", realHomes: [fakeReal]), .failure(.realHome))
        let link = root + "/baglanti"
        try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: fakeReal)
        XCTAssertEqual(SSHTestHome.validate(link, realHomes: [fakeReal]), .failure(.realHome), "simge bağı çözülür")
        let home = try makeHome()
        XCTAssertEqual(SSHTestHome.validate(home + "/../gercek", realHomes: [fakeReal]), .failure(.realHome), "üst klasör dolaşımı çözülür")
    }

    func testRejectsHomeWhoseSshPointsToRealOne() throws {
        let home = try makeHome()
        try FileManager.default.createSymbolicLink(atPath: home + "/.ssh", withDestinationPath: fakeReal + "/.ssh")
        XCTAssertEqual(SSHTestHome.validate(home, realHomes: [fakeReal]), .failure(.reachesRealFiles))
        let other = try makeHome("baska")
        try FileManager.default.createSymbolicLink(atPath: other + "/.gateglance", withDestinationPath: fakeReal + "/.gateglance")
        XCTAssertEqual(SSHTestHome.validate(other, realHomes: [fakeReal]), .failure(.reachesRealFiles))
    }

    func testRejectsDirectoryOpenToOthers() throws {
        let home = try makeHome()
        chmod(home, 0o777)
        XCTAssertEqual(SSHTestHome.validate(home, realHomes: []), .failure(.writableByOthers))
    }

    func testCurrentRealHomesIncludesUserDatabaseHome() throws {
        let entry = try XCTUnwrap(getpwuid(getuid()))
        let expected = String(cString: try XCTUnwrap(entry.pointee.pw_dir))
        XCTAssertTrue(SSHTestHome.currentRealHomes().contains(expected))
        if case .success = SSHTestHome.validate(expected, realHomes: SSHTestHome.currentRealHomes()) {
            XCTFail("gerçek ev klasörü kabul edilmemeli")
        }
    }
}

final class SSHTestServersFileTests: XCTestCase {
    private var home: String!

    override func setUpWithError() throws {
        var template = Array("/tmp/ggts.XXXXXX".utf8CString)
        guard let made = mkdtemp(&template) else { throw NSError(domain: "test", code: Int(errno)) }
        home = realpath(String(cString: made), nil).map { pointer in
            defer { free(pointer) }
            return String(cString: pointer)
        }
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(atPath: home)
    }

    private func write(_ json: String) throws {
        try json.write(toFile: home + "/" + SSHTestServersFile.fileName, atomically: true, encoding: .utf8)
    }

    func testLoadsServersWithKeyAndStableIDs() throws {
        let keyPath = home + "/anahtar"
        try "-----BEGIN OPENSSH PRIVATE KEY-----\nabc\n-----END OPENSSH PRIVATE KEY-----\n".write(toFile: keyPath, atomically: true, encoding: .utf8)
        try write("""
        [{"alias":"sunucu1","host":"127.0.0.1","port":2222,"username":"deneme","mode":"passwordless",
          "hostKeys":["\(FakeSSHServerService.sampleHostKey)"],"keyPath":"\(keyPath)","passphrase":"parola"},
         {"alias":"sunucu2","host":"127.0.0.1","username":"deneme"}]
        """)
        let seeds = try SSHTestServersFile.load(home: home)
        XCTAssertEqual(seeds.map(\.server.alias), ["sunucu1", "sunucu2"])
        XCTAssertEqual(seeds[0].server.port, 2222)
        XCTAssertEqual(seeds[0].server.mode, .passwordless)
        XCTAssertNotNil(seeds[0].privateKey)
        XCTAssertNotNil(seeds[0].passphrase)
        XCTAssertEqual(seeds[1].server.port, 22)
        XCTAssertEqual(seeds[1].server.mode, .prompt)
        XCTAssertNil(seeds[1].privateKey)
        XCTAssertEqual(seeds[0].server.id, try SSHTestServersFile.load(home: home)[0].server.id)
        XCTAssertNotEqual(seeds[0].server.id, seeds[1].server.id)
    }

    func testKeyOutsideHomeIsRefused() throws {
        let outside = home + "-disari"
        try "-----BEGIN OPENSSH PRIVATE KEY-----\nabc\n-----END OPENSSH PRIVATE KEY-----\n".write(toFile: outside, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(atPath: outside) }
        try write(#"[{"alias":"sunucu1","host":"127.0.0.1","username":"d","keyPath":"\#(outside)"}]"#)
        XCTAssertThrowsError(try SSHTestServersFile.load(home: home)) {
            XCTAssertEqual($0 as? SSHTestServersFile.LoadError, .keyOutsideHome("sunucu1"))
        }
        // Klasör içindeki simge bağı dışarıyı gösteriyorsa da reddedilir.
        let link = home + "/baglanti"
        try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: outside)
        try write(#"[{"alias":"sunucu1","host":"127.0.0.1","username":"d","keyPath":"\#(link)"}]"#)
        XCTAssertThrowsError(try SSHTestServersFile.load(home: home)) {
            XCTAssertEqual($0 as? SSHTestServersFile.LoadError, .keyOutsideHome("sunucu1"))
        }
    }

    func testMissingOrInvalidFile() throws {
        XCTAssertThrowsError(try SSHTestServersFile.load(home: home)) { XCTAssertEqual($0 as? SSHTestServersFile.LoadError, .unreadable) }
        try write("bu json değil")
        XCTAssertThrowsError(try SSHTestServersFile.load(home: home)) { XCTAssertEqual($0 as? SSHTestServersFile.LoadError, .invalid) }
        try write(#"[{"alias":"sunucu1","host":"127.0.0.1","username":"d","keyPath":"\#(home!)/yok"}]"#)
        XCTAssertThrowsError(try SSHTestServersFile.load(home: home)) { XCTAssertEqual($0 as? SSHTestServersFile.LoadError, .keyUnreadable("sunucu1")) }
    }
}

final class SSHHostKeyChangeTrackerTests: XCTestCase {
    func testPromptsOncePerFailureAndResetsWhenStateLeaves() {
        var tracker = SSHHostKeyChangeTracker()
        let a = UUID(), b = UUID()
        XCTAssertEqual(tracker.update([a: .opening, b: .open]), [])
        XCTAssertEqual(tracker.update([a: .failed(.hostKeyChanged), b: .open]), [a])
        XCTAssertEqual(tracker.update([a: .failed(.hostKeyChanged), b: .open]), [], "aynı durum yeniden açmaz")
        XCTAssertEqual(tracker.update([a: .failed(.wrongCredentials)]), [], "başka hata anahtar akışını açmaz")
        XCTAssertEqual(tracker.update([a: .failed(.hostKeyChanged)]), [a], "durum dönüp yeniden gelirse yine açılır")
        XCTAssertEqual(tracker.update([:]), [])
        XCTAssertEqual(tracker.update([a: .failed(.hostKeyChanged), b: .failed(.hostKeyChanged)]).count, 2)
    }
}
