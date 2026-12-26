import Foundation

/// Durum akışı dağıtıcısı: son durumu tutar, abonelere iletir.
final class StatusHub: @unchecked Sendable {
    private let lock = NSLock()
    private var continuations: [UUID: AsyncStream<TunnelStatus>.Continuation] = [:]
    private var last: TunnelStatus?

    func subscribe(initial: TunnelStatus) -> AsyncStream<TunnelStatus> {
        let id = UUID()
        let (stream, continuation) = AsyncStream.makeStream(of: TunnelStatus.self)
        lock.lock()
        continuations[id] = continuation
        let start = last ?? initial
        lock.unlock()
        continuation.yield(start)
        continuation.onTermination = { [weak self] _ in
            self?.lock.lock()
            self?.continuations[id] = nil
            self?.lock.unlock()
        }
        return stream
    }

    func publish(_ status: TunnelStatus) {
        lock.lock()
        last = status
        let targets = Array(continuations.values)
        lock.unlock()
        for continuation in targets { continuation.yield(status) }
    }
}

/// Yardımcıdan gelen durum geri çağrılarını alır.
final class ClientReceiver: NSObject, HelperClientXPC {
    private let hub: StatusHub
    init(hub: StatusHub) { self.hub = hub }

    func statusChanged(_ status: Data) {
        guard let decoded = try? JSONDecoder().decode(TunnelStatus.self, from: status) else { return }
        hub.publish(decoded)
    }
}

/// Yardımcıyla XPC üzerinden konuşan hizmet. VPN şifresi yalnız `save` ile gider ve hiçbir yanıtta dönmez.
/// Aynı bağlantı `SSHServerService` çağrılarını da taşır (`XPCSSHServerService.swift`); yanıtında sır olan tek
/// çağrı `loginSecret`tir. Her çağrının süresi sınırlıdır (`HelperCallTimeouts`): yanıt gelmezse `helperUnavailable`.
public final class XPCVPNService: VPNService, @unchecked Sendable {
    public let isSimulated = false

    private let lock = NSLock()
    private var connection: NSXPCConnection?
    private var closed = false
    private let makeConnection: @Sendable () -> NSXPCConnection?
    private let hub = StatusHub()
    let authorizationProvider: @Sendable () async -> Data?
    let timeouts: HelperCallTimeouts

    /// `makeConnection` her çağrıda yeni oluşturulmuş bir bağlantı vermelidir; arayüzler burada kurulur ve bağlantı
    /// sürdürülür. Yeniden bağlanmada eski bağlantı kapatılır, fabrikadan yenisi alınır.
    public init(
        makeConnection: @escaping @Sendable () -> NSXPCConnection?,
        authorizationProvider: @escaping @Sendable () async -> Data? = { nil },
        timeouts: HelperCallTimeouts = .standard
    ) {
        self.makeConnection = makeConnection
        self.authorizationProvider = authorizationProvider
        self.timeouts = timeouts
        connection = install(makeConnection())
    }

    /// Üretim: mach hizmetine bağlanır. `requirement` varsa karşı tarafın imzası bu şarta uymalıdır
    /// (şart metni önce `SecRequirementCreateWithString` ile doğrulanır; geçersizse nil döner).
    public convenience init?(
        machServiceName: String = HelperServiceNames.main, requirement: String?,
        authorizationProvider: @escaping @Sendable () async -> Data? = { nil }
    ) {
        if let requirement, !SigningRequirement.isValid(requirement) { return nil }
        self.init(makeConnection: {
            let connection = NSXPCConnection(machServiceName: machServiceName, options: .privileged)
            if let requirement { connection.setCodeSigningRequirement(requirement) }
            return connection
        }, authorizationProvider: authorizationProvider)
    }

    private func install(_ connection: NSXPCConnection?) -> NSXPCConnection? {
        guard let connection else { return nil }
        connection.remoteObjectInterface = NSXPCInterface(with: HelperXPC.self)
        connection.exportedInterface = NSXPCInterface(with: HelperClientXPC.self)
        connection.exportedObject = ClientReceiver(hub: hub)
        connection.interruptionHandler = { [weak self] in
            // Yardımcı yeniden başlatıldıysa güncel durumu yeniden çek.
            Task { await self?.pullStatus() }
        }
        connection.invalidationHandler = { [weak self, weak connection] in
            // Bağlantı kalıcı olarak koptu (hizmet yok, imza şartı tutmadı). Yenisi yalnız `reconnect` ile kurulur.
            guard let self, let connection, self.isCurrent(connection) else { return }
            self.hub.publish(TunnelStatus(state: .failed(.helperMissing)))
        }
        connection.resume()
        return connection
    }

    private func isCurrent(_ candidate: NSXPCConnection) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return !closed && connection === candidate
    }

    private var isClosed: Bool {
        lock.lock()
        defer { lock.unlock() }
        return closed
    }

    /// Yeni bağlantıyı yerleştirir, eskisini döndürür.
    private func replaceConnection(with fresh: NSXPCConnection?) -> NSXPCConnection? {
        lock.lock()
        defer { lock.unlock() }
        let old = connection
        connection = fresh
        return old
    }

    /// O anki bağlantı; `reconnect` sonrası yenisi. SSH çağrıları da bunu kullanır.
    var currentConnection: NSXPCConnection? {
        lock.lock()
        defer { lock.unlock() }
        return connection
    }

    public func invalidate() {
        lock.lock()
        closed = true
        let old = connection
        connection = nil
        lock.unlock()
        old?.invalidate()
    }

    // MARK: VPNService

    public func profiles() async throws -> [ProfileEntry] {
        let wire: [WireProfileEntry] = try await call { $0.listProfiles(reply: $1) }
        return wire.map(\.entry)
    }

    public func save(_ profile: VPNProfile, newPassword: Secret?) async throws {
        do {
            try await send(profile, password: newPassword, authorization: nil)
        } catch VPNServiceError.authorizationRequired {
            guard let form = await authorizationProvider() else { throw VPNServiceError.authorizationRequired }
            try await send(profile, password: newPassword, authorization: form)
        }
    }

    private func send(_ profile: VPNProfile, password: Secret?, authorization: Data?) async throws {
        guard let profileData = try? JSONEncoder().encode(profile) else { throw VPNServiceError.helperUnavailable }
        // Şifre `Secret.wipingCopy()` ile gider (SSH sırları gibi): XPC iletiyi kodladıktan sonra kopya bırakılınca sıfırlanır.
        let passwordData = password?.wipingCopy()
        // Dış biçimli istekte yardımcı onay penceresini bekleyebilir: uzun ama sonlu süre.
        let timeout = authorization == nil ? timeouts.ordinary : timeouts.approval
        let _: Empty = try await call(timeout: timeout) {
            $0.saveProfile(profileData, password: passwordData, authorization: authorization, reply: $1)
        }
    }

    public func delete(id: UUID) async throws {
        let _: Empty = try await call { $0.deleteProfile(id.uuidString, reply: $1) }
    }

    public func connect(id: UUID) async throws {
        let _: Empty = try await call { $0.connect(id.uuidString, reply: $1) }
    }

    public func disconnect() async {
        let _: Empty? = try? await call { $0.disconnect(reply: $1) }
    }

    public func forceClose() async throws {
        let _: Empty = try await call { $0.forceClose(reply: $1) }
    }

    public func refresh() async {
        if let status: TunnelStatus = try? await call({ $0.refreshStatus(reply: $1) }) { hub.publish(status) }
    }

    public func helperInfo() async -> HelperInfo? {
        try? await call { $0.helperInfo(reply: $1) }
    }

    /// Bağlantıyı baştan kurar, durumu çeker ve yardımcı yanıt verdi mi bildirir. Hiçbir bağlantı işi başlatmaz;
    /// durum akışı aynı kalır, yeni durum ona gelir.
    public func reconnect() async -> Bool {
        guard !isClosed else { return false }
        let fresh = install(makeConnection())
        replaceConnection(with: fresh)?.invalidate()
        do {
            hub.publish(try await current())
            return true
        } catch {
            hub.publish(TunnelStatus(state: .failed(.helperMissing)))
            return false
        }
    }

    public func statusUpdates() async -> AsyncStream<TunnelStatus> {
        let initial = (try? await current()) ?? TunnelStatus(state: .failed(.helperMissing))
        return hub.subscribe(initial: initial)
    }

    // MARK: İç

    private func current() async throws -> TunnelStatus {
        try await call { $0.currentStatus(reply: $1) }
    }

    private func pullStatus() async {
        hub.publish((try? await current()) ?? TunnelStatus(state: .failed(.helperMissing)))
    }

    private func call<V: Codable & Sendable>(
        timeout: Duration? = nil, _ body: @escaping (HelperXPC, @escaping (Data) -> Void) -> Void
    ) async throws -> V {
        let limit = timeout ?? timeouts.ordinary
        let data: Data = try await withCheckedThrowingContinuation { continuation in
            let once = TimedResume<Data>(continuation)
            guard let connection = currentConnection else {
                once.resume(.failure(VPNServiceError.helperUnavailable))
                return
            }
            let proxy = connection.remoteObjectProxyWithErrorHandler { _ in
                once.resume(.failure(VPNServiceError.helperUnavailable))
            }
            guard let remote = proxy as? HelperXPC else {
                once.resume(.failure(VPNServiceError.helperUnavailable))
                return
            }
            once.expire(after: limit, with: VPNServiceError.helperUnavailable)
            body(remote) { once.resume(.success($0)) }
        }
        return try Reply<V>.decode(data)
    }
}
