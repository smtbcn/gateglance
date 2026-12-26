import Foundation
import XCTest

/// Test anahtarları `ssh-keygen` ile geçici klasörde üretilir ve hemen silinir; depoda özel anahtar yoktur.
/// `ssh-keygen` boş ortamla ve geçici `HOME` ile çalışır: `~/.ssh` okunmaz, yazılmaz.
enum SSHTestKeys {
    struct Pair {
        /// "tür base64" (yorum yok).
        let publicLine: String
        let privateKey: String
    }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var cache: [String: Pair] = [:]

    static func pair(_ type: String, bits: Int? = nil, pem: Bool = false) throws -> Pair {
        let key = "\(type)-\(bits ?? 0)-\(pem)"
        lock.lock()
        defer { lock.unlock() }
        if let cached = cache[key] { return cached }
        let pair = try generate(type, bits: bits, pem: pem)
        cache[key] = pair
        return pair
    }

    private static func generate(_ type: String, bits: Int?, pem: Bool) throws -> Pair {
        let directory = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("gg-ssh-keys-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("anahtar")
        var arguments = ["-q", "-t", type, "-N", "", "-C", "", "-f", file.path]
        if let bits { arguments += ["-b", String(bits)] }
        if pem { arguments += ["-m", "PEM"] }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/ssh-keygen")
        process.arguments = arguments
        process.environment = ["PATH": "/usr/bin:/bin", "HOME": directory.path]
        process.standardOutput = FileHandle(forWritingAtPath: "/dev/null")
        process.standardError = FileHandle(forWritingAtPath: "/dev/null")
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw XCTSkip("ssh-keygen çalışmadı (\(type))") }
        let publicText = try String(contentsOf: file.appendingPathExtension("pub"), encoding: .utf8)
        let fields = publicText.split(separator: " ")
        guard fields.count >= 2 else { throw XCTSkip("ssh-keygen çıktısı beklenmedik") }
        let privateKey = try String(contentsOf: file, encoding: .utf8)
        return Pair(publicLine: "\(fields[0]) \(fields[1])".trimmingCharacters(in: .whitespacesAndNewlines), privateKey: privateKey)
    }
}
