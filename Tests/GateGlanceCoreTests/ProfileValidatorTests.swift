import XCTest
@testable import GateGlanceCore

final class ProfileValidatorTests: XCTestCase {
    private let digest = String(repeating: "ab12", count: 16)

    private func draft(_ edit: (inout ProfileDraft) -> Void = { _ in }) -> ProfileDraft {
        var value = ProfileDraft(name: "Ofis VPN", host: "vpn.example.com", port: "443", username: "deneme")
        edit(&value)
        return value
    }

    func testValidDraftProducesProfile() {
        let result = ProfileValidator.validate(draft { $0.realm = "ofis"; $0.probeAddress = "10.0.0.1:443"; $0.trustedCerts = digest })
        XCTAssertTrue(result.isValid, "\(result.errors)")
        XCTAssertEqual(result.profile?.host, "vpn.example.com")
        XCTAssertEqual(result.profile?.port, 443)
        XCTAssertEqual(result.profile?.realm, "ofis")
        XCTAssertEqual(result.profile?.trustedCerts, [digest])
    }

    func testEmptyOptionalFieldsBecomeNil() {
        let profile = ProfileValidator.validate(draft()).profile
        XCTAssertNil(profile?.realm)
        XCTAssertNil(profile?.probeAddress)
        XCTAssertEqual(profile?.trustedCerts, [])
    }

    func testErrorsAreReportedPerField() {
        let result = ProfileValidator.validate(ProfileDraft(name: "", host: "", port: "0", username: ""))
        XCTAssertNil(result.profile)
        XCTAssertEqual(Set(result.errors.keys), [.name, .host, .port, .username])
        XCTAssertTrue(result.errors.values.allSatisfy { !$0.isEmpty })
    }

    // MARK: Adres

    func testValidHosts() {
        for host in ["vpn.example.com", "VPN-1.example.com", "localhost", "10.0.0.1", "192.168.1.254", "a.b", "xn--abc.example.com"] {
            XCTAssertNoThrow(try ProfileValidator.validateHost(host).get(), host)
        }
    }

    func testRejectedHosts() {
        let bad = [
            "", " vpn.example.com", "vpn.example.com ", "vpn example.com", "-vpn.example.com", "-o ProxyCommand=x",
            "vpn.example.com\n", "vpn.example.com\r\nfoo", "vpn.example.com#x", "vpn.example.com:443", "[::1]", "::1",
            "vpn..example.com", ".example.com", "example.com.", "a-.example.com", "-a.example.com",
            "300.1.1.1", "1.2.3", "1.2.3.4.5", "01.2.3.4", "1.2.3.", "vpn.example.123",
            "vpn.example.com/path", "user@vpn.example.com", "vpn.example.com;ls", "vpn$(id).example.com",
            String(repeating: "a", count: 64) + ".com", String(repeating: "a.", count: 130) + "com",
        ]
        for host in bad {
            XCTAssertThrowsError(try ProfileValidator.validateHost(host).get(), "kabul edilmemeliydi: \(host.debugDescription)")
        }
    }

    func testUnicodeLookalikesAreRejectedInHost() {
        // Kiril "а", Yunan "ο", tam genişlik nokta ve harf, sıfır genişlikli boşluk, Türkçe "ı".
        for host in ["vpn.ex\u{0430}mple.com", "vpn.exampl\u{03BF}.com", "vpn\u{FF0E}example.com", "\u{FF56}pn.example.com",
                     "vpn.example\u{200B}.com", "vpn.exampıe.com", "vpn.example.com\u{202E}"] {
            XCTAssertThrowsError(try ProfileValidator.validateHost(host).get(), host.debugDescription)
        }
    }

    // MARK: Port

    func testPort() {
        XCTAssertEqual(try ProfileValidator.validatePort("1").get(), 1)
        XCTAssertEqual(try ProfileValidator.validatePort("65535").get(), 65535)
        for bad in ["", "0", "65536", "-1", "+443", "44 3", " 443", "443 ", "4.43", "abc", "\u{0663}", "\u{FF14}43", "000443", "99999999999999999999"] {
            XCTAssertThrowsError(try ProfileValidator.validatePort(bad).get(), bad)
        }
    }

    // MARK: Parmak izi

    func testFingerprintNormalization() {
        let plain = digest
        let upper = digest.uppercased()
        let colons = stride(from: 0, to: 64, by: 2).map { i -> String in
            let start = digest.index(digest.startIndex, offsetBy: i)
            return String(digest[start..<digest.index(start, offsetBy: 2)])
        }.joined(separator: ":").uppercased()
        let spaced = stride(from: 0, to: 64, by: 8).map { i -> String in
            let start = digest.index(digest.startIndex, offsetBy: i)
            return String(digest[start..<digest.index(start, offsetBy: 8)])
        }.joined(separator: " ")
        for input in [plain, upper, colons, spaced, "  \(plain)\n", "\t\(upper)  "] {
            XCTAssertEqual(ProfileValidator.normalizeFingerprint(input), plain, input)
        }
    }

    func testFingerprintRejections() {
        let bad = [
            "", String(digest.dropLast()), digest + "a", String(repeating: "g", count: 64), String(repeating: "\u{FF21}", count: 64),
            String(digest.dropLast()) + "\u{0431}", "sha256 " + digest, String(repeating: "ab", count: 120),
        ]
        for input in bad {
            XCTAssertNil(ProfileValidator.normalizeFingerprint(input), input)
        }
    }

    func testFingerprintListParsing() {
        let second = String(repeating: "0f", count: 32)
        let result = try? ProfileValidator.validateFingerprints("\(digest)\n\n\(second.uppercased()), \(digest);").get()
        XCTAssertEqual(result, [digest, second])
        XCTAssertThrowsError(try ProfileValidator.validateFingerprints("\(digest)\nzzz").get())
        let many = (0..<9).map { String(repeating: String($0), count: 64) }.joined(separator: "\n")
        XCTAssertThrowsError(try ProfileValidator.validateFingerprints(many).get())
    }

    // MARK: Kullanıcı adı ve realm

    func testUsernameAndRealmRules() {
        for value in ["deneme", "ali.veli", "deneme@example.com", "DOMAIN\\deneme", "kullanıcı"] {
            XCTAssertNoThrow(try ProfileValidator.validateUsername(value).get(), value)
        }
        let bad = [
            "", " deneme", "deneme ", "-deneme", "dene\nme", "dene\rme", "dene\u{0}me", "dene\tme", "dene#me", "dene\u{2028}me",
            "dene\u{0085}me", "dene\u{202E}me", "dene\u{200B}me", String(repeating: "a", count: 129),
        ]
        for value in bad {
            XCTAssertThrowsError(try ProfileValidator.validateUsername(value).get(), value.debugDescription)
            if !value.isEmpty {
                XCTAssertThrowsError(try ProfileValidator.validateRealm(value).get(), value.debugDescription)
            }
        }
        XCTAssertEqual(try ProfileValidator.validateRealm("").get(), nil)
        XCTAssertEqual(try ProfileValidator.validateRealm("ofis").get(), "ofis")
    }

    func testNameRules() {
        XCTAssertNoThrow(try ProfileValidator.validateName("Ofis VPN").get())
        XCTAssertNoThrow(try ProfileValidator.validateName("Ofis #2").get())
        for bad in ["", " Ofis", "Ofis ", "-Ofis", "Of\nis", String(repeating: "a", count: 65)] {
            XCTAssertThrowsError(try ProfileValidator.validateName(bad).get(), bad.debugDescription)
        }
    }

    // MARK: Denetim adresi

    func testProbeAddress() {
        XCTAssertEqual(try ProfileValidator.validateProbeAddress("").get(), nil)
        XCTAssertEqual(try ProfileValidator.validateProbeAddress("10.0.0.1:443").get(), "10.0.0.1:443")
        for bad in ["10.0.0.1", "10.0.0.1:", ":443", "10.0.0.1:0", "10.0.0.1:443:1", "-a:443", "a b:443", "10.0.0.1:99999"] {
            XCTAssertThrowsError(try ProfileValidator.validateProbeAddress(bad).get(), bad)
        }
    }

    // MARK: Şifre

    func testPasswordRules() {
        XCTAssertNil(ProfileValidator.validatePassword(Secret("deneme")))
        XCTAssertNil(ProfileValidator.validatePassword(Secret("-başında tire ve boşluk # olabilir ")))
        XCTAssertNil(ProfileValidator.validatePassword(Secret(String(repeating: "a", count: 256))))
        XCTAssertNotNil(ProfileValidator.validatePassword(Secret("")))
        XCTAssertNotNil(ProfileValidator.validatePassword(Secret("a\nb")))
        XCTAssertNotNil(ProfileValidator.validatePassword(Secret("a\rb")))
        XCTAssertNotNil(ProfileValidator.validatePassword(Secret("a\u{0}b")))
        XCTAssertNotNil(ProfileValidator.validatePassword(Secret(String(repeating: "a", count: 257))))
        // 129 iki baytlık harf = 258 bayt
        XCTAssertNotNil(ProfileValidator.validatePassword(Secret(String(repeating: "ı", count: 129))))
        XCTAssertNil(ProfileValidator.validatePassword(Secret(String(repeating: "ı", count: 128))))
    }

    func testErrorMessagesDoNotEchoInput() {
        let evil = "evil-\u{202E}-value\nsecret"
        let result = ProfileValidator.validate(ProfileDraft(name: evil, host: evil, port: evil, username: evil, trustedCerts: evil, realm: evil, probeAddress: evil))
        for message in result.errors.values {
            XCTAssertFalse(message.contains("evil"))
        }
    }

    func testRevalidationOfStoredProfile() {
        let bad = VPNProfile(name: "x", host: "-o ProxyCommand=id", port: 443, username: "u")
        XCTAssertFalse(ProfileValidator.validate(bad).isValid)
        let good = VPNProfile(name: "Ofis VPN", host: "vpn.example.com", port: 8443, username: "deneme", trustedCerts: [digest])
        XCTAssertTrue(ProfileValidator.validate(good).isValid)
    }
}
