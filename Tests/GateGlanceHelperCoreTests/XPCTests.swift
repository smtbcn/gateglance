import Darwin
import Security
import XCTest
@testable import GateGlanceCore
@testable import GateGlanceHelperCore

private struct AcceptAll: ConnectionPolicy {
    func prepare(_ connection: NSXPCConnection) -> Bool { true }
}

private final class StatusLog: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [TunnelStatus] = []
    func add(_ status: TunnelStatus) { lock.lock(); items.append(status); lock.unlock() }
    var all: [TunnelStatus] { lock.lock(); defer { lock.unlock() }; return items }
}

private struct EndpointBox: @unchecked Sendable {
    let value: NSXPCListenerEndpoint
    init(_ value: NSXPCListenerEndpoint) { self.value = value }
}

private final class Flag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    func set() { lock.lock(); value = true; lock.unlock() }
    var isSet: Bool { lock.lock(); defer { lock.unlock() }; return value }
}

/// Süreç içi XPC (`NSXPCListener.anonymous()`): istemci → gerçek `HelperService` → kasa + tünel denetleyicisi → sahte süreç.
final class XPCTests: XCTestCase {
    var root: TestRoot!
    var vault: VaultStore!
    var tunnel: TunnelController!
    var service: HelperService!
    var scanner: StubScanner!
    var gate = RecordingGate()
    var listeners: [NSXPCListener] = []
    var delegates: [NSObject] = []
    var clients: [XPCVPNService] = []
    var rawConnections: [NSXPCConnection] = []
    var pids: [Int32] = []
    let password = "xpc-gizli-5512"

    override func setUpWithError() throws {
        root = try TestRoot()
        try root.setScenario("success", password: password)
        scanner = StubScanner()
        vault = VaultStore(paths: root.paths, keys: KeyManager(file: root.paths.keyFile, providers: [FileKeyProvider()]))
        tunnel = TunnelController(paths: root.paths, source: VaultProfileSource(vault: vault), scanner: scanner, timings: .fast)
        service = HelperService(vault: vault, tunnel: tunnel, gate: gate)
    }

    override func tearDown() async throws {
        // Askıda kalan onay sorusu varsa bırakılır; bekleyen görev sonlanır.
        gate.release()
        for client in clients { client.invalidate() }
        for connection in rawConnections { connection.invalidate() }
        for listener in listeners { listener.invalidate() }
        await tunnel?.shutdown()
        XCTAssertEqual(root?.cleanup() ?? [], [], "kalan süreç olmamalı")
        for pid in pids { XCTAssertTrue(TestProcesses.isGone(pid)) }
    }

    private func listen(policy: ConnectionPolicy = AcceptAll()) -> NSXPCListener {
        let listener = NSXPCListener.anonymous()
        let delegate = HelperListenerDelegate(service: service, policy: policy)
        listener.delegate = delegate
        listener.resume()
        listeners.append(listener)
        delegates.append(delegate)
        return listener
    }

    private func client(_ listener: NSXPCListener, authorization: Data? = nil) -> XPCVPNService {
        let endpoint = EndpointBox(listener.endpoint)
        let client = XPCVPNService(makeConnection: { NSXPCConnection(listenerEndpoint: endpoint.value) }, authorizationProvider: { authorization })
        clients.append(client)
        return client
    }

    private func rawProxy(_ listener: NSXPCListener, errors: @escaping (Error) -> Void = { _ in }) -> HelperXPC {
        let connection = NSXPCConnection(listenerEndpoint: listener.endpoint)
        connection.remoteObjectInterface = NSXPCInterface(with: HelperXPC.self)
        connection.exportedInterface = NSXPCInterface(with: HelperClientXPC.self)
        connection.exportedObject = NoopReceiver()
        connection.resume()
        rawConnections.append(connection)
        return connection.remoteObjectProxyWithErrorHandler(errors) as! HelperXPC
    }

    private final class NoopReceiver: NSObject, HelperClientXPC {
        func statusChanged(_ status: Data) {}
    }

    private func raw(_ call: (HelperXPC, @escaping (Data) -> Void) -> Void, on proxy: HelperXPC) async -> Data {
        await withCheckedContinuation { continuation in call(proxy) { continuation.resume(returning: $0) } }
    }

    private func collect(_ stream: AsyncStream<TunnelStatus>) -> StatusLog {
        let log = StatusLog()
        Task { for await status in stream { log.add(status) } }
        return log
    }

    // MARK: Uçtan uca

    func testEndToEndThroughXPC() async throws {
        let listener = listen()
        let client = client(listener)
        let profiles0 = try await client.profiles()
        XCTAssertEqual(profiles0, [])

        let profile = sampleProfile()
        try await client.save(profile, newPassword: Secret(password))
        let profiles1 = try await client.profiles()
        XCTAssertEqual(profiles1, [ProfileEntry(profile: profile, hasPassword: true)])

        // Kasa şifreli: şifre ve adres düz görünmez.
        let vaultBytes = try Data(contentsOf: root.paths.vaultFile)
        XCTAssertNil(vaultBytes.range(of: Data(password.utf8)))
        XCTAssertNil(vaultBytes.range(of: Data("vpn.example.com".utf8)))

        let log = collect(await client.statusUpdates())
        let sawOff = await eventually { log.all.first == .off }
        XCTAssertTrue(sawOff)

        try await client.connect(id: profile.id)
        if let pid = await tunnel.trackedProcessID() { pids.append(pid) }
        let up = await eventually { log.all.contains { $0.state.isOn } }
        XCTAssertTrue(up, "durum geri çağrısı istemciye ulaşmalı: \(log.all)")
        XCTAssertTrue(log.all.contains { $0.state == .connecting })

        // Açıkken profil silinemez.
        do {
            try await client.delete(id: profile.id)
            XCTFail()
        } catch { XCTAssertEqual(error as? VPNServiceError, .profileInUse) }

        await client.disconnect()
        let off = await eventually { log.all.last == .off }
        XCTAssertTrue(off, "\(log.all)")

        try await client.delete(id: profile.id)
        let profiles2 = try await client.profiles()
        XCTAssertEqual(profiles2, [])
        XCTAssertEqual(filesContaining(password, under: root.directory), [])
    }

    func testRepliesNeverCarryThePassword() async throws {
        let listener = listen()
        let proxy = rawProxy(listener)
        let profile = sampleProfile()
        let encoded = try JSONEncoder().encode(profile)

        var replies: [Data] = []
        replies.append(await raw({ $0.saveProfile(encoded, password: Data(password.utf8) as NSData, authorization: nil, reply: $1) }, on: proxy))
        replies.append(await raw({ $0.listProfiles(reply: $1) }, on: proxy))
        replies.append(await raw({ $0.connect(profile.id.uuidString, reply: $1) }, on: proxy))
        if let pid = await tunnel.trackedProcessID() { pids.append(pid) }
        _ = await eventually { await self.tunnel.status().state.isOn }
        replies.append(await raw({ $0.currentStatus(reply: $1) }, on: proxy))
        replies.append(await raw({ $0.refreshStatus(reply: $1) }, on: proxy))
        replies.append(await raw({ $0.disconnect(reply: $1) }, on: proxy))
        replies.append(await raw({ $0.forceClose(reply: $1) }, on: proxy))  // hata yanıtı
        replies.append(await raw({ $0.deleteProfile("kötü-kimlik", reply: $1) }, on: proxy))
        _ = await eventually { await self.tunnel.status() == .off }

        XCTAssertEqual(replies.count, 8)
        for reply in replies {
            let text = String(decoding: reply, as: UTF8.self)
            XCTAssertFalse(text.contains(password), text)
            XCTAssertFalse(text.lowercased().contains("\"password\""), text)
            XCTAssertFalse(reply.isEmpty)
        }
    }

    func testGarbageInputsAreAnsweredNotCrashed() async throws {
        let listener = listen()
        let proxy = rawProxy(listener)
        let bad = await raw({ $0.saveProfile(Data("bu json değil".utf8), password: nil, authorization: nil, reply: $1) }, on: proxy)
        XCTAssertThrowsError(try Reply<Empty>.decode(bad)) {
            guard case .invalid? = $0 as? VPNServiceError else { return XCTFail("\($0)") }
        }
        let notUUID = await raw({ $0.connect("../../etc/passwd", reply: $1) }, on: proxy)
        XCTAssertThrowsError(try Reply<Empty>.decode(notUUID)) { XCTAssertEqual($0 as? VPNServiceError, .notFound) }
        let unknown = await raw({ $0.connect(UUID().uuidString, reply: $1) }, on: proxy)
        XCTAssertThrowsError(try Reply<Empty>.decode(unknown)) { XCTAssertEqual($0 as? VPNServiceError, .notFound) }
    }

    func testInvalidProfileIsRejectedWithFieldErrors() async throws {
        let listener = listen()
        let client = client(listener)
        let hostile = VPNProfile(name: "x", host: "-o ProxyCommand=x", username: "deneme\npppd-plugin = /x", trustedCerts: [])
        do {
            try await client.save(hostile, newPassword: Secret(password))
            XCTFail()
        } catch {
            guard case .invalid(let errors)? = error as? VPNServiceError else { return XCTFail("\(error)") }
            XCTAssertNotNil(errors[.host])
            XCTAssertNotNil(errors[.username])
        }
        do {
            try await client.save(sampleProfile(), newPassword: nil)
            XCTFail("yeni profilde şifre zorunlu")
        } catch {
            guard case .invalid(let errors)? = error as? VPNServiceError else { return XCTFail("\(error)") }
            XCTAssertNotNil(errors[.password])
        }
        do {
            try await client.save(sampleProfile(), newPassword: Secret("satir\nsonu"))
            XCTFail()
        } catch { guard case .invalid? = error as? VPNServiceError else { return XCTFail("\(error)") } }
        let none = try await client.profiles()
        XCTAssertEqual(none, [])
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.paths.vaultFile.path), "geçersiz kayıt kasa oluşturmamalı")
    }

    // MARK: Hassas işlemler

    func testChangingTrustedCertificateRequiresAuthorization() async throws {
        let listener = listen()
        let first = String(repeating: "0f", count: 32)
        let second = String(repeating: "ab", count: 32)
        let plain = client(listener)
        let profile = sampleProfile(certs: [])
        try await plain.save(profile, newPassword: Secret(password))

        // Şifre korunarak ilk parmak izini eklemek de onay ister (boştan doluya).
        var edited = profile
        edited.trustedCerts = [first]
        do {
            try await plain.save(edited, newPassword: nil)
            XCTFail()
        } catch { XCTAssertEqual(error as? VPNServiceError, .authorizationRequired) }
        // Yeni şifreyle ilk parmak izi onaysız eklenir.
        try await plain.save(edited, newPassword: Secret(password))
        XCTAssertEqual(gate.timesAsked, 1, "yalnız şifresiz deneme onay sordu")

        // Mevcut parmak izi varken değiştirmek: onay yok ya da geçersiz → reddedilir, kayıt aynı kalır.
        edited.trustedCerts = [second]
        do {
            try await plain.save(edited, newPassword: nil)
            XCTFail()
        } catch { XCTAssertEqual(error as? VPNServiceError, .authorizationRequired) }
        let stored = try await plain.profiles()
        XCTAssertEqual(stored.first?.profile.trustedCerts, [first])

        let approved = client(listener, authorization: Data(count: 32))
        gate.set(false)
        do {
            try await approved.save(edited, newPassword: nil)
            XCTFail("yardımcı onayı kendisi doğrulamalı")
        } catch { XCTAssertEqual(error as? VPNServiceError, .authorizationRequired) }
        let still = try await plain.profiles()
        XCTAssertEqual(still.first?.profile.trustedCerts, [first])

        gate.set(true)
        try await approved.save(edited, newPassword: nil)
        let changed = try await plain.profiles()
        XCTAssertEqual(changed.first?.profile.trustedCerts, [second])

        // Parmak izi değişimi yeni şifreyle de onay ister.
        let before = gate.timesAsked
        edited.trustedCerts = [first]
        gate.set(false)
        do {
            try await approved.save(edited, newPassword: Secret(password))
            XCTFail()
        } catch { XCTAssertEqual(error as? VPNServiceError, .authorizationRequired) }
        XCTAssertGreaterThan(gate.timesAsked, before)
        gate.set(true)
        try await approved.save(edited, newPassword: nil)
        edited.trustedCerts = [second]
        try await approved.save(edited, newPassword: nil)

        // Parmak izini aynı bırakan kayıt (ad değişikliği gibi) onay istemez.
        let asked = gate.timesAsked
        edited.name = "Yeni ad"
        try await plain.save(edited, newPassword: nil)
        XCTAssertEqual(gate.timesAsked, asked)
    }

    func testServerFieldChangesThroughXPCFollowPolicy() async throws {
        let listener = listen()
        let plain = client(listener)
        let approved = client(listener, authorization: Data(count: 32))
        let profile = sampleProfile()
        try await plain.save(profile, newPassword: Secret(password))

        let edits: [(String, (inout VPNProfile) -> Void)] = [
            ("host", { $0.host = "baska.example.com" }),
            ("port", { $0.port = 10443 }),
            ("username", { $0.username = "baska" }),
            ("realm", { $0.realm = "alan" }),
        ]
        for (name, edit) in edits {
            var changed = profile
            edit(&changed)
            // Şifre korunarak: onaysız reddedilir, kayıt aynı kalır.
            do {
                try await plain.save(changed, newPassword: nil)
                XCTFail("\(name): onay istemeliydi")
            } catch { XCTAssertEqual(error as? VPNServiceError, .authorizationRequired, name) }
            let stored = try await plain.profiles()
            XCTAssertEqual(stored.first?.profile, profile, name)
            // Onayla: kaydedilir; sonra eski değere dönmek de onay ister, yeni şifreyle ise istemez.
            try await approved.save(changed, newPassword: nil)
            let after = try await plain.profiles()
            XCTAssertEqual(after.first?.profile, changed, name)
            let asked = gate.timesAsked
            try await plain.save(profile, newPassword: Secret(password))
            XCTAssertEqual(gate.timesAsked, asked, "\(name): yeni şifreyle onay sorulmamalı")
            let back = try await plain.profiles()
            XCTAssertEqual(back.first?.profile, profile, name)
        }

        // Aynı değerle kayıt ve yalnız ad/canlılık adresi değişimi onay istemez.
        let asked = gate.timesAsked
        try await plain.save(profile, newPassword: nil)
        var renamed = profile
        renamed.name = "Yeni ad"
        renamed.probeAddress = "10.0.0.1:443"
        try await plain.save(renamed, newPassword: nil)
        XCTAssertEqual(gate.timesAsked, asked)
    }

    /// Onay penceresi profil adını söyler; soru hassas hakla ve uygulamanın formuyla sorulur.
    func testApprovalPromptNamesTheProfile() async throws {
        let name = "Merkez Ofis 7319"
        var profile = sampleProfile(certs: [String(repeating: "0f", count: 32)])
        profile.name = name
        try await service.save(profile, newPassword: Secret(password), authorization: nil)
        XCTAssertEqual(gate.timesAsked, 0)

        var serverChanged = profile
        serverChanged.host = "baska.example.com"
        try await service.save(serverChanged, newPassword: nil, authorization: Data(count: 32))
        var certChanged = serverChanged
        certChanged.trustedCerts = [String(repeating: "ab", count: 32)]
        try await service.save(certChanged, newPassword: nil, authorization: Data(count: 32))

        XCTAssertEqual(gate.timesAsked, 2)
        for question in gate.questions {
            XCTAssertEqual(question.right, HelperServiceNames.sensitiveRight)
            XCTAssertEqual(question.formSize, 32)
            XCTAssertTrue(question.prompt.contains(name), question.prompt)
        }
    }

    /// Onay penceresi açıkken (kapı yanıt vermiyor) VPN hemen kapatılabilir: hizmet onayı beklerken tıkanmaz.
    func testDisconnectRunsWhileApprovalIsPending() async throws {
        let listener = listen()
        let client = client(listener)
        let first = String(repeating: "0f", count: 32)
        let second = String(repeating: "ab", count: 32)
        let profile = sampleProfile(certs: [first])
        try await client.save(profile, newPassword: Secret(password))

        try await client.connect(id: profile.id)
        if let pid = await tunnel.trackedProcessID() { pids.append(pid) }
        let up = await waitForStatus(tunnel) { $0.state.isOn }
        XCTAssertTrue(up)

        // Parmak izi değişimi onay ister; kapı soruyu askıda tutar.
        gate.hold()
        var edited = profile
        edited.trustedCerts = [second]
        let encoded = try JSONEncoder().encode(edited)
        let proxy = rawProxy(listener)
        let pendingSave = Task {
            await self.raw({ $0.saveProfile(encoded, password: nil, authorization: Data(count: 32), reply: $1) }, on: proxy)
        }
        let waiting = await eventually(timeout: 5) { self.gate.pending == 1 }
        XCTAssertTrue(waiting, "kaydetme onay kapısında beklemeli")

        let returned = Flag()
        Task {
            await client.disconnect()
            returned.set()
        }
        let answered = await eventually(timeout: 5) { returned.isSet }
        XCTAssertTrue(answered, "onay beklenirken kapatma isteği hemen yanıtlanmalı")
        let state = await tunnel.status().state
        XCTAssertTrue(state == .disconnecting || state == .off, "\(state)")
        let off = await waitForStatus(tunnel, timeout: 5) { $0.state == .off }
        XCTAssertTrue(off)
        XCTAssertEqual(gate.pending, 1, "VPN, onay hâlâ beklenirken kapanmalı")

        // Onay gelince bekleyen kayıt tamamlanır.
        gate.release()
        let reply = await pendingSave.value
        XCTAssertNoThrow(try Reply<Empty>.decode(reply))
        let saved = try await client.profiles()
        XCTAssertEqual(saved.first?.profile.trustedCerts, [second])
        XCTAssertEqual(gate.timesAsked, 1)
    }

    func testHelperInfoReportsVaultKeyKindWithoutSecrets() async throws {
        let listener = listen()
        let client = client(listener)
        let before = await client.helperInfo()
        XCTAssertEqual(before, HelperInfo(vaultKey: .notCreated))
        try await client.save(sampleProfile(), newPassword: Secret(password))
        let after = await client.helperInfo()
        XCTAssertEqual(after, HelperInfo(vaultKey: .file))

        let proxy = rawProxy(listener)
        let reply = await raw({ $0.helperInfo(reply: $1) }, on: proxy)
        XCTAssertFalse(String(decoding: reply, as: UTF8.self).contains(password))

        // Anahtar dosyası bozulursa tür uydurulmaz: bilgi yok.
        try FileSecurity.writeAtomically(Data("bozuk".utf8), to: root.paths.keyFile)
        let broken = await client.helperInfo()
        XCTAssertNil(broken)
    }

    func testExternalVPNBlocksConnectThroughXPC() async throws {
        let listener = listen()
        let client = client(listener)
        let profile = sampleProfile()
        try await client.save(profile, newPassword: Secret(password))
        scanner.set([4_000_003])
        do {
            try await client.connect(id: profile.id)
            XCTFail()
        } catch { XCTAssertEqual(error as? VPNServiceError, .externalActive) }
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.observedURL.path))
        scanner.set([])
        await client.refresh()
        let status = await tunnel.status()
        XCTAssertEqual(status, .off)
    }

    /// Süreç listesi alınamazsa uygulamaya kısa Türkçe ileti gider ve hiçbir süreç başlatılmaz.
    func testProcessListFailureReachesTheAppAsMessage() async throws {
        let listener = listen()
        let client = client(listener)
        let profile = sampleProfile()
        try await client.save(profile, newPassword: Secret(password))
        scanner.fail()
        do {
            try await client.connect(id: profile.id)
            XCTFail("süreç listesi alınamazken bağlanılmamalı")
        } catch {
            XCTAssertEqual(error as? VPNServiceError, .processListUnavailable)
            XCTAssertFalse((error as? VPNServiceError)?.message.isEmpty ?? true)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.observedURL.path))
        let status = await tunnel.status()
        XCTAssertEqual(status, .off)
    }

    /// Hak tanımı eksikse onay gerektiren kayıt reddedilir, kasa değişmez, uygulamaya kurulum iletisi gider.
    func testMissingRightDefinitionReachesTheAppAsSetupMessage() async throws {
        let listener = listen()
        let plain = client(listener)
        let profile = sampleProfile(certs: [String(repeating: "0f", count: 32)])
        try await plain.save(profile, newPassword: Secret(password))

        gate.setSetupMissing(true)
        var edited = profile
        edited.trustedCerts = [String(repeating: "ab", count: 32)]
        let approved = client(listener, authorization: Data(count: 32))
        do {
            try await approved.save(edited, newPassword: nil)
            XCTFail("kurulum eksikken onay gerektiren kayıt yazılmamalı")
        } catch {
            XCTAssertEqual(error as? VPNServiceError, .setupIncomplete)
        }
        let stored = try await plain.profiles()
        XCTAssertEqual(stored.first?.profile.trustedCerts, profile.trustedCerts)
    }

    func testForceCloseWithoutStuckProcessIsRefused() async throws {
        let listener = listen()
        let client = client(listener)
        do {
            try await client.forceClose()
            XCTFail()
        } catch { XCTAssertEqual(error as? VPNServiceError, .notStuck) }
    }

    func testBrokenVaultIsReportedAndNeverOverwritten() async throws {
        let listener = listen()
        let client = client(listener)
        try await client.save(sampleProfile(), newPassword: Secret(password))
        var bytes = try Data(contentsOf: root.paths.vaultFile)
        bytes[bytes.count - 3] ^= 0xFF
        try bytes.write(to: root.paths.vaultFile)
        chmod(root.paths.vaultFile.path, 0o600)
        do {
            _ = try await client.profiles()
            XCTFail()
        } catch { XCTAssertEqual(error as? VPNServiceError, .vaultUnavailable) }
        do {
            try await client.save(sampleProfile(), newPassword: Secret(password))
            XCTFail()
        } catch { XCTAssertEqual(error as? VPNServiceError, .vaultUnavailable) }
        XCTAssertEqual(try Data(contentsOf: root.paths.vaultFile), bytes)
    }

    // MARK: İstemci politikası (gerçek XPC bağlantısı üzerinde)

    private func enforcer() -> ClientPolicyEnforcer {
        ClientPolicyEnforcer(file: root.paths.clientPolicyFile, owner: geteuid())
    }

    /// Bağlantı kabul edilmezse çağrı hata ile döner.
    private func isRejected(_ listener: NSXPCListener) async -> Bool {
        let client = client(listener)
        do {
            _ = try await client.profiles()
            return false
        } catch {
            return (error as? VPNServiceError) == .helperUnavailable
        }
    }

    func testNoPolicyFileRejectsEveryone() async throws {
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.paths.clientPolicyFile.path))
        let rejected = await isRejected(listen(policy: enforcer()))
        XCTAssertTrue(rejected)
    }

    func testInvalidRequirementTextRejectsWithoutException() async throws {
        for text in ["(((", "identifier", "", "cdhash H\"zz\" and"] {
            try ClientPolicy.write(ClientPolicyRecord(requirement: text, uid: UInt32(getuid()), build: 0), to: root.paths.clientPolicyFile)
            let rejected = await isRejected(listen(policy: enforcer()))
            XCTAssertTrue(rejected, text)
        }
    }

    /// Test sürecinin (xctest) kimliğine ve cdhash'ine sabitlenmiş şart; okunamazsa test atlanır.
    private func ownPinned() throws -> String {
        guard let own = TestSigning.own() else { throw XCTSkip("Test sürecinin imzası okunamadı") }
        guard let text = SigningRequirement.requirement(identifier: own.identifier, teamID: nil, cdhash: own.cdhash) else {
            throw XCTSkip("Test sürecinin kimliği şart metnine konamıyor: \(own.identifier)")
        }
        return text
    }

    func testWrongUserRejects() async throws {
        try ClientPolicy.write(ClientPolicyRecord(requirement: try ownPinned(), uid: UInt32(getuid()) + 1, build: 0), to: root.paths.clientPolicyFile)
        let rejected = await isRejected(listen(policy: enforcer()))
        XCTAssertTrue(rejected)
    }

    func testNonMatchingRequirementRejects() async throws {
        let other = try XCTUnwrap(SigningRequirement.requirement(identifier: "com.example.kimse", teamID: nil, cdhash: String(repeating: "ab", count: 20)))
        try ClientPolicy.write(ClientPolicyRecord(requirement: other, uid: UInt32(getuid()), build: 0), to: root.paths.clientPolicyFile)
        let rejected = await isRejected(listen(policy: enforcer()))
        XCTAssertTrue(rejected)
    }

    /// Şartı (kimlik + cdhash) sağlayan istemci kayıttaki derleme numarası ne olursa olsun kabul edilir: bağlantıda
    /// derleme numarasına ve sürecin diskteki koduna bakılmaz (ikilisi silinip yerine FIFO konan süreç kabul yolunu
    /// kilitleyemez). Zorlama `setCodeSigningRequirement` ile iletinin denetim belirtecine göre yapılır.
    func testPinnedRequirementAcceptsWhateverTheBuild() async throws {
        let pinned = try ownPinned()
        for build in [0, Int.max] {
            try ClientPolicy.write(ClientPolicyRecord(requirement: pinned, uid: UInt32(getuid()), build: build), to: root.paths.clientPolicyFile)
            let accepted = !(await isRejected(listen(policy: enforcer())))
            XCTAssertTrue(accepted, "build \(build): şartı sağlayan istemci kabul edilmeli")
        }
    }

    /// Test sürecini kapsayan ama cdhash'e sabitlenmemiş şart (yalnız kimlik ya da cdhash'i "veya" ile bırakan):
    /// aynı kimlikle imzalanmış sahte ya da eski istemciyi de geçirirdi. Kabul edilmez.
    func testRequirementWithoutCdhashRejectsEvenIfItMatches() async throws {
        guard let own = TestSigning.own() else { throw XCTSkip("Test sürecinin imzası okunamadı") }
        let unpinned = [
            "identifier \"\(own.identifier)\"",
            "identifier \"\(own.identifier)\" or cdhash H\"\(String(repeating: "00", count: 20))\"",
        ]
        for text in unpinned {
            try ClientPolicy.write(ClientPolicyRecord(requirement: text, uid: UInt32(getuid()), build: 0), to: root.paths.clientPolicyFile)
            let rejected = await isRejected(listen(policy: enforcer()))
            XCTAssertTrue(rejected, text)
        }
    }

    /// Kimlik doğru, cdhash başka bir ikilinin (eski derleme): kabul yolunda süreç ölçülmediği için bağlantı açılır,
    /// ama her ileti şarta göre denetlendiğinden hiçbir çağrı yanıt almaz.
    func testOtherCdhashIsRefusedOnEveryMessage() async throws {
        guard let own = TestSigning.own() else { throw XCTSkip("Test sürecinin imzası okunamadı") }
        let oldHash = try XCTUnwrap(TestSigning.cdhash(of: Fixtures.shared.clientBuild2))
        let text = try XCTUnwrap(SigningRequirement.requirement(identifier: own.identifier, teamID: nil, cdhash: oldHash))
        try ClientPolicy.write(ClientPolicyRecord(requirement: text, uid: UInt32(getuid()), build: 0), to: root.paths.clientPolicyFile)
        let listener = listen(policy: enforcer())
        let rejected = await isRejected(listener)
        XCTAssertTrue(rejected)
        let client = client(listener)
        do {
            try await client.save(sampleProfile(), newPassword: Secret(password))
            XCTFail("kayıt reddedilmeliydi")
        } catch {
            XCTAssertEqual(error as? VPNServiceError, .helperUnavailable)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.paths.vaultFile.path), "hiçbir ileti işlenmemeli")
    }
}
