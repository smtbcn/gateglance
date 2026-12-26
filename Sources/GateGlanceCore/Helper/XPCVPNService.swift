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

/// Bir sürekliliğin yalnız bir kez sürdürülmesini sağlar.
private final class OnceContinuation: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Data, Error>?

    init(_ continuation: CheckedContinuation<Data, Error>) { self.continuation = continuation }

    func resume(_ result: Result<Data, Error>) {
        lock.lock()
        let pending = continuation
        continuation = nil
        lock.unlock()
        pending?.resume(with: result)
    }
}

/// Yardımcıyla XPC üzerinden konuşan hizmet. Şifre yalnız `save` ile gider; hiçbir yanıtta şifre yoktur.
public final class XPCVPNService: VPNService, @unchecked Sendable {
    public let isSimulated = false

    private let connection: NSXPCConnection
    private let hub = StatusHub()
    private let authorizationProvider: @Sendable () async -> Data?

    /// `connection` yeni oluşturulmuş olmalı; arayüzler burada kurulur ve bağlantı sürdürülür.
    public init(connection: NSXPCConnection, authorizationProvider: @escaping @Sendable () async -> Data? = { nil }) {
        self.connection = connection
        self.authorizationProvider = authorizationProvider
        connection.remoteObjectInterface = NSXPCInterface(with: HelperXPC.self)
        connection.exportedInterface = NSXPCInterface(with: HelperClientXPC.self)
        connection.exportedObject = ClientReceiver(hub: hub)
        connection.interruptionHandler = { [weak self] in
            // Yardımcı yeniden başlatıldıysa güncel durumu yeniden çek.
            Task { await self?.pullStatus() }
        }
        connection.resume()
    }

    /// Üretim: mach hizmetine bağlanır. `requirement` varsa karşı tarafın imzası bu şarta uymalıdır
    /// (şart metni önce `SecRequirementCreateWithString` ile doğrulanır; geçersizse nil döner).
    public convenience init?(
        machServiceName: String = HelperServiceNames.main, requirement: String?,
        authorizationProvider: @escaping @Sendable () async -> Data? = { nil }
    ) {
        let connection = NSXPCConnection(machServiceName: machServiceName, options: .privileged)
        if let requirement {
            guard SigningRequirement.isValid(requirement) else { return nil }
            connection.setCodeSigningRequirement(requirement)
        }
        self.init(connection: connection, authorizationProvider: authorizationProvider)
    }

    public func invalidate() { connection.invalidate() }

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
        // Şifre XPC için bir Data'ya kopyalanır; kopya gönderimden sonra serbest bırakılır.
        let passwordData = password.map { secret in secret.withUnsafeBytes { Data($0) } }
        let _: Empty = try await call {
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
        _ body: @escaping (HelperXPC, @escaping (Data) -> Void) -> Void
    ) async throws -> V {
        let data: Data = try await withCheckedThrowingContinuation { continuation in
            let once = OnceContinuation(continuation)
            let proxy = connection.remoteObjectProxyWithErrorHandler { _ in
                once.resume(.failure(VPNServiceError.helperUnavailable))
            }
            guard let remote = proxy as? HelperXPC else {
                once.resume(.failure(VPNServiceError.helperUnavailable))
                return
            }
            body(remote) { once.resume(.success($0)) }
        }
        return try Reply<V>.decode(data)
    }
}
