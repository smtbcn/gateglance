import CryptoKit
import Foundation
import XCTest
@testable import GateGlanceCore
@testable import GateGlanceHelperCore

/// Yapıca geçerli ed25519 sunucu anahtarı satırı (hiçbir sunucuya ait değil). `seed` farklı anahtar verir.
func testHostKey(_ seed: UInt8 = 1) -> String {
    func field(_ bytes: [UInt8]) -> [UInt8] {
        let count = UInt32(bytes.count)
        return [UInt8(count >> 24), UInt8((count >> 16) & 0xFF), UInt8((count >> 8) & 0xFF), UInt8(count & 0xFF)] + bytes
    }
    let blob = field(Array("ssh-ed25519".utf8)) + field((0..<32).map { UInt8((Int(seed) * 37 + $0) % 256) })
    return "ssh-ed25519 " + Data(blob).base64EncodedString()
}

func sampleServer(
    id: UUID = UUID(), alias: String = "sunucu1", host: String = "sunucu1.example.com", port: Int = 22,
    username: String = "deneme", mode: SSHMode = .prompt, accessEnabled: Bool = true, hostKeys: [String] = []
) -> SSHServer {
    SSHServer(id: id, alias: alias, host: host, port: port, username: username, mode: mode, accessEnabled: accessEnabled, hostKeys: hostKeys)
}

/// Yardımcının SSH katmanı için test düzeni: geçici klasörde kasa, gerçek `HelperService`, kayıt tutan onay kapısı.
final class SSHHelperFixture {
    let root: TestRoot
    let vault: VaultStore
    let tunnel: TunnelController
    let gate: RecordingGate
    let service: HelperService

    init(gate: RecordingGate = RecordingGate()) throws {
        root = try TestRoot()
        self.gate = gate
        vault = VaultStore(paths: root.paths, keys: KeyManager(file: root.paths.keyFile, providers: [FileKeyProvider()]))
        tunnel = TunnelController(paths: root.paths, source: VaultProfileSource(vault: vault), scanner: StubScanner(), timings: .fast)
        service = HelperService(vault: vault, tunnel: tunnel, gate: gate)
    }

    func shutdown() async {
        gate.release()
        await tunnel.shutdown()
        XCTAssertEqual(root.cleanup(), [], "kalan süreç olmamalı")
    }

    /// Kasa dosyasının baytları (yoksa boş). Her yazma yeni rastgele nonce kullanır: aynı baytlar "yazılmadı" demektir.
    var vaultBytes: Data { (try? Data(contentsOf: root.paths.vaultFile)) ?? Data() }

    /// Kasanın anahtarla açılmış düz JSON içeriği.
    func plainVault() throws -> Data {
        let key = try KeyManager(file: root.paths.keyFile, providers: [FileKeyProvider()]).loadKey()
        let blob = vaultBytes.dropFirst(4)
        return try AES.GCM.open(try AES.GCM.SealedBox(combined: blob), using: key, authenticating: Data("GateGlance vault v1".utf8))
    }

    /// Düz JSON'daki `version` alanı.
    func plainVersion() throws -> Int? {
        let object = try JSONSerialization.jsonObject(with: plainVault()) as? [String: Any]
        return object?["version"] as? Int
    }
}

/// `body` bir `SSHServiceError` ile reddedilmeli; hatayı döndürür.
func sshRefusal(_ body: () async throws -> Void, file: StaticString = #filePath, line: UInt = #line) async -> SSHServiceError? {
    do {
        try await body()
        XCTFail("reddedilmeliydi", file: file, line: line)
        return nil
    } catch let error as SSHServiceError {
        return error
    } catch {
        XCTFail("beklenmeyen hata: \(error)", file: file, line: line)
        return nil
    }
}
