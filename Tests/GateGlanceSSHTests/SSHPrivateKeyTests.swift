import CryptoKit
import Foundation
import XCTest
@testable import GateGlanceCore
@testable import GateGlanceSSH

/// Özel anahtarın uygulamada açılması: ssh-keygen'in çalışma anında ürettiği anahtarlar, desteklenmeyen biçimlerin
/// iletileri, bozuk/kesik/kocaman girdiler. Parolalı anahtarlar az turla (`-a 4`) üretilir; test süresi kısa kalsın.
final class SSHPrivateKeyTests: XCTestCase {
    private let passphrase = "gg-test-parola-" + UUID().uuidString.prefix(8)
    private let message = Data("imzalanacak veri".utf8)

    private func load(_ data: Data, passphrase: String? = nil) -> Result<SSHPrivateKey, SSHKeyLoadError> {
        SSHPrivateKey.loadResult(Secret(data: data), passphrase: passphrase.map { Secret($0) })
    }

    private func assertSigns(_ key: SSHPrivateKey, publicBlob: Data, flags: UInt32 = SSHPrivateKey.flagRSASHA512,
                             _ label: String, file: StaticString = #filePath, line: UInt = #line) {
        guard let signature = key.sign(message, flags: flags) else { return XCTFail("\(label): imza yok", file: file, line: line) }
        let check = SignatureCheck.verify(signature: signature, publicBlob: publicBlob, data: message)
        XCTAssertTrue(check.valid, "\(label): \(check.algorithm) imzası doğrulanmadı", file: file, line: line)
    }

    func testOpenSSHKeysOfEveryTypeAndCipherLoadAndSign() throws {
        let cases: [(String, TestKeys.Generated, String?)] = [
            ("ed25519", try TestKeys.generate(type: "ed25519"), nil),
            ("ecdsa-256", try TestKeys.generate(type: "ecdsa", bits: 256), nil),
            ("ecdsa-384", try TestKeys.generate(type: "ecdsa", bits: 384), nil),
            ("ecdsa-521", try TestKeys.generate(type: "ecdsa", bits: 521), nil),
            ("rsa-2048", try TestKeys.generate(type: "rsa", bits: 2048), nil),
            ("ed25519 aes256-ctr", try TestKeys.generate(type: "ed25519", passphrase: passphrase, rounds: 4), passphrase),
            ("ed25519 aes256-cbc", try TestKeys.generate(type: "ed25519", passphrase: passphrase, cipher: "aes256-cbc", rounds: 4), passphrase),
            ("ed25519 aes256-gcm", try TestKeys.generate(type: "ed25519", passphrase: passphrase, cipher: "aes256-gcm@openssh.com", rounds: 4), passphrase),
            ("ecdsa-384 aes128-ctr", try TestKeys.generate(type: "ecdsa", bits: 384, passphrase: passphrase, cipher: "aes128-ctr", rounds: 2), passphrase),
            ("rsa-2048 aes128-gcm", try TestKeys.generate(type: "rsa", bits: 2048, passphrase: passphrase, cipher: "aes128-gcm@openssh.com", rounds: 2), passphrase),
        ]
        for (label, generated, pass) in cases {
            XCTAssertEqual(SSHKeyFile.check(generated.privateKey), .ok, "\(label): kaydetme denetimi kabul eder")
            switch load(generated.privateKey, passphrase: pass) {
            case .success(let key):
                XCTAssertEqual(Data(key.publicBlob), generated.publicBlob, "\(label): açık anahtar ssh-keygen'inkiyle aynı")
                assertSigns(key, publicBlob: generated.publicBlob, label)
            case .failure(let error):
                XCTFail("\(label): \(error)")
            }
        }
    }

    func testPEMFormatsLoadAndSign() throws {
        let cases: [(String, TestKeys.Generated)] = [
            ("rsa PKCS#1", try TestKeys.generate(type: "rsa", bits: 2048, format: "PEM")),
            ("rsa PKCS#8", try TestKeys.generate(type: "rsa", bits: 2048, format: "PKCS8")),
            ("ecdsa SEC1", try TestKeys.generate(type: "ecdsa", bits: 384, format: "PEM")),
            ("ecdsa PKCS#8", try TestKeys.generate(type: "ecdsa", bits: 256, format: "PKCS8")),
        ]
        for (label, generated) in cases {
            XCTAssertEqual(SSHKeyFile.check(generated.privateKey), .ok, label)
            switch load(generated.privateKey) {
            case .success(let key):
                XCTAssertEqual(Data(key.publicBlob), generated.publicBlob, label)
                assertSigns(key, publicBlob: generated.publicBlob, label)
            case .failure(let error):
                XCTFail("\(label): \(error)")
            }
        }
        // Buradaki ssh-keygen EC PEM'i açık eğri parametreleriyle yazar; eğri adlı (OID) biçim CryptoKit'ten kurulur.
        let p384 = P384.Signing.PrivateKey()
        let p384Blob = TestKeys.wireString("ecdsa-sha2-nistp384") + TestKeys.wireString("nistp384") + TestKeys.wireString(p384.publicKey.x963Representation)
        guard case .success(let namedPKCS8) = load(Data(p384.pemRepresentation.utf8)) else { return XCTFail("eğri adlı PKCS#8") }
        XCTAssertEqual(Data(namedPKCS8.publicBlob), p384Blob)
        let p256 = P256.Signing.PrivateKey()
        let point = p256.publicKey.x963Representation
        let sec1 = Data([0x30, 0x77, 0x02, 0x01, 0x01, 0x04, 0x20]) + p256.rawRepresentation
            + Data([0xa0, 0x0a, 0x06, 0x08, 0x2a, 0x86, 0x48, 0xce, 0x3d, 0x03, 0x01, 0x07, 0xa1, 0x44, 0x03, 0x42, 0x00]) + point
        let p256Blob = TestKeys.wireString("ecdsa-sha2-nistp256") + TestKeys.wireString("nistp256") + TestKeys.wireString(point)
        guard case .success(let namedSEC1) = load(TestKeys.armor(sec1, label: "EC PRIVATE KEY")) else { return XCTFail("eğri adlı SEC1") }
        XCTAssertEqual(Data(namedSEC1.publicBlob), p256Blob)
        assertSigns(namedSEC1, publicBlob: p256Blob, "eğri adlı SEC1")
        // Açık anahtarı başka anahtarınki olan SEC1 açılmaz.
        let other = P256.Signing.PrivateKey().publicKey.x963Representation
        let mismatched = sec1.prefix(sec1.count - point.count) + other
        guard case .failure(.corrupt) = load(TestKeys.armor(mismatched, label: "EC PRIVATE KEY")) else { return XCTFail("uyuşmayan nokta") }

        // ssh-keygen ed25519 PKCS#8 yazamıyor: CryptoKit anahtarından elle kurulur.
        let reference = Curve25519.Signing.PrivateKey()
        let der = Data([0x30, 0x2e, 0x02, 0x01, 0x00, 0x30, 0x05, 0x06, 0x03, 0x2b, 0x65, 0x70, 0x04, 0x22, 0x04, 0x20]) + reference.rawRepresentation
        let pem = TestKeys.armor(der, label: "PRIVATE KEY")
        guard case .success(let key) = load(pem) else { return XCTFail("ed25519 PKCS#8") }
        let expected = TestKeys.wireString("ssh-ed25519") + TestKeys.wireString(reference.publicKey.rawRepresentation)
        XCTAssertEqual(Data(key.publicBlob), expected)
        assertSigns(key, publicBlob: expected, "ed25519 PKCS#8")
    }

    func testWrongOrMissingPassphrase() throws {
        for cipher in ["aes256-ctr", "aes256-cbc", "aes256-gcm@openssh.com"] {
            let generated = try TestKeys.generate(type: "ed25519", passphrase: passphrase, cipher: cipher, rounds: 2)
            for (label, pass) in [("yanlış", "yanlis-parola"), ("eksik", nil), ("boş", "")] as [(String, String?)] {
                guard case .failure(let error) = load(generated.privateKey, passphrase: pass) else { return XCTFail("\(cipher) \(label)") }
                XCTAssertEqual(error, .wrongPassphrase, "\(cipher) \(label)")
            }
        }
    }

    func testRSASignatureFlagsNeverUseSHA1() throws {
        let generated = try TestKeys.generate(type: "rsa", bits: 2048)
        guard case .success(let key) = load(generated.privateKey) else { return XCTFail("açılamadı") }
        XCTAssertNil(key.sign(message, flags: 0), "bayraksız istek ssh-rsa (SHA-1) olurdu")
        for (flags, name) in [(SSHPrivateKey.flagRSASHA256, "rsa-sha2-256"), (SSHPrivateKey.flagRSASHA512, "rsa-sha2-512"),
                              (SSHPrivateKey.flagRSASHA256 | SSHPrivateKey.flagRSASHA512, "rsa-sha2-512")] {
            let signature = try XCTUnwrap(key.sign(message, flags: flags))
            let check = SignatureCheck.verify(signature: signature, publicBlob: generated.publicBlob, data: message)
            XCTAssertEqual(check.algorithm, name)
            XCTAssertTrue(check.valid, name)
        }
        key.wipe()
        XCTAssertTrue(key.isWiped)
        XCTAssertNil(key.sign(message, flags: SSHPrivateKey.flagRSASHA512), "bırakılan anahtar imza atmaz")
    }

    // MARK: Desteklenmeyen biçimler

    private func ed25519PublicBlob() -> Data {
        TestKeys.wireString("ssh-ed25519") + TestKeys.wireString(Data(repeating: 7, count: 32))
    }

    func testUnsupportedFormatsExplainWithoutAskingForPassphrase() throws {
        let legacyPEM = try TestKeys.generate(type: "rsa", bits: 2048, passphrase: passphrase, format: "PEM")
        let encryptedPKCS8 = try TestKeys.generate(type: "ecdsa", passphrase: passphrase, format: "PKCS8")
        let chacha = try TestKeys.generate(type: "ed25519", passphrase: passphrase, cipher: "chacha20-poly1305@openssh.com", rounds: 2)
        var highRounds = Data()
        highRounds.append(TestKeys.wireString(Data(repeating: 1, count: 16)))
        highRounds.append(contentsOf: withUnsafeBytes(of: UInt32.max.bigEndian, Array.init))
        let sections = Data(repeating: 0, count: 32)
        let cases: [(String, Data, String)] = [
            ("şifreli eski PEM", legacyPEM.privateKey, "ssh-keygen -p"),
            ("şifreli PKCS#8", encryptedPKCS8.privateKey, "ssh-keygen -p"),
            ("DSA PEM", TestKeys.armor(Data([0x30, 0x03, 0x02, 0x01, 0x00]), label: "DSA PRIVATE KEY"), "DSA"),
            ("DSA OpenSSH", TestKeys.armor(TestKeys.openSSHContainer(publicBlob: TestKeys.wireString("ssh-dss") + Data(repeating: 1, count: 40),
                                                                     privateSection: sections), label: "OPENSSH PRIVATE KEY"), "DSA"),
            ("sk-ed25519", TestKeys.armor(TestKeys.openSSHContainer(publicBlob: TestKeys.wireString("sk-ssh-ed25519@openssh.com") + Data(repeating: 1, count: 40),
                                                                    privateSection: sections), label: "OPENSSH PRIVATE KEY"), "sk-"),
            ("chacha20 şifreli", chacha.privateKey, "ssh-keygen -p -Z"),
            ("aşırı KDF turu", TestKeys.armor(TestKeys.openSSHContainer(cipher: "aes256-ctr", kdf: "bcrypt", kdfOptions: highRounds,
                                                                        publicBlob: ed25519PublicBlob(), privateSection: sections), label: "OPENSSH PRIVATE KEY"), "ssh-keygen -p -a"),
            ("iki anahtar", TestKeys.armor(TestKeys.openSSHContainer(keyCount: 2, publicBlob: ed25519PublicBlob(), privateSection: sections),
                                           label: "OPENSSH PRIVATE KEY"), "birden fazla"),
            ("PuTTY", Data("PuTTY-User-Key-File-3: ssh-ed25519\nEncryption: none\n".utf8), "PuTTYgen"),
        ]
        for (label, data, hint) in cases {
            let start = Date()
            switch load(data, passphrase: nil) {
            case .success:
                XCTFail("\(label): açılmamalıydı")
            case .failure(let error):
                guard case .unsupported(let text) = error else { XCTFail("\(label): \(error)"); continue }
                XCTAssertTrue(text.contains(hint), "\(label): \(text)")
                XCTAssertTrue(text.hasSuffix("."), text)
            }
            XCTAssertLessThan(Date().timeIntervalSince(start), 0.5, "\(label): KDF çalışmadan reddedilir")
            XCTAssertEqual(SSHKeyFile.check(data), .unsupported, "\(label): kaydetme denetimi de reddeder")
        }
        XCTAssertTrue(SSHKeyFileCheck.unsupported.message?.contains("ssh-keygen -p") == true)
    }

    // MARK: Bozuk girdi

    func testTruncatedFlippedAndHugeInputsFailSafely() throws {
        let plain = try TestKeys.generate(type: "ed25519")
        let encrypted = try TestKeys.generate(type: "ed25519", passphrase: passphrase, rounds: 1)
        let rsa = try TestKeys.generate(type: "rsa", bits: 2048, format: "PEM")
        let start = Date()

        // Her uzunlukta kesilmiş kabuk.
        let blob = TestKeys.dearmor(plain.privateKey)
        for length in 0..<blob.count {
            let truncated = TestKeys.armor(blob.prefix(length), label: "OPENSSH PRIVATE KEY")
            if case .success = load(truncated) { XCTFail("kesik (\(length)) açıldı") }
        }
        let der = TestKeys.dearmor(rsa.privateKey)
        for length in stride(from: 0, to: der.count, by: 7) {
            if case .success = load(TestKeys.armor(der.prefix(length), label: "RSA PRIVATE KEY")) { XCTFail("kesik DER (\(length)) açıldı") }
        }

        // Rastgele bayt değişiklikleri: çökme yok; açılırsa açık anahtar aynı kalır (yorum baytı değişmiş olabilir).
        var generator = SystemRandomNumberGenerator()
        for _ in 0..<300 {
            var mutated = blob
            let index = Int.random(in: 0..<mutated.count, using: &generator)
            mutated[index] ^= UInt8.random(in: 1...255, using: &generator)
            if case .success(let key) = load(TestKeys.armor(mutated, label: "OPENSSH PRIVATE KEY")) {
                XCTAssertEqual(Data(key.publicBlob), plain.publicBlob)
            }
        }

        // Uzunluk alanlarına kocaman değerler.
        func patched(_ base: Data, at offset: Int, _ value: UInt32) -> Data {
            var copy = base
            copy.replaceSubrange(offset..<(offset + 4), with: withUnsafeBytes(of: value.bigEndian, Array.init))
            return TestKeys.armor(copy, label: "OPENSSH PRIVATE KEY")
        }
        let cipherLengthOffset = 15
        for value in [UInt32.max, 0x7fff_ffff, 0x0100_0000, 65] {
            if case .success = load(patched(blob, at: cipherLengthOffset, value)) { XCTFail("şifre adı uzunluğu \(value)") }
        }
        // Şifreli anahtarda tuz uzunluğu ve tur: kdfoptions = string tuz (16) + u32 tur.
        let encryptedBlob = TestKeys.dearmor(encrypted.privateKey)
        let kdfOptionsOffset = 15 + 4 + 10 + 4 + 6 + 4  // "aes256-ctr", "bcrypt"
        let roundsOffset = kdfOptionsOffset + 4 + 16
        guard case .failure(.unsupported) = load(patched(encryptedBlob, at: roundsOffset, UInt32.max), passphrase: passphrase) else {
            return XCTFail("tur sınırı")
        }
        guard case .failure(.corrupt) = load(patched(encryptedBlob, at: roundsOffset, 0), passphrase: passphrase) else { return XCTFail("tur 0") }
        if case .success = load(patched(encryptedBlob, at: kdfOptionsOffset, UInt32.max), passphrase: passphrase) { XCTFail("kdfoptions uzunluğu") }
        if case .success = load(patched(encryptedBlob, at: kdfOptionsOffset + 4, 0x00ff_ffff), passphrase: passphrase) { XCTFail("tuz uzunluğu") }
        // Anahtar sayısı ve açık anahtar uzunluğu.
        let keyCountOffset = 15 + 4 + 4 + 4 + 4 + 4  // "none", "none", ""
        guard case .failure(.unsupported) = load(patched(blob, at: keyCountOffset, UInt32.max)) else { return XCTFail("anahtar sayısı") }
        guard case .failure(.corrupt) = load(patched(blob, at: keyCountOffset, 0)) else { return XCTFail("anahtar sayısı 0") }
        guard case .failure(.corrupt) = load(patched(blob, at: keyCountOffset + 4, UInt32.max)) else { return XCTFail("açık anahtar uzunluğu") }

        // DER: dört bayttan uzun uzunluk alanı, belirsiz uzunluk, eksi sayı.
        for bytes in [[0x30, 0x85, 0xff, 0xff, 0xff, 0xff, 0xff], [0x30, 0x80, 0x02, 0x01, 0x00, 0x00, 0x00],
                      [0x30, 0x84, 0xff, 0xff, 0xff, 0xff], [0x30, 0x06, 0x02, 0x01, 0x00, 0x02, 0x01, 0xff]] as [[UInt8]] {
            if case .success = load(TestKeys.armor(Data(bytes), label: "RSA PRIVATE KEY")) { XCTFail("\(bytes)") }
        }

        // Boş, çöp, kocaman, bozuk base64, kapanmayan PEM.
        let garbage: [Data] = [
            Data(), Data("merhaba".utf8), Data(repeating: 0x41, count: 2 << 20),
            Data("-----BEGIN OPENSSH PRIVATE KEY-----\n@@@@\n-----END OPENSSH PRIVATE KEY-----\n".utf8),
            Data("-----BEGIN OPENSSH PRIVATE KEY-----\nAAAA\n".utf8),
            Data("-----BEGIN OPENSSH PRIVATE KEY-----\nAAA=A\n-----END OPENSSH PRIVATE KEY-----\n".utf8),
        ]
        for data in garbage {
            guard case .failure(.corrupt) = load(data) else { return XCTFail("çöp girdi \(data.count) bayt") }
        }
        XCTAssertLessThan(Date().timeIntervalSince(start), 15)
    }

    func testCorruptKeyIsNotMistakenForWrongPassphrase() throws {
        // Açık anahtarı başka anahtarınkiyle değiştirilmiş şifresiz kabuk: tutarsız, "bozuk".
        let first = try TestKeys.generate(type: "ed25519")
        let second = try TestKeys.generate(type: "ed25519")
        let blob = TestKeys.dearmor(first.privateKey)
        let range = try XCTUnwrap(blob.range(of: first.publicBlob))
        var swapped = blob
        swapped.replaceSubrange(range, with: second.publicBlob)
        guard case .failure(let error) = load(TestKeys.armor(swapped, label: "OPENSSH PRIVATE KEY")) else { return XCTFail("açıldı") }
        XCTAssertEqual(error, .corrupt)
        XCTAssertTrue(error.message.contains("bozuk"))
    }
}
