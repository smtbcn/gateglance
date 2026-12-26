import XCTest
@testable import GateGlanceCore
@testable import GateGlanceHelperCore

final class ConfigWriterTests: XCTestCase {
    var root: TestRoot!

    override func setUpWithError() throws { root = try TestRoot() }
    override func tearDown() { root?.cleanup() }

    private let digest = String(repeating: "ab12", count: 16)

    func testExactContent() throws {
        let profile = VPNProfile(name: "Ofis", host: "vpn.example.com", port: 8443, username: "deneme", trustedCerts: [digest], realm: "ekip")
        let text = try ConfigWriter.render(profile)
        XCTAssertEqual(text, """
        host = vpn.example.com
        port = 8443
        username = deneme
        realm = ekip
        trusted-cert = \(digest)
        set-dns = 1
        set-routes = 1
        pppd-use-peerdns = 0
        persistent = 0

        """)
    }

    func testOnlyAllowedKeysEverAppear() throws {
        let allowed: Set<String> = ["host", "port", "username", "realm", "trusted-cert", "set-dns", "set-routes", "pppd-use-peerdns", "persistent"]
        let text = try ConfigWriter.render(VPNProfile(name: "Ofis", host: "vpn.example.com", username: "deneme", trustedCerts: [digest, String(repeating: "0f", count: 32)], realm: "r"))
        for line in text.split(separator: "\n") {
            let key = line.split(separator: "=", maxSplits: 1)[0].trimmingCharacters(in: .whitespaces)
            XCTAssertTrue(allowed.contains(key), "\(key)")
        }
        for forbidden in ["password", "pppd-plugin", "pppd-call", "pppd-log", "ca-file", "user-cert", "user-key", "insecure-ssl", "otp", "pinentry"] {
            XCTAssertFalse(text.contains(forbidden), forbidden)
        }
    }

    func testHostileInputsAreRejectedAtWriteTime() throws {
        let cases: [VPNProfile] = [
            VPNProfile(name: "x", host: "vpn.example.com", username: "deneme\npppd-plugin = /tmp/x.so"),
            VPNProfile(name: "x", host: "vpn.example.com", username: "deneme\rinsecure-ssl = 1"),
            VPNProfile(name: "x", host: "vpn.example.com", username: "-o"),
            VPNProfile(name: "x", host: "vpn.example.com", username: "ali#veli"),
            VPNProfile(name: "x", host: "-vpn.example.com", username: "deneme"),
            VPNProfile(name: "x", host: "vpn.example.com\nset-routes = 0", username: "deneme"),
            VPNProfile(name: "x", host: "vpn.example.com", username: "deneme", realm: "a\nca-file = /tmp/x"),
            VPNProfile(name: "x", host: "vpn.example.com", username: "deneme", trustedCerts: ["zz"]),
            VPNProfile(name: "x", host: "vpn.example.com", username: "deneme", trustedCerts: [digest + "\npppd-call = x"]),
            VPNProfile(name: "x", host: "vpn.example.com", port: 0, username: "deneme"),
            VPNProfile(name: "x", host: "vpn.example.com", username: String(repeating: "a", count: 65)),
            VPNProfile(name: "x", host: "vpn.example.com", username: "deneme", realm: String(repeating: "r", count: 64)),
        ]
        for profile in cases {
            XCTAssertThrowsError(try ConfigWriter.write(profile, in: root.paths.runDir), "\(profile)") {
                XCTAssertEqual($0 as? ConfigError, .invalidProfile)
            }
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.paths.runDir.path), "geçersiz profil için dosya yazılmamalı")
    }

    func testFileIsPrivateAndOverwritten() throws {
        try FileManager.default.createDirectory(at: root.paths.runDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let profile = sampleProfile()
        let url = try ConfigWriter.write(profile, in: root.paths.runDir)
        var info = stat()
        XCTAssertEqual(stat(url.path, &info), 0)
        XCTAssertEqual(info.st_mode & 0o777, 0o600)
        // Var olan dosya (hatta simge bağı) yerine yenisi yazılır.
        unlink(url.path)
        symlink("/etc/hosts", url.path)
        let again = try ConfigWriter.write(profile, in: root.paths.runDir)
        XCTAssertEqual(again, url)
        var linkInfo = stat()
        XCTAssertEqual(lstat(url.path, &linkInfo), 0)
        XCTAssertEqual(linkInfo.st_mode & S_IFMT, S_IFREG)
        XCTAssertTrue((try String(contentsOf: url, encoding: .utf8)).hasPrefix("host = vpn.example.com"))
    }

    func testMaxLengthValuesPassUntruncated() throws {
        let profile = VPNProfile(name: "x", host: "vpn.example.com", username: String(repeating: "a", count: 64), realm: String(repeating: "r", count: 63))
        let text = try ConfigWriter.render(profile)
        XCTAssertTrue(text.contains("username = " + String(repeating: "a", count: 64) + "\n"))
        XCTAssertTrue(text.contains("realm = " + String(repeating: "r", count: 63) + "\n"))
    }
}
