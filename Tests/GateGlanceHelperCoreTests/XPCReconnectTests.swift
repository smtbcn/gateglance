import XCTest
@testable import GateGlanceCore
@testable import GateGlanceHelperCore

private struct AcceptAll: ConnectionPolicy {
    func prepare(_ connection: NSXPCConnection) -> Bool { true }
}

private struct RejectAll: ConnectionPolicy {
    func prepare(_ connection: NSXPCConnection) -> Bool { false }
}

private final class StatusLog: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [TunnelStatus] = []
    func add(_ status: TunnelStatus) { lock.lock(); items.append(status); lock.unlock() }
    var all: [TunnelStatus] { lock.lock(); defer { lock.unlock() }; return items }
}

/// Fabrikanın verdiği bağlantıların hedefi ve kaydı: "yardımcı geri geldi" ve "bağlantı koptu" bunlarla taklit edilir.
private final class Target: @unchecked Sendable {
    private let lock = NSLock()
    private var endpoint: NSXPCListenerEndpoint?
    private var created: [NSXPCConnection] = []

    func point(at listener: NSXPCListener) { lock.lock(); endpoint = listener.endpoint; lock.unlock() }

    func make() -> NSXPCConnection? {
        lock.lock()
        defer { lock.unlock() }
        guard let endpoint else { return nil }
        let connection = NSXPCConnection(listenerEndpoint: endpoint)
        created.append(connection)
        return connection
    }

    var count: Int { lock.lock(); defer { lock.unlock() }; return created.count }
    /// En son kurulan bağlantıyı istemci tarafında düşürür.
    func dropLatest() { lock.lock(); let latest = created.last; lock.unlock(); latest?.invalidate() }
}

/// Yardımcıya ulaşılamayınca yeniden bağlanma: durum akışı aynı kalır, VPN kendiliğinden bağlanmaz.
final class XPCReconnectTests: XCTestCase {
    var root: TestRoot!
    var tunnel: TunnelController!
    var service: HelperService!
    var listeners: [NSXPCListener] = []
    var delegates: [NSObject] = []
    var clients: [XPCVPNService] = []
    var pids: [Int32] = []
    let password = "xpc-gizli-7731"

    override func setUpWithError() throws {
        root = try TestRoot()
        try root.setScenario("success", password: password)
        let vault = VaultStore(paths: root.paths, keys: KeyManager(file: root.paths.keyFile, providers: [FileKeyProvider()]))
        tunnel = TunnelController(paths: root.paths, source: VaultProfileSource(vault: vault), scanner: StubScanner(), timings: .fast)
        service = HelperService(vault: vault, tunnel: tunnel, gate: RecordingGate())
    }

    override func tearDown() async throws {
        for client in clients { client.invalidate() }
        for listener in listeners { listener.invalidate() }
        await tunnel?.shutdown()
        XCTAssertEqual(root?.cleanup() ?? [], [], "kalan süreç olmamalı")
        for pid in pids { XCTAssertTrue(TestProcesses.isGone(pid)) }
    }

    private func listen(policy: ConnectionPolicy) -> NSXPCListener {
        let listener = NSXPCListener.anonymous()
        let delegate = HelperListenerDelegate(service: service, policy: policy)
        listener.delegate = delegate
        listener.resume()
        listeners.append(listener)
        delegates.append(delegate)
        return listener
    }

    private func client(_ target: Target) -> XPCVPNService {
        let client = XPCVPNService(makeConnection: { target.make() })
        clients.append(client)
        return client
    }

    private func collect(_ stream: AsyncStream<TunnelStatus>) -> StatusLog {
        let log = StatusLog()
        Task { for await status in stream { log.add(status) } }
        return log
    }

    func testRetryRebuildsConnectionAndKeepsTheSameStream() async throws {
        let target = Target()
        target.point(at: listen(policy: RejectAll()))
        let client = client(target)

        // Yardımcıya ulaşılamıyor: çağrılar helperUnavailable, akış "yardımcı yok" durumunda.
        do {
            _ = try await client.profiles()
            XCTFail()
        } catch { XCTAssertEqual(error as? VPNServiceError, .helperUnavailable) }
        let log = collect(await client.statusUpdates())
        let missing = await eventually { log.all.first == TunnelStatus(state: .failed(.helperMissing)) }
        XCTAssertTrue(missing, "\(log.all)")

        // Yardımcı hâlâ yok: yeniden dene başarısız döner, durum aynı kalır.
        let failedRetry = await client.reconnect()
        XCTAssertFalse(failedRetry)
        XCTAssertEqual(log.all.last, TunnelStatus(state: .failed(.helperMissing)))

        // Yardımcı geldi: aynı istemci ve aynı akış güncel durumu alır, liste okunur.
        target.point(at: listen(policy: AcceptAll()))
        let retried = await client.reconnect()
        XCTAssertTrue(retried)
        let off = await eventually { log.all.last == .off }
        XCTAssertTrue(off, "\(log.all)")
        let listed = try await client.profiles()
        XCTAssertEqual(listed, [])

        // Yeniden denemek VPN bağlamaz.
        let tracked = await tunnel.trackedProcessID()
        XCTAssertNil(tracked)
        let status = await tunnel.status()
        XCTAssertEqual(status, .off)
        XCTAssertFalse(log.all.contains { $0.state == .connecting || $0.state.isOn })
    }

    func testStreamKeepsDeliveringEventsAfterConnectionDropAndRetry() async throws {
        let target = Target()
        target.point(at: listen(policy: AcceptAll()))
        let client = client(target)
        let profile = sampleProfile()
        try await client.save(profile, newPassword: Secret(password))
        let log = collect(await client.statusUpdates())
        let started = await eventually { log.all.first == .off }
        XCTAssertTrue(started, "\(log.all)")

        // Bağlantı düşer: akışa "yardımcı yok" gelir, çağrılar helperUnavailable ile döner.
        target.dropLatest()
        let dropped = await eventually { log.all.last == TunnelStatus(state: .failed(.helperMissing)) }
        XCTAssertTrue(dropped, "\(log.all)")
        do {
            _ = try await client.profiles()
            XCTFail()
        } catch { XCTAssertEqual(error as? VPNServiceError, .helperUnavailable) }

        // Yeniden dene: yeni bağlantı kurulur, durum .off olarak gelir ve hâlâ bağlanmış bir şey yoktur.
        let before = target.count
        let retried = await client.reconnect()
        XCTAssertTrue(retried)
        XCTAssertEqual(target.count, before + 1)
        let off = await eventually { log.all.last == .off }
        XCTAssertTrue(off, "\(log.all)")
        let tracked = await tunnel.trackedProcessID()
        XCTAssertNil(tracked)

        // Olay akışı yeniden kurulmuş: sonraki bağlantının olayları aynı akışa düşer.
        try await client.connect(id: profile.id)
        if let pid = await tunnel.trackedProcessID() { pids.append(pid) }
        let up = await eventually { log.all.last?.state.isOn == true }
        XCTAssertTrue(up, "\(log.all)")
        await client.disconnect()
        let down = await eventually { log.all.last == .off }
        XCTAssertTrue(down, "\(log.all)")
    }

    func testRetryAfterCloseDoesNothing() async throws {
        let target = Target()
        target.point(at: listen(policy: AcceptAll()))
        let client = client(target)
        client.invalidate()
        let before = target.count
        let retried = await client.reconnect()
        XCTAssertFalse(retried)
        XCTAssertEqual(target.count, before)
    }
}
