import CryptoKit
import Darwin
import Foundation
import XCTest
@testable import GateGlanceCore
@testable import GateGlanceSSH

/// Uygulama içi ajan: yalnız izin verilen süreç kimlik listesi ve imza alır, başka her şey yanıtsız kapanır ya da
/// FAILURE alır; soket özel klasördedir ve kapatılınca silinir.
final class SSHKeyAgentTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = try makeShortTempDirectory("ggajan")
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    private func loadKey(_ generated: TestKeys.Generated) throws -> SSHPrivateKey {
        try SSHPrivateKey.loadResult(Secret(data: generated.privateKey), passphrase: nil).get()
    }

    private func makeAgent(_ key: SSHPrivateKey, name: String = "a") throws -> SSHKeyAgent {
        let directory = root.appendingPathComponent(name).path
        return try SSHKeyAgent(key: key, directory: directory, socketPath: directory + "/s")
    }

    private func environment(_ agent: SSHKeyAgent) -> [String: String] {
        ["SSH_AUTH_SOCK": agent.socketPath, "PATH": "/usr/bin:/bin", "HOME": root.path]
    }

    private func fingerprint(_ blob: Data) -> String {
        "SHA256:" + Data(SHA256.hash(data: blob)).base64EncodedString().replacingOccurrences(of: "=", with: "")
    }

    private func frame(_ payload: [UInt8]) -> [UInt8] {
        withUnsafeBytes(of: UInt32(payload.count).bigEndian, Array.init) + payload
    }

    private func signRequest(blob: Data, data: [UInt8], flags: UInt32) -> [UInt8] {
        [SSHKeyAgent.signRequest] + Array(TestKeys.wireString(blob)) + Array(TestKeys.wireString(Data(data)))
            + withUnsafeBytes(of: flags.bigEndian, Array.init)
    }

    // MARK: Gerçek istemciler

    func testOnlyTheAllowedProcessGetsTheIdentityList() async throws {
        let generated = try TestKeys.generate(type: "ed25519")
        let agent = try makeAgent(try loadKey(generated))
        defer { agent.stop() }

        // İzinli istemci, kabul başlamadan bağlanır: bağlantı kuyrukta bekler, ssh'ın kaydıyla yarış olmaz.
        let allowed = try ChildProcess.spawn(path: "/usr/bin/ssh-add", arguments: ["-l"], environment: environment(agent)).process
        try await Task.sleep(for: .milliseconds(100))
        agent.allow(allowed.identity)
        let finished = await allowed.waitForExit(timeout: 10)
        XCTAssertTrue(finished)
        let listed = await allowed.output()
        XCTAssertEqual(allowed.exitCode, 0, listed)
        XCTAssertTrue(listed.contains(fingerprint(generated.publicBlob)), listed)

        // SSH_AUTH_SOCK'u bilen başka süreç hiçbir şey alamaz.
        let other = await Shell.runWithoutTerminal("/usr/bin/ssh-add", ["-l"], environment: environment(agent), timeout: 10)
        XCTAssertNotEqual(other.status, 0, other.output)
        XCTAssertFalse(other.output.contains(fingerprint(generated.publicBlob)), other.output)
        let otherSign = await Shell.runWithoutTerminal("/usr/bin/ssh-add", ["-T", writePublicKey(generated)],
                                                       environment: environment(agent), timeout: 10)
        XCTAssertNotEqual(otherSign.status, 0, otherSign.output)

        // Test sürecinin kendisi de: ham kimlik ve imza isteği yanıtsız kapanır.
        for request in [[SSHKeyAgent.requestIdentities], signRequest(blob: generated.publicBlob, data: [1, 2, 3], flags: 0)] {
            let raw = RawAgentClient.exchange(agent.socketPath, send: frame(request), timeout: 3)
            XCTAssertTrue(raw.reply.isEmpty)
            XCTAssertTrue(raw.closedByPeer)
        }
        let counts = agent.statistics
        XCTAssertEqual(counts.identityAnswers, 1)
        XCTAssertEqual(counts.signatures, 0)
        XCTAssertGreaterThanOrEqual(counts.rejectedPeers, 4)
    }

    func testAllowedProcessGetsAVerifiableSignature() async throws {
        for (type, bits) in [("ed25519", nil), ("ecdsa", 384), ("rsa", 2048)] as [(String, Int?)] {
            let generated = try TestKeys.generate(type: type, bits: bits)
            let agent = try makeAgent(try loadKey(generated), name: type)
            defer { agent.stop() }
            let publicKey = writePublicKey(generated)
            let data = root.appendingPathComponent("veri-\(type)")
            try Data("imzalanacak dosya".utf8).write(to: data)

            // ssh-keygen -Y sign, özel anahtar yerine açık anahtar verilince imzayı ajandan ister.
            let signer = try ChildProcess.spawn(path: "/usr/bin/ssh-keygen", arguments: ["-Y", "sign", "-n", "gg-test", "-f", publicKey, data.path],
                                                environment: environment(agent)).process
            agent.allow(signer.identity)
            let finished = await signer.waitForExit(timeout: 10)
            XCTAssertTrue(finished)
            let output = await signer.output()
            XCTAssertEqual(signer.exitCode, 0, "\(type): \(output)")
            let check = Shell.run("/usr/bin/ssh-keygen", ["-Y", "check-novalidate", "-n", "gg-test", "-s", data.path + ".sig"],
                                  environment: ["PATH": "/usr/bin:/bin", "HOME": root.path], input: try Data(contentsOf: data))
            XCTAssertEqual(check.status, 0, "\(type): \(check.output)")
            XCTAssertEqual(agent.statistics.signatures, 1, type)
        }
    }

    private func writePublicKey(_ generated: TestKeys.Generated) -> String {
        let path = root.appendingPathComponent("acik-\(UUID().uuidString.prefix(6)).pub").path
        FileManager.default.createFile(atPath: path, contents: Data((generated.publicLine + "\n").utf8))
        return path
    }

    // MARK: Protokol

    func testOnlyIdentityListAndSignAreAnswered() throws {
        let generated = try TestKeys.generate(type: "ed25519")
        let key = try loadKey(generated)
        let agent = try makeAgent(key)
        defer { agent.stop() }

        let identities = agent.handle([SSHKeyAgent.requestIdentities])
        let expected = [SSHKeyAgent.identitiesAnswer, 0, 0, 0, 1] + Array(TestKeys.wireString(generated.publicBlob)) + [0, 0, 0, 0]
        XCTAssertEqual(identities, expected, "tek kimlik, yorumsuz")

        let data: [UInt8] = Array("oturum verisi".utf8)
        let signed = agent.handle(signRequest(blob: generated.publicBlob, data: data, flags: 0))
        XCTAssertEqual(signed.first, SSHKeyAgent.signResponse)
        let signature = Data(signed.dropFirst(5))
        XCTAssertTrue(SignatureCheck.verify(signature: Array(signature), publicBlob: generated.publicBlob, data: Data(data)).valid)

        let other = try TestKeys.generate(type: "ed25519")
        let refused: [(String, [UInt8])] = [
            ("boş", []),
            ("fazladan baytlı liste", [SSHKeyAgent.requestIdentities, 0]),
            ("başka anahtar", signRequest(blob: other.publicBlob, data: data, flags: 0)),
            ("kesik imza isteği", Array(signRequest(blob: generated.publicBlob, data: data, flags: 0).dropLast(2))),
            ("artık baytlı imza isteği", signRequest(blob: generated.publicBlob, data: data, flags: 0) + [0]),
            ("kocaman uzunluk", [SSHKeyAgent.signRequest, 0xff, 0xff, 0xff, 0xff]),
            ("anahtar ekleme", [17] + Array(TestKeys.wireString("ssh-ed25519"))),
            ("anahtar silme", [18] + Array(TestKeys.wireString(generated.publicBlob))),
            ("hepsini silme", [19]),
            ("kilit", [22] + Array(TestKeys.wireString("parola"))),
            ("kilit açma", [23] + Array(TestKeys.wireString("parola"))),
            ("kısıtlı ekleme", [25]),
            ("akıllı kart", [20]),
            ("eski sürüm 1 listesi", [1]),
            ("session-bind", [27] + Array(TestKeys.wireString("session-bind@openssh.com")) + Array(TestKeys.wireString(Data(repeating: 1, count: 40)))),
            ("sorgu uzantısı", [27] + Array(TestKeys.wireString("query"))),
        ]
        for (label, message) in refused {
            XCTAssertEqual(agent.handle(message), [SSHKeyAgent.failure], label)
        }
        XCTAssertEqual(agent.statistics.failures, refused.count)

        agent.stop()
        XCTAssertTrue(key.isWiped, "kapanınca anahtar bırakılır")
        XCTAssertEqual(agent.handle([SSHKeyAgent.requestIdentities]), [SSHKeyAgent.failure])
        XCTAssertEqual(agent.handle(signRequest(blob: generated.publicBlob, data: data, flags: 0)), [SSHKeyAgent.failure])
    }

    func testRSASignRequestWithoutSHA2FlagIsRefused() throws {
        let generated = try TestKeys.generate(type: "rsa", bits: 2048)
        let agent = try makeAgent(try loadKey(generated))
        defer { agent.stop() }
        XCTAssertEqual(agent.handle(signRequest(blob: generated.publicBlob, data: [1], flags: 0)), [SSHKeyAgent.failure], "ssh-rsa (SHA-1) yok")
        let reply = agent.handle(signRequest(blob: generated.publicBlob, data: [1], flags: SSHPrivateKey.flagRSASHA256))
        XCTAssertEqual(reply.first, SSHKeyAgent.signResponse)
        XCTAssertEqual(SignatureCheck.verify(signature: Array(reply.dropFirst(5)), publicBlob: generated.publicBlob, data: Data([1])).algorithm,
                       "rsa-sha2-256")
    }

    // MARK: Çerçeve ve bağlantı

    /// Test süreci kendine izin verir: çerçeve kuralları ham soketle sınanır.
    private func selfAllowedAgent() throws -> (SSHKeyAgent, TestKeys.Generated) {
        let generated = try TestKeys.generate(type: "ed25519")
        let agent = try makeAgent(try loadKey(generated))
        agent.allow(try XCTUnwrap(ProcessInfoReader.identity(of: getpid())))
        return (agent, generated)
    }

    func testFramingLimitsCloseTheConnection() throws {
        let (agent, generated) = try selfAllowedAgent()
        defer { agent.stop() }
        let list = frame([SSHKeyAgent.requestIdentities])

        let pipelined = RawAgentClient.exchange(agent.socketPath, send: list + list, until: 2 * (4 + 5 + 4 + generated.publicBlob.count + 4), timeout: 3)
        XCTAssertEqual(pipelined.reply.count, 2 * (4 + 5 + 4 + generated.publicBlob.count + 4), "arka arkaya iki istek, iki yanıt")

        let oversized = withUnsafeBytes(of: UInt32(SSHKeyAgent.maxMessageBytes + 1).bigEndian, Array.init) + [SSHKeyAgent.requestIdentities]
        for (label, bytes) in [("sınırı aşan uzunluk", oversized), ("sıfır uzunluk", [0, 0, 0, 0]),
                               ("en büyük uzunluk", [0xff, 0xff, 0xff, 0xff, SSHKeyAgent.requestIdentities])] as [(String, [UInt8])] {
            let result = RawAgentClient.exchange(agent.socketPath, send: bytes, timeout: 3)
            XCTAssertTrue(result.reply.isEmpty, label)
            XCTAssertTrue(result.closedByPeer, label)
            XCTAssertLessThan(result.seconds, 2, label)
        }
    }

    func testStopRemovesSocketAndCutsOpenConnections() async throws {
        let (agent, _) = try selfAllowedAgent()
        let directory = (agent.socketPath as NSString).deletingLastPathComponent
        let directoryInfo = try XCTUnwrap(PrivateFiles.lstatInfo(directory))
        XCTAssertEqual(directoryInfo.st_mode & 0o777, 0o700)
        let socketInfo = try XCTUnwrap(PrivateFiles.lstatInfo(agent.socketPath))
        XCTAssertEqual(socketInfo.st_mode & S_IFMT, S_IFSOCK)
        XCTAssertEqual(socketInfo.st_mode & 0o777, 0o600)
        XCTAssertEqual(socketInfo.st_uid, getuid())

        // Hiç yazmayan bağlantı açıkken kapat: bağlantı hemen kesilir.
        let waiting = Task.detached { RawAgentClient.exchange(agent.socketPath, send: [], timeout: 5) }
        try await Task.sleep(for: .milliseconds(200))
        agent.stop()
        let result = await waiting.value
        XCTAssertTrue(result.closedByPeer)
        XCTAssertLessThan(result.seconds, 2)

        XCTAssertNil(PrivateFiles.lstatInfo(agent.socketPath))
        XCTAssertNil(PrivateFiles.lstatInfo(directory))
        agent.stop()
        let after = RawAgentClient.exchange(agent.socketPath, send: frame([SSHKeyAgent.requestIdentities]), timeout: 1)
        XCTAssertTrue(after.reply.isEmpty)
    }

    func testRefusesExistingDirectoryAndLongPath() throws {
        let key = try loadKey(try TestKeys.generate(type: "ed25519"))
        let existing = root.appendingPathComponent("var")
        try FileManager.default.createDirectory(at: existing, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        XCTAssertThrowsError(try SSHKeyAgent(key: key, directory: existing.path, socketPath: existing.path + "/s")) { error in
            XCTAssertEqual(error as? SSHKeyAgent.StartError, .directory)
        }
        XCTAssertNotNil(PrivateFiles.lstatInfo(existing.path), "başkasının klasörü silinmez")
        let long = root.appendingPathComponent(String(repeating: "u", count: 120)).path
        XCTAssertThrowsError(try SSHKeyAgent(key: key, directory: long, socketPath: long + "/s")) { error in
            XCTAssertEqual(error as? SSHKeyAgent.StartError, .pathTooLong)
        }
        XCTAssertNil(PrivateFiles.lstatInfo(long))
    }
}

/// İkili güvenli ham istemci: bağlanır, yollar, `until` bayt gelene, karşı taraf kapatana ya da süre dolana kadar okur.
enum RawAgentClient {
    static func exchange(_ path: String, send bytes: [UInt8], until expected: Int = .max,
                         timeout: TimeInterval) -> (reply: [UInt8], closedByPeer: Bool, seconds: TimeInterval) {
        let start = Date()
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        defer { close(fd) }
        var one: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
        var address = UnixSocketTools.address(path)
        let connected = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        guard connected == 0 else { return ([], true, 0) }
        if !bytes.isEmpty { _ = bytes.withUnsafeBytes { write(fd, $0.baseAddress, $0.count) } }
        var reply: [UInt8] = []
        var buffer = [UInt8](repeating: 0, count: 4096)
        while reply.count < expected {
            let remaining = timeout - Date().timeIntervalSince(start)
            guard remaining > 0 else { return (reply, false, Date().timeIntervalSince(start)) }
            var poller = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            guard poll(&poller, 1, Int32(remaining * 1000)) == 1 else { continue }
            let count = buffer.withUnsafeMutableBytes { read(fd, $0.baseAddress, $0.count) }
            if count <= 0 { return (reply, true, Date().timeIntervalSince(start)) }
            reply.append(contentsOf: buffer[0..<count])
        }
        return (reply, false, Date().timeIntervalSince(start))
    }
}
