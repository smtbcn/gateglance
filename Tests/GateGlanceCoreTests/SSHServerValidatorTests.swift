import XCTest
@testable import GateGlanceCore

final class SSHServerValidatorTests: XCTestCase {
    private func server(_ edit: (inout SSHServer) -> Void = { _ in }) -> SSHServer {
        var value = SSHServer(alias: "sunucu1", host: "sunucu1.example.com", username: "deneme")
        edit(&value)
        return value
    }

    /// SSH tel biçiminde alan: uint32 uzunluk + bayt.
    private func field(_ bytes: [UInt8]) -> [UInt8] {
        let count = UInt32(bytes.count)
        return [UInt8(count >> 24), UInt8((count >> 16) & 0xFF), UInt8((count >> 8) & 0xFF), UInt8(count & 0xFF)] + bytes
    }

    private func line(_ type: String, _ fields: [[UInt8]]) -> String {
        "\(type) " + Data(fields.flatMap { field($0) }).base64EncodedString()
    }

    func testValidServerHasNoErrors() {
        XCTAssertEqual(SSHServerValidator.validate(server()), [:])
    }

    func testErrorsAreReportedPerField() {
        let errors = SSHServerValidator.validate(SSHServer(alias: "", host: "", port: 0, username: "", hostKeys: ["x"]))
        XCTAssertEqual(Set(errors.keys), [.alias, .host, .port, .username, .hostKeys])
        XCTAssertTrue(errors.values.allSatisfy { !$0.isEmpty })
    }

    // MARK: Kısa ad

    func testValidAliases() {
        for alias in ["sunucu1", "a", "_x", "9", "Web-01", "db.prod", "a_b-c.d", String(repeating: "a", count: 64), "x.", "a.b.c"] {
            XCTAssertNil(SSHServerValidator.aliasIssue(alias), alias)
        }
    }

    func testRejectedAliases() {
        let bad = [
            "", String(repeating: "a", count: 65), ".gizli", "-o", "a..b", "..", "../ad", "a/b", "a b", " a", "a\n",
            "*", "a*", "$(id)", "`id`", "a;b", "a|b", "a&b", "a'b", "a\"b", "%n", "a%b", "ş", "sunucu🙂", "a#b", "~",
        ]
        for alias in bad {
            XCTAssertNotNil(SSHServerValidator.aliasIssue(alias), alias)
        }
    }

    func testReservedAliasesIgnoreCase() {
        for alias in ["localhost", "LOCALHOST", "LocalHost", "lOcAlHoSt"] {
            XCTAssertNotNil(SSHServerValidator.aliasIssue(alias), alias)
        }
        XCTAssertNil(SSHServerValidator.aliasIssue("localhost2"))
        XCTAssertNil(SSHServerValidator.aliasIssue("my-localhost"))
    }

    func testAliasLengthIsCountedInBytes() {
        XCTAssertNil(SSHServerValidator.aliasIssue(String(repeating: "x", count: SSHServerValidator.maxAliasBytes)))
        XCTAssertNotNil(SSHServerValidator.aliasIssue(String(repeating: "x", count: SSHServerValidator.maxAliasBytes + 1)))
    }

    // MARK: Adres

    func testValidHosts() {
        for host in ["sunucu1.example.com", "10.0.0.1", "::1", "fe80::1", "2001:db8::42", "::ffff:192.0.2.1", "localhost", "A-1.example.com"] {
            XCTAssertNil(SSHServerValidator.hostIssue(host), host)
        }
    }

    func testRejectedHosts() {
        let bad = [
            "", "-oProxyCommand=x", "-x.example.com", " sunucu", "sunucu ", "sun ucu", "sunucu\n", "sunucu\t", "a\u{7F}b",
            "fe80::1%en0", "a%b", "\"sunucu\"", "'sunucu'", "`id`", "[::1]", "::g", "1:2:3:4:5:6:7:8:9", ":::",
            "300.1.1.1", "a..b", "ex_ample.com", "örnek.com", "sunucu;id", "a/b", "u@sunucu", String(repeating: "a", count: 254),
        ]
        for host in bad {
            XCTAssertNotNil(SSHServerValidator.hostIssue(host), host)
        }
    }

    // MARK: Port ve kullanıcı

    func testPortRange() {
        for port in [1, 22, 2222, 65535] { XCTAssertNil(SSHServerValidator.portIssue(port), "\(port)") }
        for port in [0, -1, 65536, Int.max] { XCTAssertNotNil(SSHServerValidator.portIssue(port), "\(port)") }
    }

    func testValidUsernames() {
        for name in ["deneme", "root", "ad.soyad", "ad_soyad", "ad-soyad", "ad@alan.example.com", "u1", String(repeating: "u", count: 64)] {
            XCTAssertNil(SSHServerValidator.usernameIssue(name), name)
        }
    }

    func testRejectedUsernames() {
        let bad = [
            "", "-l", "-oProxyCommand=x", "a b", " a", "a\n", "a\r", "a\t", "a#b", "#a", "a%u", "%C", "a$b", "${HOME}",
            "a\"b", "a'b", "a\\b", "ALAN\\ad", "a/b", "a;b", "a=b", "ş", String(repeating: "u", count: 65),
        ]
        for name in bad {
            XCTAssertNotNil(SSHServerValidator.usernameIssue(name), name)
        }
    }

    // MARK: Sunucu anahtarı

    func testRealHostKeysFromSSHKeygenAreAccepted() throws {
        for (type, bits) in [("ed25519", nil), ("rsa", 2048), ("ecdsa", 256), ("ecdsa", 384), ("ecdsa", 521)] as [(String, Int?)] {
            let key = try SSHTestKeys.pair(type, bits: bits).publicLine
            XCTAssertNil(SSHServerValidator.hostKeyIssue(key), key)
        }
    }

    func testHostKeyLineFormat() throws {
        let key = try SSHTestKeys.pair("ed25519").publicLine
        let parts = key.split(separator: " ")
        let bad = [
            "", String(parts[0]), "\(key) yorum", "\(key) ", " \(key)", "\(parts[0])  \(parts[1])", "\(parts[0])\t\(parts[1])",
            "\(key)\n", "\(key)\nssh-ed25519 \(parts[1])", "sunucu1 \(key)", "[sunucu1]:22 \(key)", "\(parts[0]) \(parts[1])=",
            "\(parts[0]) \(parts[1].dropLast())", "\(parts[0]) !!!!", "@cert-authority \(key)",
        ]
        for item in bad {
            XCTAssertNotNil(SSHServerValidator.hostKeyIssue(item), item)
        }
    }

    func testUnknownTypesAreRejected() throws {
        let blob = try SSHTestKeys.pair("ed25519").publicLine.split(separator: " ")[1]
        for type in ["ssh-dss", "ssh-ed448", "SSH-ED25519", "sk-ssh-ed25519@openssh.com", "ssh-ed25519-cert-v01@openssh.com", "x"] {
            XCTAssertNotNil(SSHServerValidator.hostKeyIssue("\(type) \(blob)"), type)
        }
    }

    /// Base64 içindeki tür adı dışarıdaki türle aynı olmalı; yapı türe uymalı.
    func testInnerTypeMustMatchOuterType() throws {
        let ed25519Blob = try SSHTestKeys.pair("ed25519").publicLine.split(separator: " ")[1]
        let rsaBlob = try SSHTestKeys.pair("rsa", bits: 2048).publicLine.split(separator: " ")[1]
        let ecdsaBlob = try SSHTestKeys.pair("ecdsa", bits: 256).publicLine.split(separator: " ")[1]
        XCTAssertNotNil(SSHServerValidator.hostKeyIssue("ssh-rsa \(ed25519Blob)"))
        XCTAssertNotNil(SSHServerValidator.hostKeyIssue("ssh-ed25519 \(rsaBlob)"))
        XCTAssertNotNil(SSHServerValidator.hostKeyIssue("ecdsa-sha2-nistp384 \(ecdsaBlob)"))

        let key = (1...32).map { UInt8($0) }
        XCTAssertNil(SSHServerValidator.hostKeyIssue(line("ssh-ed25519", [Array("ssh-ed25519".utf8), key])))
        XCTAssertNotNil(SSHServerValidator.hostKeyIssue(line("ssh-ed25519", [Array("ssh-ed25519".utf8), Array(key.prefix(31))])), "kısa anahtar")
        XCTAssertNotNil(SSHServerValidator.hostKeyIssue(line("ssh-ed25519", [Array("ssh-ed25519".utf8), key, [1]])), "artık alan")
        XCTAssertNotNil(SSHServerValidator.hostKeyIssue("ssh-ed25519 " + Data(field(Array("ssh-ed25519".utf8)) + field(key) + [0]).base64EncodedString()), "artık bayt")
        XCTAssertNotNil(SSHServerValidator.hostKeyIssue("ssh-ed25519 " + Data([0, 0, 1, 0] + Array("ssh-ed25519".utf8)).base64EncodedString()), "uzunluk taşması")
        let point = [UInt8(4)] + [UInt8](repeating: 7, count: 64)
        XCTAssertNotNil(SSHServerValidator.hostKeyIssue(line("ecdsa-sha2-nistp256", [Array("ecdsa-sha2-nistp256".utf8), Array("nistp384".utf8), point])), "eğri adı")
        XCTAssertNil(SSHServerValidator.hostKeyIssue(line("ecdsa-sha2-nistp256", [Array("ecdsa-sha2-nistp256".utf8), Array("nistp256".utf8), point])))
        XCTAssertNotNil(SSHServerValidator.hostKeyIssue(line("ssh-rsa", [Array("ssh-rsa".utf8), [1, 0, 1], [UInt8](repeating: 0xC3, count: 64)])), "512 bit RSA")
    }

    func testHostKeyListRules() throws {
        let first = try SSHTestKeys.pair("ed25519").publicLine
        let second = try SSHTestKeys.pair("ecdsa", bits: 256).publicLine
        XCTAssertNil(SSHServerValidator.hostKeysIssue([]))
        XCTAssertNil(SSHServerValidator.hostKeysIssue([first, second]))
        XCTAssertNotNil(SSHServerValidator.hostKeysIssue([first, first]), "yinelenen anahtar")
        XCTAssertNotNil(SSHServerValidator.hostKeysIssue([first, "bozuk"]))
        let many = (0...SSHServerValidator.maxHostKeys).map { index in
            line("ssh-ed25519", [Array("ssh-ed25519".utf8), (0..<32).map { UInt8((index + $0) % 256) }])
        }
        XCTAssertNil(SSHServerValidator.hostKeysIssue(Array(many.prefix(SSHServerValidator.maxHostKeys))))
        XCTAssertNotNil(SSHServerValidator.hostKeysIssue(many))
    }

    // MARK: Özel anahtar

    func testRealPrivateKeysAreAccepted() throws {
        for (type, bits, pem) in [("ed25519", nil, false), ("rsa", 2048, true), ("ecdsa", 256, true), ("rsa", 2048, false)] as [(String, Int?, Bool)] {
            let key = try SSHTestKeys.pair(type, bits: bits, pem: pem).privateKey
            XCTAssertNil(SSHServerValidator.privateKeyIssue(Secret(key)), "\(type) pem=\(pem)")
            XCTAssertNil(SSHServerValidator.privateKeyIssue(Secret(key.replacingOccurrences(of: "\n", with: "\r\n"))), "CRLF \(type)")
            XCTAssertNil(SSHServerValidator.privateKeyIssue(Secret(key + "\n\n  ")), "sonda boşluk \(type)")
        }
    }

    func testRejectedPrivateKeys() throws {
        let key = try SSHTestKeys.pair("ed25519").privateKey
        let body = key.components(separatedBy: "\n").dropFirst().dropLast(2).joined(separator: "\n")
        let bad: [(String, String)] = [
            ("boş", ""),
            ("başta satır sonu", "\n" + key),
            ("başta boşluk", " " + key),
            ("yalnız gövde", body),
            ("son satırı yok", key.components(separatedBy: "\n").dropLast(2).joined(separator: "\n")),
            ("tür uyuşmuyor", key.replacingOccurrences(of: "END OPENSSH", with: "END RSA")),
            ("açık anahtar", try SSHTestKeys.pair("ed25519").publicLine),
            ("bilinmeyen tür", key.replacingOccurrences(of: "OPENSSH PRIVATE KEY", with: "PGP PRIVATE KEY BLOCK")),
            ("NUL", key.replacingOccurrences(of: "\n", with: "\n\u{0}", options: [], range: key.range(of: "\n"))),
            ("ASCII dışı", key.replacingOccurrences(of: "-----END", with: "ş\n-----END")),
            ("başlık satırı bitişik", key.replacingOccurrences(of: "KEY-----\n", with: "KEY-----", options: [], range: key.range(of: "KEY-----\n"))),
        ]
        for (name, value) in bad {
            XCTAssertNotNil(SSHServerValidator.privateKeyIssue(Secret(value)), name)
        }
    }

    func testPrivateKeySizeLimit() {
        let begin = "-----BEGIN OPENSSH PRIVATE KEY-----\n"
        let end = "\n-----END OPENSSH PRIVATE KEY-----\n"
        func key(totalBytes: Int) -> String {
            begin + String(repeating: "A", count: totalBytes - begin.utf8.count - end.utf8.count) + end
        }
        XCTAssertNil(SSHServerValidator.privateKeyIssue(Secret(key(totalBytes: SSHServerValidator.maxPrivateKeyBytes))))
        XCTAssertNotNil(SSHServerValidator.privateKeyIssue(Secret(key(totalBytes: SSHServerValidator.maxPrivateKeyBytes + 1))))
        XCTAssertEqual(SSHServerValidator.maxPrivateKeyBytes, 65536)
    }

    // MARK: Şifre ve anahtar parolası

    /// Sınır OpenSSH `readpass.c` askpass tamponundan gelir: 1024 baytlık tampona en çok 1023 bayt okunur,
    /// askpass şifreden sonra satır sonu yazar. 1022 bayt sığar, 1023 bayt sığmaz.
    func testPasswordLimitFollowsAskpassBuffer() {
        XCTAssertEqual(SSHServerValidator.maxPasswordBytes, 1022)
        XCTAssertNil(SSHServerValidator.passwordIssue(Secret(String(repeating: "a", count: 1022))))
        XCTAssertNotNil(SSHServerValidator.passwordIssue(Secret(String(repeating: "a", count: 1023))))
        // Bayt sayılır: "ş" iki bayttır.
        XCTAssertNil(SSHServerValidator.passwordIssue(Secret(String(repeating: "ş", count: 511))))
        XCTAssertNotNil(SSHServerValidator.passwordIssue(Secret(String(repeating: "ş", count: 511) + "a")))
    }

    func testPasswordAndPassphraseForbiddenBytes() {
        for value in ["", "a\nb", "a\rb", "a\u{0}b", "\n"] {
            XCTAssertNotNil(SSHServerValidator.passwordIssue(Secret(value)), value.debugDescription)
            XCTAssertNotNil(SSHServerValidator.passphraseIssue(Secret(value)), value.debugDescription)
        }
        for value in ["a", "şifre 1 2 3", "'\"`$(id)%n#", "\t"] {
            XCTAssertNil(SSHServerValidator.passwordIssue(Secret(value)), value)
            XCTAssertNil(SSHServerValidator.passphraseIssue(Secret(value)), value)
        }
        XCTAssertNotNil(SSHServerValidator.passphraseIssue(Secret(String(repeating: "a", count: 1023))))
    }

    func testCredentialChangesValidateOnlyNewSecrets() {
        XCTAssertEqual(SSHServerValidator.validate(SSHCredentialChanges(password: .keep, privateKey: .remove, passphrase: .keep)), [:])
        let errors = SSHServerValidator.validate(SSHCredentialChanges(
            password: .set(Secret("a\nb")), privateKey: .set(Secret("anahtar değil")), passphrase: .set(Secret(""))
        ))
        XCTAssertEqual(Set(errors.keys), [.password, .privateKey, .passphrase])
    }

    // MARK: İletiler

    func testMessagesAreShortTurkishWithoutValues() {
        let secret = "gizli-deger-4417"
        let issues = [
            SSHServerValidator.passwordIssue(Secret(secret + "\n")),
            SSHServerValidator.privateKeyIssue(Secret(secret)),
            SSHServerValidator.passphraseIssue(Secret(secret + "\r")),
        ]
        for issue in issues {
            let text = issue ?? ""
            XCTAssertFalse(text.isEmpty)
            XCTAssertFalse(text.contains(secret), text)
            XCTAssertLessThan(text.count, 120, text)
        }
    }
}
