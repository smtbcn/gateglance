import Foundation

public enum FakeScenario: String, CaseIterable, Sendable {
    case success
    case wrongPassword
    case certificateChanged
    case dropsAfter
    case slowDisconnect
    case external
}

/// Sahte hizmetin bekleme süreleri. Testte sıfır kullanılır.
public struct FakeTimings: Sendable {
    public var step: Duration
    public var drop: Duration
    public var disconnect: Duration
    public var slowDisconnect: Duration

    public init(step: Duration, drop: Duration, disconnect: Duration, slowDisconnect: Duration) {
        self.step = step
        self.drop = drop
        self.disconnect = disconnect
        self.slowDisconnect = slowDisconnect
    }

    public static let zero = FakeTimings(step: .zero, drop: .zero, disconnect: .zero, slowDisconnect: .zero)
    public static let demo = FakeTimings(step: .milliseconds(600), drop: .seconds(8), disconnect: .milliseconds(400), slowDisconnect: .seconds(6))
}

/// Bellekte çalışan sahte hizmet: hiçbir süreç başlatmaz, ağa dokunmaz, diske yazmaz.
/// Durumları gerçek `TunnelMachine` üzerinden, openfortivpn günlük satırları taklit edilerek üretir.
public actor FakeVPNService: VPNService {
    /// `certificateChanged` senaryosunda sunucunun "yeni" gösterdiği parmak izi.
    public static let changedCertificate = String(repeating: "ab12", count: 16)

    public nonisolated let isSimulated = true

    private struct Stored {
        var profile: VPNProfile
        var password: Secret?
    }

    private var stored: [Stored] = []
    private var machine = TunnelMachine()
    private var continuations: [UUID: AsyncStream<TunnelStatus>.Continuation] = [:]
    private var script: Task<Void, Never>?
    private var generation = 0
    private let scenario: FakeScenario
    private let timings: FakeTimings

    public init(scenario: FakeScenario = .success, timings: FakeTimings = .demo, seed: [(VPNProfile, Secret?)] = []) {
        self.scenario = scenario
        self.timings = timings
        var initial = seed.map { Stored(profile: $0.0, password: $0.1) }
        Self.normalizeDefault(&initial, preferring: nil)
        stored = initial
        var start = TunnelMachine()
        if scenario == .external { start.handle(.externalAppeared) }
        machine = start
    }

    // MARK: VPNService

    public func profiles() -> [ProfileEntry] {
        stored.map { ProfileEntry(profile: $0.profile, hasPassword: $0.password != nil) }
    }

    public func save(_ profile: VPNProfile, newPassword: Secret?) throws {
        var errors = ProfileValidator.validate(profile).errors
        if let newPassword, let issue = ProfileValidator.validatePassword(newPassword) {
            errors[.password] = issue.message
        }
        let index = stored.firstIndex { $0.profile.id == profile.id }
        if index == nil, newPassword == nil { errors[.password] = "Şifre boş olamaz." }
        guard errors.isEmpty else { throw VPNServiceError.invalid(errors) }

        if let index {
            stored[index].profile = profile
            if let newPassword { stored[index].password = newPassword }
        } else {
            stored.append(Stored(profile: profile, password: newPassword))
        }
        Self.normalizeDefault(&stored, preferring: profile.isDefault ? profile.id : nil)
    }

    public func delete(id: UUID) throws {
        guard let index = stored.firstIndex(where: { $0.profile.id == id }) else { throw VPNServiceError.notFound }
        if machine.status.profileID == id, machine.status.state.isActive { throw VPNServiceError.profileInUse }
        stored.remove(at: index)
        Self.normalizeDefault(&stored, preferring: nil)
    }

    public func setDefault(id: UUID) throws {
        guard stored.contains(where: { $0.profile.id == id }) else { throw VPNServiceError.notFound }
        Self.normalizeDefault(&stored, preferring: id)
    }

    public func connect(id: UUID) throws {
        guard let entry = stored.first(where: { $0.profile.id == id }) else { throw VPNServiceError.notFound }
        guard entry.password != nil else { throw VPNServiceError.passwordMissing }
        if machine.status.state == .external { throw VPNServiceError.externalActive }
        if machine.status.state.isActive { throw VPNServiceError.alreadyActive }
        let validation = ProfileValidator.validate(entry.profile)
        guard validation.isValid else { throw VPNServiceError.invalid(validation.errors) }

        generation += 1
        let mine = generation
        feed(.connectRequested(profileID: id, knownCerts: entry.profile.trustedCerts))
        script = Task { await self.runConnect(profile: entry.profile, generation: mine) }
    }

    public func disconnect() {
        switch machine.status.state {
        case .connecting, .on:
            generation += 1
            let mine = generation
            script?.cancel()
            feed(.disconnectRequested)
            script = Task { await self.runDisconnect(generation: mine) }
        case .dropped, .failed:
            feed(.disconnectRequested)
        default:
            break
        }
    }

    public func statusUpdates() -> AsyncStream<TunnelStatus> {
        let id = UUID()
        let (stream, continuation) = AsyncStream.makeStream(of: TunnelStatus.self)
        continuation.yield(machine.status)
        continuations[id] = continuation
        continuation.onTermination = { [weak self] _ in
            Task { await self?.removeContinuation(id) }
        }
        return stream
    }

    // MARK: Test ve gösterim yardımcıları

    public func currentStatus() -> TunnelStatus { machine.status }

    /// Çalışan senaryo bitene kadar bekler (testte sıfır sürelerle deterministik ilerlemek için).
    public func settle() async {
        while let running = script {
            await running.value
            if script == running { script = nil }
        }
    }

    public func simulateExternalAppeared() { feed(.externalAppeared) }
    public func simulateExternalGone() { feed(.externalGone) }
    public func simulateLinkLost() { feed(.linkLost) }

    // MARK: Senaryolar

    private func runConnect(profile: VPNProfile, generation mine: Int) async {
        func alive() -> Bool { !Task.isCancelled && generation == mine }

        await pause(timings.step)
        guard alive() else { return }
        feed(.logLine("INFO:  Connected to gateway."))
        await pause(timings.step)
        guard alive() else { return }

        switch scenario {
        case .wrongPassword:
            feed(.logLine("ERROR:  Could not authenticate to gateway. Please check the password, client certificate, etc."))
            feed(.processExited(code: 1))
        case .certificateChanged where !profile.trustedCerts.contains(Self.changedCertificate):
            let digest = Self.changedCertificate
            feed(.logLine("ERROR:  Gateway certificate validation failed, and the certificate digest is not in the local whitelist. If you trust it, rerun with:"))
            feed(.logLine("ERROR:      --trusted-cert \(digest)"))
            feed(.logLine("ERROR:  or add this line to your configuration file:"))
            feed(.logLine("ERROR:      trusted-cert = \(digest)"))
            feed(.processExited(code: 1))
        default:
            feed(.logLine("INFO:  Authenticated."))
            feed(.logLine("INFO:  Tunnel is up and running."))
            if scenario == .dropsAfter {
                await pause(timings.drop)
                guard alive() else { return }
                feed(.processExited(code: nil))
            }
        }
    }

    private func runDisconnect(generation mine: Int) async {
        await pause(scenario == .slowDisconnect ? timings.slowDisconnect : timings.disconnect)
        guard !Task.isCancelled, generation == mine else { return }
        feed(.logLine("INFO:  Closed connection to gateway."))
        feed(.processExited(code: 0))
    }

    private func pause(_ duration: Duration) async {
        if duration > .zero { try? await Task.sleep(for: duration) }
    }

    // MARK: İç

    private func feed(_ event: TunnelEvent) {
        let before = machine.status
        machine.handle(event)
        if machine.status != before {
            for continuation in continuations.values { continuation.yield(machine.status) }
        }
    }

    private func removeContinuation(_ id: UUID) {
        continuations[id] = nil
    }

    /// Her zaman en çok bir varsayılan olur; liste doluysa en az bir varsayılan vardır.
    private static func normalizeDefault(_ items: inout [Stored], preferring id: UUID?) {
        guard !items.isEmpty else { return }
        let chosen = id ?? items.first(where: { $0.profile.isDefault })?.profile.id ?? items[0].profile.id
        for index in items.indices { items[index].profile.isDefault = items[index].profile.id == chosen }
    }
}
