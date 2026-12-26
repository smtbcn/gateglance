import Foundation

public enum TunnelEvent: Equatable, Sendable {
    /// `knownCerts`: profilde kayıtlı parmak izleri (sertifika değişiminde "eski" olarak gösterilir).
    case connectRequested(profileID: UUID, knownCerts: [String])
    case disconnectRequested
    case logLine(String)
    case processExited(code: Int32?)
    case externalAppeared
    case externalGone
    case linkLost
    /// Süreç başlatılamadı (kopya yok, ayar yazılamadı vb.).
    case launchFailed(TunnelFailure)
    /// Kapatma isteğinden sonra süre doldu, süreç hâlâ yaşıyor.
    case closeTimedOut
}

/// Saf durum makinesi. Dışarıya hiçbir şey yapmaz; yalnız olaylarla durum değiştirir.
/// Geçersiz olay durumu bozmaz. Kopunca kendiliğinden yeniden bağlanmaz.
public struct TunnelMachine: Sendable {
    public private(set) var status: TunnelStatus

    private var knownCerts: [String] = []
    private var lastError: TunnelFailure?
    private var reachedGateway = false

    public init(status: TunnelStatus = .off) {
        self.status = status
    }

    @discardableResult
    public mutating func handle(_ event: TunnelEvent, at now: Date = Date()) -> TunnelStatus {
        let before = status.state
        apply(event, at: now)
        if status.state != before { status.closeStuck = false }
        if !status.state.isActive { status.externalAlongside = false }
        return status
    }

    private mutating func apply(_ event: TunnelEvent, at now: Date) {
        switch event {
        case .connectRequested(let id, let certs):
            switch status.state {
            case .off, .dropped, .failed:
                knownCerts = certs
                lastError = nil
                reachedGateway = false
                status = TunnelStatus(state: .connecting, profileID: id)
            default:
                break  // Açık/açılan/kapanan bağlantı varken ve dışarıdan açıkken yeni istek yok sayılır.
            }

        case .disconnectRequested:
            switch status.state {
            case .connecting, .on:
                status.state = .disconnecting
            case .dropped, .failed:
                status = .off  // Uyarıyı kapatır.
            default:
                break
            }

        case .logLine(let line):
            guard let parsed = LogParser.parse(line) else { break }
            handle(log: parsed, at: now)

        case .processExited:
            switch status.state {
            case .disconnecting:
                status = .off
            case .connecting:
                status.state = .failed(lastError ?? (reachedGateway ? .other("Bağlantı kurulamadı.") : .unreachable))
            case .on:
                status.state = .dropped
            default:
                break
            }

        case .externalAppeared:
            switch status.state {
            case .off, .dropped, .failed:
                status = TunnelStatus(state: .external, profileID: nil)
            case .connecting, .on, .disconnecting:
                status.externalAlongside = true  // Kendi tünelin durumu değişmez, yalnız uyarı yanar.
            case .external:
                break
            }

        case .externalGone:
            if status.state == .external {
                status = .off
            } else {
                status.externalAlongside = false
            }

        case .linkLost:
            if status.state.isOn { status.state = .dropped }

        case .launchFailed(let failure):
            if status.state == .connecting { status.state = .failed(failure) }

        case .closeTimedOut:
            if status.state == .disconnecting { status.closeStuck = true }
        }
    }

    private mutating func handle(log event: LogEvent, at now: Date) {
        guard status.state == .connecting else { return }
        switch event {
        case .connectedToGateway, .authenticated:
            reachedGateway = true
        case .tunnelUp:
            reachedGateway = true
            status.state = .on(since: now)
        case .closedConnection:
            break
        case .authenticationFailed:
            // Doğrulama kodu istemi görüldüyse ardından gelen "Could not authenticate" onu ezmez.
            if lastError == nil { lastError = .wrongPassword }
        case .unreachable:
            if lastError == nil { lastError = .unreachable }
        case .certificateValidationFailed(let digest):
            reachedGateway = true
            lastError = .certificateChanged(old: knownCerts, new: digest)
        case .certificateDigest(let digest):
            // Parmak izi yalnız sertifika hatasından sonra, ilk görüleni alınır.
            if case .certificateChanged(let old, nil)? = lastError {
                lastError = .certificateChanged(old: old, new: digest)
            }
        case .otpRequested:
            lastError = .otpRequired
        }
    }
}
