import Foundation
import XCTest
@testable import GateGlanceCore
@testable import GateGlanceSSH

/// bcrypt_pbkdf: OpenBSD'nin bilinen değerleri ve parametre sınırları. Gerçek anahtarlarla doğrulama
/// `SSHPrivateKeyTests` içinde (ssh-keygen'in ürettiği parolalı anahtarlar).
final class BcryptPBKDFTests: XCTestCase {
    private func derive(_ password: [UInt8], _ salt: [UInt8], rounds: Int, length: Int) throws -> [UInt8] {
        var key = [UInt8](repeating: 0, count: length)
        try password.withUnsafeBytes { pass in
            try salt.withUnsafeBytes { saltBytes in
                try key.withUnsafeMutableBytes { try BcryptPBKDF.derive(password: pass, salt: saltBytes, rounds: rounds, into: $0) }
            }
        }
        return key
    }

    private func hex(_ text: String) -> [UInt8] {
        var bytes: [UInt8] = []
        var index = text.startIndex
        while index < text.endIndex {
            let next = text.index(index, offsetBy: 2)
            bytes.append(UInt8(text[index..<next], radix: 16)!)
            index = next
        }
        return bytes
    }

    /// OpenBSD regress değerleri (bcrypt_pbkdf'nin başka dillere taşınmış sürümlerinin de sınadığı küme).
    func testKnownVectors() throws {
        let vectors: [([UInt8], [UInt8], Int, String)] = [
            (Array("password".utf8), Array("salt".utf8), 4, "5bbf0cc293587f1c3635555c27796598d47e579071bf427e9d8fbe842aba34d9"),
            (Array("password".utf8), [0], 4, "c12b566235eee04c212598970a579a67"),
            ([0], Array("salt".utf8), 4, "6051be18c2f4f82cbf0efee5471b4bb9"),
            (Array("password\u{0}".utf8), Array("salt\u{0}".utf8), 4, "7410e44cf4fa07bfaac8a928b1727fac001375e7bf7384370f48efd121743050"),
        ]
        for (password, salt, rounds, expected) in vectors {
            XCTAssertEqual(try derive(password, salt, rounds: rounds, length: expected.count / 2), hex(expected), expected)
        }
    }

    func testInvalidParametersAreRejectedWithoutWork() {
        let cases: [(String, [UInt8], [UInt8], Int, Int)] = [
            ("tur 0", [1], [1], 0, 32),
            ("tur sınırın üstü", [1], [1], BcryptPBKDF.maxRounds + 1, 32),
            ("çok büyük tur", [1], [1], Int(UInt32.max), 32),
            ("boş parola", [], [1], 4, 32),
            ("boş tuz", [1], [], 4, 32),
            ("tuz çok uzun", [1], [UInt8](repeating: 1, count: BcryptPBKDF.maxSaltBytes + 1), 4, 32),
            ("anahtar 0", [1], [1], 4, 0),
            ("anahtar çok uzun", [1], [1], 4, BcryptPBKDF.maxKeyBytes + 1),
        ]
        let start = Date()
        for (label, password, salt, rounds, length) in cases {
            XCTAssertThrowsError(try derive(password, salt, rounds: rounds, length: length), label) {
                XCTAssertEqual($0 as? BcryptPBKDF.Failure, .invalidParameters, label)
            }
        }
        XCTAssertLessThan(Date().timeIntervalSince(start), 0.5, "reddedilen girdi KDF çalıştırmaz")
        XCTAssertEqual(BcryptPBKDF.maxRounds, SSHKeyFile.maxKDFRounds, "kaydetme denetimiyle aynı sınır")
    }
}
