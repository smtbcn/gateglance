import ObjectiveC
import Security
import XCTest
@testable import GateGlanceCore
@testable import GateGlanceHelperCore

private struct AcceptAll: ConnectionPolicy {
    func prepare(_ connection: NSXPCConnection) -> Bool { true }
}

private struct EndpointBox: @unchecked Sendable {
    let value: NSXPCListenerEndpoint
}

private final class NoopReceiver: NSObject, HelperClientXPC {
    func statusChanged(_ status: Data) {}
}

/// `loginSecret` ham yanıtı.
private struct RawLogin: @unchecked Sendable {
    let envelope: Data
    let parts: [NSData?]
}

/// Süreç içi XPC: istemci (`XPCVPNService`) → gerçek `HelperService` → kasa. SSH çağrıları VPN ile aynı bağlantıyı kullanır.
final class SSHXPCTests: XCTestCase {
    var fixture: SSHHelperFixture!
    var listeners: [NSXPCListener] = []
    var delegates: [NSObject] = []
    var clients: [XPCVPNService] = []
    var connections: [NSXPCConnection] = []
    let vpnPassword = "vpn-gizli-xpc-3030"
    let serverPassword = "sunucu-gizli-xpc-4040"
    let passphrase = "parola-gizli-xpc-5050"
    var privateKey = ""

    override func setUpWithError() throws {
        fixture = try SSHHelperFixture()
        privateKey = try SSHTestKeys.pair("ed25519").privateKey
    }

    override func tearDown() async throws {
        fixture?.gate.release()
        for client in clients { client.invalidate() }
        for connection in connections { connection.invalidate() }
        for listener in listeners { listener.invalidate() }
        await fixture?.shutdown()
    }

    private func listen(policy: ConnectionPolicy = AcceptAll()) -> NSXPCListener {
        let listener = NSXPCListener.anonymous()
        let delegate = HelperListenerDelegate(service: fixture.service, policy: policy)
        listener.delegate = delegate
        listener.resume()
        listeners.append(listener)
        delegates.append(delegate)
        return listener
    }

    private func client(_ listener: NSXPCListener, authorization: Data? = nil) -> XPCVPNService {
        let endpoint = EndpointBox(value: listener.endpoint)
        let client = XPCVPNService(makeConnection: { NSXPCConnection(listenerEndpoint: endpoint.value) }, authorizationProvider: { authorization })
        clients.append(client)
        return client
    }

    private func rawProxy(_ listener: NSXPCListener) -> HelperXPC {
        let connection = NSXPCConnection(listenerEndpoint: listener.endpoint)
        connection.remoteObjectInterface = NSXPCInterface(with: HelperXPC.self)
        connection.exportedInterface = NSXPCInterface(with: HelperClientXPC.self)
        connection.exportedObject = NoopReceiver()
        connection.resume()
        connections.append(connection)
        return connection.remoteObjectProxyWithErrorHandler { _ in } as! HelperXPC
    }

    private func raw(_ call: (HelperXPC, @escaping (Data) -> Void) -> Void, on proxy: HelperXPC) async -> Data {
        await withCheckedContinuation { continuation in call(proxy) { continuation.resume(returning: $0) } }
    }

    private func rawLogin(_ id: String, on proxy: HelperXPC) async -> RawLogin {
        await withCheckedContinuation { continuation in
            proxy.loginSecret(id) { envelope, password, key, passphrase in
                continuation.resume(returning: RawLogin(envelope: envelope, parts: [password, key, passphrase]))
            }
        }
    }

    private func passwordlessServer(id: UUID = UUID()) -> SSHServer {
        sampleServer(id: id, mode: .passwordless, hostKeys: [testHostKey()])
    }

    private var allSecrets: SSHCredentialChanges {
        SSHCredentialChanges(password: .set(Secret(serverPassword)), privateKey: .set(Secret(privateKey)), passphrase: .set(Secret(passphrase)))
    }

    // MARK: Uçtan uca

    func testEndToEndLoginSecretThroughXPC() async throws {
        let listener = listen()
        let plain = client(listener)
        let approving = client(listener, authorization: Data(count: 32))
        let server = passwordlessServer()

        try await plain.saveServer(server, credentials: allSecrets)
        let entries = try await plain.servers()
        XCTAssertEqual(entries, [SSHServerEntry(server: server, hasPassword: true, hasPrivateKey: true, hasPassphrase: true)])

        let secret = try await plain.loginSecret(id: server.id)
        XCTAssertEqual(secret.password?.revealed(), serverPassword)
        XCTAssertEqual(secret.privateKey?.revealed(), privateKey)
        XCTAssertEqual(secret.passphrase?.revealed(), passphrase)

        // Kapatma onaysız; açma onay ister ve yardımcı doğrular (istemci onay formunu yalnız gerektiğinde verir).
        try await plain.setAccess(id: server.id, enabled: false)
        let closed = await sshRefusal { _ = try await plain.loginSecret(id: server.id) }
        XCTAssertEqual(closed, .accessDenied)
        let unapproved = await sshRefusal { try await plain.setAccess(id: server.id, enabled: true) }
        XCTAssertEqual(unapproved, .authorizationRequired)
        fixture.gate.set(false)
        let denied = await sshRefusal { try await approving.setAccess(id: server.id, enabled: true) }
        XCTAssertEqual(denied, .authorizationRequired, "yardımcı onayı kendisi doğrulamalı")
        fixture.gate.set(true)
        try await approving.setAccess(id: server.id, enabled: true)
        let again = try await plain.loginSecret(id: server.id)
        XCTAssertEqual(again.password?.revealed(), serverPassword)

        try await plain.setMode(id: server.id, mode: .prompt)
        let prompt = await sshRefusal { _ = try await plain.loginSecret(id: server.id) }
        XCTAssertEqual(prompt, .accessDenied)
        try await approving.setMode(id: server.id, mode: .passwordless)
        // İstemci önce formsuz dener, "onay gerekli" yanıtında formla yeniden gönderir: formlu soru sayısı 3.
        XCTAssertEqual(fixture.gate.questions.filter { $0.formSize == 32 }.count, 3)

        // Sırlar kaldırılır ve değiştirilir; kayıt sırrı yeni değeriyle verir.
        try await plain.saveServer(server, credentials: SSHCredentialChanges(password: .set(Secret("yeni-sifre")), privateKey: .remove, passphrase: .remove))
        let replaced = try await plain.loginSecret(id: server.id)
        XCTAssertEqual(replaced.password?.revealed(), "yeni-sifre")
        XCTAssertNil(replaced.privateKey)
        XCTAssertNil(replaced.passphrase)

        try await plain.deleteServer(id: server.id)
        let none = try await plain.servers()
        XCTAssertEqual(none, [])
        let gone = await sshRefusal { _ = try await plain.loginSecret(id: server.id) }
        XCTAssertEqual(gone, .notFound)
        for secret in [serverPassword, passphrase, "yeni-sifre"] {
            XCTAssertEqual(filesContaining(secret, under: fixture.root.directory), [])
        }
    }

    func testFieldErrorsAndAliasClashReachTheApp() async throws {
        let listener = listen()
        let client = client(listener)
        let hostile = sampleServer(alias: "-x", host: "a b", username: "kök")
        let error = await sshRefusal { try await client.saveServer(hostile, credentials: SSHCredentialChanges(password: .set(Secret("a\nb")))) }
        guard case .invalid(let errors)? = error else { return XCTFail("\(String(describing: error))") }
        XCTAssertEqual(Set(errors.keys), [.alias, .host, .username, .password])

        try await client.saveServer(sampleServer(), credentials: SSHCredentialChanges())
        let clash = await sshRefusal { try await client.saveServer(sampleServer(alias: "SUNUCU1"), credentials: SSHCredentialChanges()) }
        XCTAssertEqual(clash, .aliasInUse)
        let missing = await sshRefusal { try await client.saveServer(sampleServer(alias: "s2", mode: .passwordless, hostKeys: [testHostKey()]), credentials: SSHCredentialChanges()) }
        XCTAssertEqual(missing, .secretMissing)
    }

    /// Hak tanımı eksikse onay gerektiren her SSH çağrısı uçtan uca `setupIncomplete` döner (onay sorulmaz, kasa yazılmaz).
    func testMissingRightDefinitionReachesTheApp() async throws {
        let listener = listen()
        let approving = client(listener, authorization: Data(count: 32))
        let server = sampleServer(hostKeys: [testHostKey()])
        try await approving.saveServer(server, credentials: SSHCredentialChanges(password: .set(Secret(serverPassword))))
        fixture.gate.setSetupMissing(true)
        let calls: [(String, () async throws -> Void)] = [
            ("kip", { try await approving.setMode(id: server.id, mode: .passwordless) }),
            ("erişim", {
                // Erişimi kapatmak onay istemez; açmak ister.
                try await approving.setAccess(id: server.id, enabled: false)
                try await approving.setAccess(id: server.id, enabled: true)
            }),
            ("hedef", {
                var moved = server
                moved.host = "baska.example.com"
                try await approving.saveServer(moved, credentials: SSHCredentialChanges())
            }),
        ]
        for (name, call) in calls {
            let error = await sshRefusal { try await call() }
            XCTAssertEqual(error, .setupIncomplete, name)
            XCTAssertEqual(error?.message, VPNServiceError.setupIncomplete.message, name)
        }
        XCTAssertEqual(fixture.gate.timesAsked, 0)
    }

    /// SSH çağrıları VPN ile aynı bağlantıyı kullanır: `reconnect()` sonrası da çalışır.
    func testSSHCallsFollowReconnect() async throws {
        let listener = listen()
        let client = client(listener)
        try await client.saveServer(passwordlessServer(), credentials: SSHCredentialChanges(password: .set(Secret(serverPassword))))
        let reconnected = await client.reconnect()
        XCTAssertTrue(reconnected)
        let entries = try await client.servers()
        XCTAssertEqual(entries.count, 1)
        let secret = try await client.loginSecret(id: entries[0].id)
        XCTAssertEqual(secret.password?.revealed(), serverPassword)

        client.invalidate()
        let closed = await sshRefusal { _ = try await client.servers() }
        XCTAssertEqual(closed, .helperUnavailable)
    }

    // MARK: Yanıtlar

    /// JSON zarflarının hiçbiri sır taşımaz; sır yalnız `loginSecret`in ham baytlarında, yalnız izin verilen sunucuda.
    /// VPN şifresi hiçbir çağrının yanıtında yoktur.
    func testOnlyLoginSecretRepliesCarrySecretsAndNeverTheVPNPassword() async throws {
        let listener = listen()
        let proxy = rawProxy(listener)
        let profile = sampleProfile()
        let server = passwordlessServer()
        let other = sampleServer(alias: "sifreli")
        let serverJSON = try JSONEncoder().encode(server)
        let changes = try JSONEncoder().encode(WireCredentialChanges(password: .set, privateKey: .set, passphrase: .set))

        var envelopes: [Data] = []
        envelopes.append(await raw({ $0.saveProfile(try! JSONEncoder().encode(profile), password: Data(self.vpnPassword.utf8) as NSData, authorization: nil, reply: $1) }, on: proxy))
        envelopes.append(await raw({
            $0.saveServer(serverJSON, changes: changes, password: Secret(self.serverPassword).wipingCopy(),
                          privateKey: Secret(self.privateKey).wipingCopy(), passphrase: Secret(self.passphrase).wipingCopy(),
                          authorization: nil, reply: $1)
        }, on: proxy))
        envelopes.append(await raw({
            $0.saveServer(try! JSONEncoder().encode(other), changes: try! JSONEncoder().encode(WireCredentialChanges(password: .set)),
                          password: Secret(self.serverPassword).wipingCopy(), privateKey: nil, passphrase: nil, authorization: nil, reply: $1)
        }, on: proxy))
        envelopes.append(await raw({ $0.listServers(reply: $1) }, on: proxy))
        envelopes.append(await raw({ $0.listProfiles(reply: $1) }, on: proxy))
        envelopes.append(await raw({ $0.setServerAccess(server.id.uuidString, enabled: false, authorization: nil, reply: $1) }, on: proxy))
        envelopes.append(await raw({ $0.setServerAccess(server.id.uuidString, enabled: true, authorization: Data(count: 32), reply: $1) }, on: proxy))
        envelopes.append(await raw({ $0.setServerMode(other.id.uuidString, mode: "passwordless", authorization: nil, reply: $1) }, on: proxy))
        envelopes.append(await raw({ $0.setServerMode(other.id.uuidString, mode: "bilinmeyen", authorization: nil, reply: $1) }, on: proxy))
        envelopes.append(await raw({ $0.deleteServer("kötü-kimlik", reply: $1) }, on: proxy))
        envelopes.append(await raw({ $0.helperInfo(reply: $1) }, on: proxy))
        envelopes.append(await raw({ $0.currentStatus(reply: $1) }, on: proxy))

        // İzin verilen sunucu: sırlar ham baytta, zarfta değil.
        let allowed = await rawLogin(server.id.uuidString, on: proxy)
        XCTAssertNoThrow(try Reply<Empty>.decodeSSH(allowed.envelope))
        XCTAssertEqual(allowed.parts.map { $0.map { Secret(nsData: $0).revealed() } }, [serverPassword, privateKey, passphrase])
        envelopes.append(allowed.envelope)

        // Reddedilen her durumda sır baytı yok.
        let refusals: [(String, SSHServiceError)] = [
            (other.id.uuidString, .accessDenied),
            (profile.id.uuidString, .notFound),
            (UUID().uuidString, .notFound),
            ("../../etc/passwd", .notFound),
        ]
        for (id, expected) in refusals {
            let reply = await rawLogin(id, on: proxy)
            XCTAssertThrowsError(try Reply<Empty>.decodeSSH(reply.envelope)) { XCTAssertEqual($0 as? SSHServiceError, expected, id) }
            XCTAssertTrue(reply.parts.allSatisfy { $0 == nil }, id)
            envelopes.append(reply.envelope)
        }

        XCTAssertEqual(envelopes.count, 17)
        let keyLine = try XCTUnwrap(privateKey.components(separatedBy: "\n").dropFirst().first)
        for envelope in envelopes {
            let text = String(decoding: envelope, as: UTF8.self)
            XCTAssertFalse(envelope.isEmpty)
            for secret in [vpnPassword, serverPassword, passphrase, keyLine] { XCTAssertFalse(text.contains(secret), text) }
        }
    }

    /// Yardımcının XPC arayüzü tam olarak bu çağrılardan oluşur: VPN şifresini döndüren bir çağrı yoktur ve yanıtında
    /// sır taşıyan tek çağrı `loginSecret`tir. Yeni çağrı eklenirse bu liste bilerek güncellenmelidir.
    func testHelperInterfaceHasNoVPNPasswordGetter() {
        var count: UInt32 = 0
        guard let list = protocol_copyMethodDescriptionList(HelperXPC.self, true, true, &count) else { return XCTFail("liste yok") }
        defer { free(list) }
        let names = Set((0..<Int(count)).compactMap { list[$0].name.map(NSStringFromSelector) })
        XCTAssertEqual(names, [
            "listProfilesWithReply:", "saveProfile:password:authorization:reply:", "deleteProfile:reply:", "connect:reply:",
            "disconnectWithReply:", "forceCloseWithReply:", "currentStatusWithReply:", "refreshStatusWithReply:", "helperInfoWithReply:",
            "listServersWithReply:", "saveServer:changes:password:privateKey:passphrase:authorization:reply:", "deleteServer:reply:",
            "setServerMode:mode:authorization:reply:", "setServerAccess:enabled:authorization:reply:", "loginSecret:reply:",
        ])
    }

    func testInconsistentRawSecretsAreRejected() async throws {
        let listener = listen()
        let proxy = rawProxy(listener)
        let server = try JSONEncoder().encode(sampleServer())
        // "keep" dendiği hâlde bayt gönderilmiş.
        let keep = try JSONEncoder().encode(WireCredentialChanges())
        let reply = await raw({ $0.saveServer(server, changes: keep, password: Secret("x").wipingCopy(), privateKey: nil, passphrase: nil, authorization: nil, reply: $1) }, on: proxy)
        XCTAssertThrowsError(try Reply<Empty>.decodeSSH(reply)) {
            guard case .invalid(let errors)? = $0 as? SSHServiceError else { return XCTFail("\($0)") }
            XCTAssertNotNil(errors[.password])
        }
        let garbage = await raw({ $0.saveServer(Data("json değil".utf8), changes: keep, password: nil, privateKey: nil, passphrase: nil, authorization: nil, reply: $1) }, on: proxy)
        XCTAssertThrowsError(try Reply<Empty>.decodeSSH(garbage)) { guard case .invalid? = $0 as? SSHServiceError else { return XCTFail("\($0)") } }
        XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.root.paths.vaultFile.path))
    }

    // MARK: Sahte istemci

    /// İmza şartını sağlamayan istemci bağlanamaz: `loginSecret` dahil hiçbir çağrı yanıt almaz.
    func testImpostorClientCannotReachLoginSecret() async throws {
        try await fixture.service.saveServer(passwordlessServer(), credentials: SSHCredentialChanges(password: .set(Secret(serverPassword))))
        let id = try await fixture.service.servers()[0].id
        let other = try XCTUnwrap(SigningRequirement.requirement(identifier: "com.example.kimse", teamID: nil, cdhash: String(repeating: "ab", count: 20)))
        try ClientPolicy.write(ClientPolicyRecord(requirement: other, uid: UInt32(getuid()), build: 0), to: fixture.root.paths.clientPolicyFile)
        let listener = listen(policy: ClientPolicyEnforcer(file: fixture.root.paths.clientPolicyFile, owner: geteuid()))
        let impostor = client(listener)
        let secretError = await sshRefusal { _ = try await impostor.loginSecret(id: id) }
        XCTAssertEqual(secretError, .helperUnavailable)
        let listError = await sshRefusal { _ = try await impostor.servers() }
        XCTAssertEqual(listError, .helperUnavailable)
    }
}

// MARK: Sürüm tanıtma istemcisi

/// Test dinleyicisi: imza şartı koymadan gerçek `RegistrationXPCServer`'ı sunar (istemci tarafı sınanır).
private final class OpenRegistrationDelegate: NSObject, NSXPCListenerDelegate {
    let registrar: VersionRegistrar
    let callerUID: UInt32

    init(registrar: VersionRegistrar, callerUID: UInt32) {
        self.registrar = registrar
        self.callerUID = callerUID
    }

    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection newConnection: NSXPCConnection) -> Bool {
        newConnection.exportedInterface = NSXPCInterface(with: HelperRegistrationXPC.self)
        newConnection.exportedObject = RegistrationXPCServer(registrar: registrar, callerUID: callerUID)
        newConnection.resume()
        return true
    }
}

private struct RegistrationStubInspector: BundleInspector {
    var build = 5
    var failure: RegistrationError?

    func inspect(bundleURL: URL, requirement: String) throws -> BundleInfo {
        if let failure { throw failure }
        return BundleInfo(identifier: HelperInstallation.appIdentifier, cdhash: String(repeating: "cd", count: 20), build: build, teamID: "ABCDE12345")
    }
}

final class HelperRegistrationClientTests: XCTestCase {
    var root: TestRoot!
    var listeners: [NSXPCListener] = []
    var delegates: [NSObject] = []
    var gates: [RecordingGate] = []
    let caller: UInt32 = 501

    override func setUpWithError() throws { root = try TestRoot() }

    override func tearDown() {
        for gate in gates { gate.release() }
        for listener in listeners { listener.invalidate() }
        root?.cleanup()
    }

    private var policyFile: URL { root.paths.clientPolicyFile }
    private func stored() -> ClientPolicyRecord? { ClientPolicy.load(from: policyFile, owner: geteuid()) }

    private func listen(team: String? = "ABCDE12345", inspector: BundleInspector = RegistrationStubInspector(), gate: RecordingGate = RecordingGate(), open: Bool = true) -> NSXPCListener {
        gates.append(gate)
        let registrar = VersionRegistrar(policyFile: policyFile, owner: geteuid(), teamID: team, inspector: inspector, gate: gate)
        let listener = NSXPCListener.anonymous()
        let delegate: NSObject & NSXPCListenerDelegate = open
            ? OpenRegistrationDelegate(registrar: registrar, callerUID: caller)
            : RegistrationListenerDelegate(registrar: registrar)
        listener.delegate = delegate
        listener.resume()
        listeners.append(listener)
        delegates.append(delegate)
        return listener
    }

    private func client(_ listener: NSXPCListener, requirement: String? = nil, timeout: Duration = .seconds(10)) throws -> HelperRegistrationClient {
        let endpoint = EndpointBox(value: listener.endpoint)
        return try XCTUnwrap(HelperRegistrationClient(
            makeConnection: { NSXPCConnection(listenerEndpoint: endpoint.value) }, helperRequirement: requirement, timeout: timeout
        ))
    }

    private func failure(_ client: HelperRegistrationClient, file: StaticString = #filePath, line: UInt = #line) async -> HelperRegistrationError? {
        do {
            try await client.register(bundlePath: "/x/GateGlance.app", authorization: Data(count: 32))
            XCTFail("reddedilmeliydi", file: file, line: line)
            return nil
        } catch let error as HelperRegistrationError {
            return error
        } catch {
            XCTFail("beklenmeyen hata: \(error)", file: file, line: line)
            return nil
        }
    }

    func testRegistrationWritesRecordThroughXPC() async throws {
        let gate = RecordingGate()
        let client = try client(listen(gate: gate))
        try await client.register(bundlePath: "/x/GateGlance.app", authorization: Data(count: 32))
        let record = try XCTUnwrap(stored())
        XCTAssertEqual(record.uid, caller)
        XCTAssertEqual(record.build, 5)
        XCTAssertTrue(record.requirement.contains("cdhash H\"\(String(repeating: "cd", count: 20))\""))
        XCTAssertEqual(gate.timesAsked, 1)
        XCTAssertEqual(gate.questions.first?.formSize, 32)
    }

    func testHelperRefusalsBecomeClientErrors() async throws {
        let denying = RecordingGate(allowed: false)
        let missing = RecordingGate()
        missing.setSetupMissing(true)
        let cases: [(String, NSXPCListener, HelperRegistrationError)] = [
            ("onay yok", listen(gate: denying), .authorizationRequired),
            ("hak tanımı yok", listen(gate: missing), .setupIncomplete),
            ("ad-hoc", listen(team: nil), .disabledForAdHoc),
            ("imza", listen(inspector: RegistrationStubInspector(failure: .invalidBundle)), .invalidBundle),
        ]
        for (name, listener, expected) in cases {
            let error = await failure(try client(listener))
            XCTAssertEqual(error, expected, name)
            XCTAssertFalse(error?.message.isEmpty ?? true)
        }
        XCTAssertNil(stored())

        try ClientPolicy.write(ClientPolicyRecord(requirement: "identifier \"x\"", uid: caller, build: 9), to: policyFile)
        let low = await failure(try client(listen()))
        XCTAssertEqual(low, .buildTooLow)
        try ClientPolicy.write(ClientPolicyRecord(requirement: "identifier \"x\"", uid: caller + 1, build: 1), to: policyFile)
        let owner = await failure(try client(listen()))
        XCTAssertEqual(owner, .ownerMismatch)
        XCTAssertEqual(stored()?.requirement, "identifier \"x\"")
    }

    /// Onay penceresi yanıtsız kalırsa istemci süre dolunca `timedOut` döner; kayıt yazılmaz.
    func testTimeoutWhileHelperWaitsForApproval() async throws {
        let gate = RecordingGate()
        gate.hold()
        let client = try client(listen(gate: gate), timeout: .milliseconds(300))
        let started = Date()
        let error = await failure(client)
        XCTAssertEqual(error, .timedOut)
        XCTAssertLessThan(Date().timeIntervalSince(started), 5)
        XCTAssertEqual(gate.pending, 1)
        gate.release()
        XCTAssertNil(stored(), "zaman aşımında istemci kaydın yazıldığını varsaymaz")
    }

    /// Yanıt veren taraf yardımcının imza şartını sağlamıyorsa yanıtı kabul edilmez: "kaydedildi" yanıtı bile
    /// `helperNotTrusted` olur. (XPC şartı gelen iletilerde denetler; giden isteği engellemez.)
    func testUntrustedHelperReplyIsNotAccepted() async throws {
        let listener = listen()
        let requirement = try XCTUnwrap(HelperRegistrationClient.helperRequirement(teamID: "ABCDE12345"))
        let error = await failure(try client(listener, requirement: requirement))
        XCTAssertEqual(error, .helperNotTrusted)
    }

    /// Şartı sağlayan karşı taraf (burada test sürecinin kendisi) kabul edilir.
    func testTrustedHelperIsAccepted() async throws {
        var code: SecCode?
        var staticCode: SecStaticCode?
        var requirement: SecRequirement?
        var text: CFString?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code,
              SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let staticCode,
              SecCodeCopyDesignatedRequirement(staticCode, [], &requirement) == errSecSuccess, let requirement,
              SecRequirementCopyString(requirement, [], &text) == errSecSuccess, let text else {
            throw XCTSkip("Test sürecinin imza şartı okunamadı")
        }
        let client = try client(listen(), requirement: text as String)
        try await client.register(bundlePath: "/x/GateGlance.app", authorization: Data(count: 32))
        XCTAssertNotNil(stored())
    }

    /// Ad-hoc kurulumda üretim dinleyicisi bağlantıyı kabul etmez: istemci "ulaşılamadı" der.
    func testAdHocRegistrationServiceIsUnreachable() async throws {
        let error = await failure(try client(listen(team: nil, open: false)))
        XCTAssertEqual(error, .helperUnavailable)
    }
}
