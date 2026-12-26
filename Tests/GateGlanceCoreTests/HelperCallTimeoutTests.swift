import Foundation
import XCTest
@testable import GateGlanceCore

/// Yanıtı geciktiren ya da hiç vermeyen sahte yardımcı (süreç içi anonim dinleyici). Gerçek yardımcıya dokunmaz.
private final class StallingHelper: NSObject, HelperXPC, @unchecked Sendable {
    enum Plan {
        case after(TimeInterval)
        case never
    }

    private let lock = NSLock()
    private var held: [(Data) -> Void] = []
    private var heldSecrets: [(Data, NSData?, NSData?, NSData?) -> Void] = []
    private var planner: @Sendable (_ call: String, _ authorized: Bool) -> Plan = { _, _ in .after(0) }

    func plan(_ planner: @escaping @Sendable (_ call: String, _ authorized: Bool) -> Plan) {
        lock.lock()
        self.planner = planner
        lock.unlock()
    }

    private func handle(_ call: String, authorized: Bool, ssh: Bool = false, _ reply: @escaping (Data) -> Void) {
        lock.lock()
        let plan = planner(call, authorized)
        lock.unlock()
        let payload = Self.payload(call, authorized: authorized, ssh: ssh)
        switch plan {
        case .never:
            lock.lock()
            held.append { _ in reply(payload) }
            lock.unlock()
        case .after(let delay):
            let box = UncheckedReply(reply: reply)
            DispatchQueue.global().asyncAfter(deadline: .now() + delay) { box.reply(payload) }
        }
    }

    /// Onaysız gelen onaylı işlem `authorizationRequired` alır; gerisi başarı.
    private static func payload(_ call: String, authorized: Bool, ssh: Bool) -> Data {
        let needsApproval: Set<String> = ["saveProfile", "setServerMode", "setServerAccess"]
        if needsApproval.contains(call), !authorized {
            let error = ssh ? WireError(ssh: .authorizationRequired) : WireError(.authorizationRequired)
            return try! JSONEncoder().encode(Reply<Empty>(error: error))
        }
        switch call {
        case "listProfiles": return try! JSONEncoder().encode(Reply<[WireProfileEntry]>(value: []))
        case "listServers": return try! JSONEncoder().encode(Reply<[SSHServerEntry]>(value: []))
        case "currentStatus", "refreshStatus": return try! JSONEncoder().encode(Reply(value: TunnelStatus.off))
        case "helperInfo": return try! JSONEncoder().encode(Reply(value: HelperInfo(vaultKey: .file)))
        default: return try! JSONEncoder().encode(Reply(value: Empty()))
        }
    }

    /// Süresi dolmuş isteklerin yanıtlarını şimdi verir (geç gelen yanıt).
    func releaseHeld() {
        lock.lock()
        let replies = held
        let secretReplies = heldSecrets
        held = []
        heldSecrets = []
        lock.unlock()
        for reply in replies { reply(Data()) }
        let ok = try! JSONEncoder().encode(Reply(value: Empty()))
        for reply in secretReplies {
            reply(ok, Secret("gec-gelen-sifre").wipingCopy(), nil, nil)
        }
    }

    var heldCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return held.count + heldSecrets.count
    }

    func listProfiles(reply: @escaping (Data) -> Void) { handle("listProfiles", authorized: false, reply) }
    func saveProfile(_ profile: Data, password: NSData?, authorization: Data?, reply: @escaping (Data) -> Void) {
        handle("saveProfile", authorized: authorization != nil, reply)
    }
    func deleteProfile(_ id: String, reply: @escaping (Data) -> Void) { handle("deleteProfile", authorized: false, reply) }
    func connect(_ id: String, reply: @escaping (Data) -> Void) { handle("connect", authorized: false, reply) }
    func disconnect(reply: @escaping (Data) -> Void) { handle("disconnect", authorized: false, reply) }
    func forceClose(reply: @escaping (Data) -> Void) { handle("forceClose", authorized: false, reply) }
    func currentStatus(reply: @escaping (Data) -> Void) { handle("currentStatus", authorized: false, reply) }
    func refreshStatus(reply: @escaping (Data) -> Void) { handle("refreshStatus", authorized: false, reply) }
    func helperInfo(reply: @escaping (Data) -> Void) { handle("helperInfo", authorized: false, reply) }
    func listServers(reply: @escaping (Data) -> Void) { handle("listServers", authorized: false, ssh: true, reply) }
    func saveServer(
        _ server: Data, changes: Data, password: NSData?, privateKey: NSData?, passphrase: NSData?,
        authorization: Data?, reply: @escaping (Data) -> Void
    ) {
        handle("saveServer", authorized: authorization != nil, ssh: true, reply)
    }
    func deleteServer(_ id: String, reply: @escaping (Data) -> Void) { handle("deleteServer", authorized: false, ssh: true, reply) }
    func setServerMode(_ id: String, mode: String, authorization: Data?, reply: @escaping (Data) -> Void) {
        handle("setServerMode", authorized: authorization != nil, ssh: true, reply)
    }
    func setServerAccess(_ id: String, enabled: Bool, authorization: Data?, reply: @escaping (Data) -> Void) {
        handle("setServerAccess", authorized: authorization != nil, ssh: true, reply)
    }
    func loginSecret(_ id: String, reply: @escaping (Data, NSData?, NSData?, NSData?) -> Void) {
        lock.lock()
        let plan = planner("loginSecret", false)
        lock.unlock()
        let ok = try! JSONEncoder().encode(Reply(value: Empty()))
        switch plan {
        case .never:
            lock.lock()
            heldSecrets.append(reply)
            lock.unlock()
        case .after(let delay):
            let box = UncheckedSecretReply(reply: reply)
            DispatchQueue.global().asyncAfter(deadline: .now() + delay) { box.reply(ok, Secret("sifre").wipingCopy(), nil, nil) }
        }
    }
}

private struct UncheckedReply: @unchecked Sendable { let reply: (Data) -> Void }
private struct UncheckedSecretReply: @unchecked Sendable { let reply: (Data, NSData?, NSData?, NSData?) -> Void }
private struct EndpointBox: @unchecked Sendable { let value: NSXPCListenerEndpoint }

private final class StallingListener: NSObject, NSXPCListenerDelegate {
    let helper: StallingHelper
    init(helper: StallingHelper) { self.helper = helper }

    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
        connection.exportedInterface = NSXPCInterface(with: HelperXPC.self)
        connection.exportedObject = helper
        connection.remoteObjectInterface = NSXPCInterface(with: HelperClientXPC.self)
        connection.resume()
        return true
    }
}

/// İstemci çağrılarının zaman aşımı: sıradan çağrı kısa, sistem onayı bekleyebilen çağrı uzun ama sonlu; süre dolunca
/// `helperUnavailable`, geç gelen yanıt çökme ya da ikinci devam üretmez (çift devam `CheckedContinuation`'ı düşürürdü).
final class HelperCallTimeoutTests: XCTestCase {
    private var listener: NSXPCListener!
    private var delegate: StallingListener!
    private var helper: StallingHelper!
    private var clients: [XPCVPNService] = []
    private let short = HelperCallTimeouts(ordinary: .milliseconds(200), approval: .seconds(5))

    override func setUp() {
        helper = StallingHelper()
        delegate = StallingListener(helper: helper)
        listener = NSXPCListener.anonymous()
        listener.delegate = delegate
        listener.resume()
    }

    override func tearDown() {
        helper.releaseHeld()
        for client in clients { client.invalidate() }
        listener.invalidate()
    }

    private func client(_ timeouts: HelperCallTimeouts, authorization: Data? = Data(count: 32)) -> XPCVPNService {
        let endpoint = EndpointBox(value: listener.endpoint)
        let client = XPCVPNService(
            makeConnection: { NSXPCConnection(listenerEndpoint: endpoint.value) },
            authorizationProvider: { authorization }, timeouts: timeouts
        )
        clients.append(client)
        return client
    }

    private func elapsed(_ body: () async throws -> Void) async -> (seconds: TimeInterval, error: Error?) {
        let start = Date()
        do {
            try await body()
            return (Date().timeIntervalSince(start), nil)
        } catch {
            return (Date().timeIntervalSince(start), error)
        }
    }

    func testStandardTimeoutsAreFinite() {
        XCTAssertEqual(HelperCallTimeouts.standard.ordinary, .seconds(10))
        XCTAssertEqual(HelperCallTimeouts.standard.approval, .seconds(300))
        XCTAssertEqual(HelperRegistrationClient.defaultTimeout, HelperCallTimeouts.standard.approval)
    }

    func testOrdinaryCallTimesOutAndLateReplyIsHarmless() async throws {
        helper.plan { call, _ in call == "listProfiles" ? .never : .after(0) }
        let client = client(short)
        let result = await elapsed { _ = try await client.profiles() }
        XCTAssertEqual(result.error as? VPNServiceError, .helperUnavailable)
        XCTAssertLessThan(result.seconds, 3, "yanıt vermeyen yardımcı çağıranı süresiz bekletmemeli")
        XCTAssertGreaterThanOrEqual(result.seconds, 0.15)
        XCTAssertEqual(helper.heldCount, 1)

        // Geç gelen yanıt: çökme, ikinci devam ya da yanlış çağrıya karışma yok; bağlantı kullanılmaya devam eder.
        helper.releaseHeld()
        try await Task.sleep(for: .milliseconds(200))
        try await client.connect(id: UUID())
        let info = await client.helperInfo()
        XCTAssertEqual(info, HelperInfo(vaultKey: .file))
    }

    func testEveryOrdinaryVPNCallIsBounded() async throws {
        helper.plan { _, _ in .never }
        let client = client(short)
        let start = Date()
        let errors: [VPNServiceError?] = [
            await refusal { _ = try await client.profiles() },
            await refusal { try await client.delete(id: UUID()) },
            await refusal { try await client.connect(id: UUID()) },
            await refusal { try await client.forceClose() },
        ]
        XCTAssertEqual(errors, Array(repeating: .helperUnavailable, count: 4))
        await client.disconnect()
        await client.refresh()
        let info = await client.helperInfo()
        XCTAssertNil(info)
        XCTAssertLessThan(Date().timeIntervalSince(start), 6)
    }

    /// Onaylı kayıt (dış biçimle giden) sistem onayını bekleyebilir: sıradan süreden uzun sürse de başarılı olur.
    func testApprovalCallWaitsLongerThanOrdinaryCalls() async throws {
        helper.plan { call, authorized in call == "saveProfile" && authorized ? .after(1.0) : .after(0) }
        let client = client(short)
        let result = await elapsed { try await client.save(sampleVPNProfile(), newPassword: Secret("yeni-sifre")) }
        XCTAssertNil(result.error)
        XCTAssertGreaterThanOrEqual(result.seconds, 1.0)
    }

    /// Uzun süre de sonludur.
    func testApprovalCallIsNotInfinite() async throws {
        helper.plan { call, authorized in call == "saveProfile" && authorized ? .never : .after(0) }
        let client = client(HelperCallTimeouts(ordinary: .milliseconds(200), approval: .milliseconds(600)))
        let result = await elapsed { try await client.save(sampleVPNProfile(), newPassword: Secret("yeni-sifre")) }
        XCTAssertEqual(result.error as? VPNServiceError, .helperUnavailable)
        XCTAssertGreaterThanOrEqual(result.seconds, 0.5)
        XCTAssertLessThan(result.seconds, 4)
        helper.releaseHeld()
        try await Task.sleep(for: .milliseconds(200))
    }

    func testSSHCallsAreBoundedAndLateSecretsAreDropped() async throws {
        helper.plan { _, _ in .never }
        let client = client(short)
        let start = Date()
        let errors: [SSHServiceError?] = [
            await sshRefusal { _ = try await client.servers() },
            await sshRefusal { _ = try await client.loginSecret(id: UUID()) },
            await sshRefusal { try await client.deleteServer(id: UUID()) },
            await sshRefusal {
                try await client.saveServer(sampleSSHServer(), credentials: SSHCredentialChanges(password: .set(Secret("s"))))
            },
        ]
        XCTAssertEqual(errors, Array(repeating: .helperUnavailable, count: 4))
        XCTAssertLessThan(Date().timeIntervalSince(start), 6)
        helper.releaseHeld()
        try await Task.sleep(for: .milliseconds(200))
        helper.plan { _, _ in .after(0) }
        let servers = try await client.servers()
        XCTAssertEqual(servers, [])
    }

    func testSSHApprovalCallsUseTheLongTimeout() async throws {
        helper.plan { call, authorized in authorized ? .after(1.0) : .after(0) }
        let client = client(short)
        let mode = await elapsed { try await client.setMode(id: UUID(), mode: .passwordless) }
        XCTAssertNil(mode.error)
        XCTAssertGreaterThanOrEqual(mode.seconds, 1.0)
        let access = await elapsed { try await client.setAccess(id: UUID(), enabled: true) }
        XCTAssertNil(access.error)
    }

    private func refusal(_ body: () async throws -> Void) async -> VPNServiceError? {
        do {
            try await body()
            return nil
        } catch {
            return error as? VPNServiceError
        }
    }

    private func sshRefusal(_ body: () async throws -> Void) async -> SSHServiceError? {
        do {
            try await body()
            return nil
        } catch {
            return error as? SSHServiceError
        }
    }
}

private func sampleVPNProfile() -> VPNProfile {
    VPNProfile(name: "Ofis", host: "vpn.example.com", username: "deneme")
}

private func sampleSSHServer() -> SSHServer {
    SSHServer(alias: "sunucu", host: "sunucu.example.com", username: "deneme")
}
