import Foundation

/// Menü çubuğu simgesinin türü. Renk ve şekil arayüzde bu türden seçilir.
public enum StatusIconKind: Equatable, Sendable {
    case noProfile, off, connecting, on, disconnecting, dropped, failed, external
    /// Tünel açık sayılıyor ama denetim adresi yanıt vermiyor.
    case noResponse
}

/// Arayüzden bağımsız, test edilebilir görünüm kuralları.
public enum StatusPresentation {
    public static func iconKind(status: TunnelStatus, noResponse: Bool, hasProfiles: Bool) -> StatusIconKind {
        switch status.state {
        case .off: return hasProfiles ? .off : .noProfile
        case .connecting: return .connecting
        case .on: return noResponse ? .noResponse : .on
        case .disconnecting: return .disconnecting
        case .dropped: return .dropped
        case .failed: return .failed
        case .external: return .external
        }
    }

    /// Menü çubuğu simgesinin erişilebilirlik etiketi ve araç ipucu.
    public static func summary(status: TunnelStatus, entries: [ProfileEntry], noResponse: Bool) -> String {
        if status.state == .external { return "GateGlance: başka bir VPN açık" }
        if entries.isEmpty { return "GateGlance: profil yok" }
        // Etkin profil yoksa tek profilin adı kullanılır; birden çoksa ad verilmez.
        let active = entries.first { $0.id == status.profileID }
        let name = (active ?? (entries.count == 1 ? entries.first : nil))?.profile.name ?? "VPN"
        let word: String
        switch status.state {
        case .off: word = "kapalı"
        case .connecting: word = "açılıyor"
        case .on: word = noResponse ? "açık, denetim adresi yanıt vermiyor" : "açık"
        case .disconnecting: word = status.closeStuck ? "kapanmıyor" : "kapanıyor"
        case .dropped: word = "koptu"
        case .failed(let failure): word = "hata, \(failure.shortName)"
        case .external: word = "açık"
        }
        return "GateGlance: \(name) \(word)"
    }
}

/// Canlılık denetiminin saf kısmı: açıkken art arda `threshold` başarısızlık "yanıt yok" sayılır.
public struct ProbeTracker: Equatable, Sendable {
    public let threshold: Int
    public private(set) var consecutiveFailures = 0

    public init(threshold: Int = 3) {
        self.threshold = threshold
    }

    public var noResponse: Bool { consecutiveFailures >= threshold }

    @discardableResult
    public mutating func record(success: Bool) -> Bool {
        consecutiveFailures = success ? 0 : consecutiveFailures + 1
        return noResponse
    }

    public mutating func reset() { consecutiveFailures = 0 }
}

/// Uygulamanın (root olmayan) yaptığı TCP denemesini aralıkla çalıştırır. Yalnız `start`/`stop` arasında yoklar.
public actor ProbeMonitor {
    private var tracker: ProbeTracker
    private var task: Task<Void, Never>?
    private let interval: Duration
    private let probe: @Sendable (String) async -> Bool
    private let onChange: @Sendable (Bool) -> Void

    public init(
        interval: Duration = .seconds(15),
        threshold: Int = 3,
        probe: @escaping @Sendable (String) async -> Bool,
        onChange: @escaping @Sendable (Bool) -> Void
    ) {
        self.interval = interval
        self.tracker = ProbeTracker(threshold: threshold)
        self.probe = probe
        self.onChange = onChange
    }

    public func start(address: String) {
        stop()
        tracker.reset()
        let probe = self.probe
        let interval = self.interval
        task = Task { [weak self] in
            while !Task.isCancelled {
                let ok = await probe(address)
                if Task.isCancelled { return }
                await self?.record(ok)
                do { try await Task.sleep(for: interval) } catch { return }
            }
        }
    }

    public func stop() {
        task?.cancel()
        task = nil
        if tracker.noResponse { onChange(false) }
        tracker.reset()
    }

    private func record(_ success: Bool) {
        let before = tracker.noResponse
        let after = tracker.record(success: success)
        if after != before { onChange(after) }
    }
}
