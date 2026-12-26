import CryptoKit
import Foundation
import GateGlanceCore

public enum SSHHostKeyScanError: Error, Equatable, Sendable {
    case invalidInput
    case unreachable
    case timeout

    public var message: String {
        switch self {
        case .invalidInput: return "Adres ya da port geçersiz."
        case .unreachable: return "Sunucuya ulaşılamadı ya da anahtar alınamadı. VPN açık mı?"
        case .timeout: return "Sunucu zamanında yanıt vermedi."
        }
    }
}

/// `ssh-keyscan` ile sunucunun anahtarlarını okur. Kaydetmez; onay penceresi SHA256 izini gösterir.
public enum SSHHostKeyScanner {
    public static func scan(
        host: String, port: Int, keyscanPath: String = "/usr/bin/ssh-keyscan", timeout: TimeInterval = 8
    ) async throws -> [SSHHostKey] {
        guard SSHConfigValues.isValidHost(host), SSHConfigValues.isValidPort(port) else { throw SSHHostKeyScanError.invalidInput }
        let arguments = ["-T", "5", "-p", String(port), "-t", "ed25519,ecdsa,rsa", "--", host]
        let environment = ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "LANG": "C"]
        let (process, _) = try ChildProcess.spawn(path: keyscanPath, arguments: arguments, environment: environment)
        guard await process.waitForExit(timeout: timeout) else {
            await process.terminate(grace: 1)
            throw SSHHostKeyScanError.timeout
        }
        let keys = parse(await process.output())
        guard !keys.isEmpty else { throw SSHHostKeyScanError.unreachable }
        return keys
    }

    /// `[adres]:port tür base64` satırları. Yorumlar, hatalar ve geçersiz anahtarlar atlanır; yinelenenler bir kez.
    public static func parse(_ output: String) -> [SSHHostKey] {
        var seen = Set<String>()
        var keys: [SSHHostKey] = []
        for raw in output.split(whereSeparator: \.isNewline) {
            let fields = raw.split(separator: " ", omittingEmptySubsequences: true)
            guard fields.count == 3, !raw.hasPrefix("#") else { continue }
            let line = "\(fields[1]) \(fields[2])"
            guard let parsed = try? SSHConfigValues.parseHostKey(line), seen.insert(line).inserted else { continue }
            keys.append(SSHHostKey(line: line, fingerprint: fingerprint(blob: parsed.blob)))
        }
        return keys
    }

    /// OpenSSH biçiminde iz: "SHA256:" + base64 (dolgusuz).
    public static func fingerprint(blob: Data) -> String {
        let digest = Data(SHA256.hash(data: blob)).base64EncodedString()
        return "SHA256:" + digest.replacingOccurrences(of: "=", with: "")
    }

    /// Kayıtlı anahtar satırının izi; satır geçersizse nil.
    public static func fingerprint(ofKeyLine line: String) -> String? {
        guard let parsed = try? SSHConfigValues.parseHostKey(line) else { return nil }
        return fingerprint(blob: parsed.blob)
    }
}
