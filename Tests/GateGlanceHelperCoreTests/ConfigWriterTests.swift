import XCTest
@testable import GateGlanceCore
@testable import GateGlanceHelperCore

final class ConfigWriterTests: XCTestCase {
    var root: TestRoot!

    override func setUpWithError() throws { root = try TestRoot() }
    override func tearDown() { root?.cleanup() }

    private let digest = String(repeating: "ab12", count: 16)
    private let caFile = "/Library/PrivilegedHelperTools/GateGlance/cert.pem"

    func testExactContent() throws {
        let profile = VPNProfile(name: "Ofis", host: "vpn.example.com", port: 8443, username: "deneme", trustedCerts: [digest], realm: "ekip")
        let text = try ConfigWriter.render(profile, caFile: caFile)
        XCTAssertEqual(text, """
        host = vpn.example.com
        port = 8443
        username = deneme
        realm = ekip
        trusted-cert = \(digest)
        ca-file = \(caFile)
        set-dns = 1
        set-routes = 1
        pppd-use-peerdns = 0
        persistent = 0

        """)
    }

    func testOnlyAllowedKeysEverAppear() throws {
        let allowed: Set<String> = ["host", "port", "username", "realm", "trusted-cert", "ca-file", "set-dns", "set-routes", "pppd-use-peerdns", "persistent"]
        let text = try ConfigWriter.render(VPNProfile(name: "Ofis", host: "vpn.example.com", username: "deneme", trustedCerts: [digest, String(repeating: "0f", count: 32)], realm: "r"), caFile: caFile)
        for line in text.split(separator: "\n") {
            let key = line.split(separator: "=", maxSplits: 1)[0].trimmingCharacters(in: .whitespaces)
            XCTAssertTrue(allowed.contains(key), "\(key)")
        }
        for forbidden in ["password", "pppd-plugin", "pppd-call", "pppd-log", "user-cert", "user-key", "insecure-ssl", "otp", "pinentry"] {
            XCTAssertFalse(text.contains(forbidden), forbidden)
        }
    }

    /// `ca-file` her zaman ve yalnız bir kez yazılır; değeri yardımcının verdiği sabit yoldur, profilden gelmez.
    /// openfortivpn 1.24.2 bu dosyayı varsayılan yollara ek olarak yükler; yüklenemezse bağlanmaz.
    func testCAFileIsAlwaysTheHelperPath() throws {
        for profile in [sampleProfile(), VPNProfile(name: "x", host: "vpn.example.com", username: "deneme", realm: "ca-file")] {
            let text = try ConfigWriter.render(profile, caFile: caFile)
            let lines = text.split(separator: "\n").filter { $0.hasPrefix("ca-file") }
            XCTAssertEqual(lines, ["ca-file = \(caFile)"])
        }
    }

    /// Ayrıştırıcı değerin baş ve sonundaki boşluğu kırpar, satır sonunda keser: böyle bir yol yazılmaz.
    func testUnsafeCAFilePathIsRefused() throws {
        for path in ["", "cert.pem", "./cert.pem", " /a/cert.pem", "/a/cert.pem ", "/a\ncert.pem", "/a\rb", "/a\tb", "/a\u{0}b", "/a\u{7f}b"] {
            XCTAssertThrowsError(try ConfigWriter.render(sampleProfile(), caFile: path), path.debugDescription) {
                XCTAssertEqual($0 as? ConfigError, .invalidCAFile)
            }
            XCTAssertThrowsError(try ConfigWriter.write(sampleProfile(), caFile: path, in: root.paths.runDir))
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.paths.runDir.path), "geçersiz yol için dosya yazılmamalı")
        XCTAssertNoThrow(try ConfigWriter.render(sampleProfile(), caFile: "/Library/Application Support/GateGlance/cert.pem"))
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
            XCTAssertThrowsError(try ConfigWriter.write(profile, caFile: caFile, in: root.paths.runDir), "\(profile)") {
                XCTAssertEqual($0 as? ConfigError, .invalidProfile)
            }
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.paths.runDir.path), "geçersiz profil için dosya yazılmamalı")
    }

    func testFileIsPrivateAndOverwritten() throws {
        try FileManager.default.createDirectory(at: root.paths.runDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let profile = sampleProfile()
        let url = try ConfigWriter.write(profile, caFile: caFile, in: root.paths.runDir)
        var info = stat()
        XCTAssertEqual(stat(url.path, &info), 0)
        XCTAssertEqual(info.st_mode & 0o777, 0o600)
        // Var olan dosya (hatta simge bağı) yerine yenisi yazılır.
        unlink(url.path)
        symlink("/etc/hosts", url.path)
        let again = try ConfigWriter.write(profile, caFile: caFile, in: root.paths.runDir)
        XCTAssertEqual(again, url)
        var linkInfo = stat()
        XCTAssertEqual(lstat(url.path, &linkInfo), 0)
        XCTAssertEqual(linkInfo.st_mode & S_IFMT, S_IFREG)
        XCTAssertTrue((try String(contentsOf: url, encoding: .utf8)).hasPrefix("host = vpn.example.com"))
    }

    func testMaxLengthValuesPassUntruncated() throws {
        let profile = VPNProfile(name: "x", host: "vpn.example.com", username: String(repeating: "a", count: 64), realm: String(repeating: "r", count: 63))
        let text = try ConfigWriter.render(profile, caFile: caFile)
        XCTAssertTrue(text.contains("username = " + String(repeating: "a", count: 64) + "\n"))
        XCTAssertTrue(text.contains("realm = " + String(repeating: "r", count: 63) + "\n"))
    }
}
