import GateGlanceCore
import SwiftUI

/// Bir sunucunun satırda ve ayrıntıda gösterilen durumu: nokta rengi, tek durum satırı, erişilebilirlik metni.
/// Satır ve ayrıntı ekranı aynı kaynaktan okur; öncelik sırası: uyarı, uygulanıyor, deneniyor, sonuç, durum.
@MainActor
struct ServerLine {
    struct Detail: Equatable {
        var symbol: String?
        var tone: SSHPresentation.Tone
        var text: String
        var lines: Int
    }

    let entry: SSHServerEntry
    let ssh: SSHModel
    let vpn: VPNModel

    private var server: SSHServer { entry.server }

    var isBusy: Bool { ssh.busy.contains(entry.id) }

    var vpnNeed: SSHPresentation.VPNNeed {
        SSHPresentation.vpnNeed(
            required: server.vpnProfileID, available: vpn.entries.map(\.id),
            active: vpn.status.profileID, activeIsOn: vpn.status.state.isOn
        )
    }

    var status: SSHPresentation.RowStatus {
        SSHPresentation.rowStatus(
            entry: entry, session: ssh.states[entry.id], vpn: vpnNeed, bypassWarning: ssh.bypassWarnings.contains(entry.id)
        )
    }

    var dotTone: StatusTone { Self.tone(status.tone, enabled: server.accessEnabled) }

    /// Durum satırı. Şifreli sunucuda gösterilecek başka durum yoksa kipin açıklaması yazılır.
    var detail: Detail? {
        if let notice = ssh.rowNotices[entry.id] {
            return Detail(symbol: "exclamationmark.triangle.fill", tone: .warning, text: notice, lines: 2)
        }
        if isBusy { return Detail(symbol: nil, tone: .neutral, text: "Uygulanıyor…", lines: 1) }
        if ssh.trying.contains(entry.id) { return Detail(symbol: nil, tone: .neutral, text: "Deneniyor…", lines: 1) }
        if let result = ssh.tryResults[entry.id] {
            return Detail(
                symbol: result.isSuccess ? "checkmark.circle.fill" : "xmark.octagon.fill",
                tone: result.isSuccess ? .good : .danger, text: result.text, lines: 2
            )
        }
        if let text = Self.detail(status.text, mode: server.mode) {
            return Detail(symbol: nil, tone: status.tone, text: text, lines: status.tone == .neutral || status.tone == .good ? 1 : 2)
        }
        if server.mode == .prompt {
            return Detail(symbol: nil, tone: .neutral, text: Self.promptSentence, lines: 2)
        }
        return Detail(symbol: nil, tone: .neutral, text: SSHPresentation.modeLabel(server.mode), lines: 1)
    }

    /// Ana sayfadaki satırın durum metni (kip öneki yok; kullanım ve son giriş bilgisiyle).
    func homeText(usage: ServerUsage?, lastEntry: Date?) -> String {
        SSHPresentation.homeStatus(
            entry: entry, session: ssh.states[entry.id], vpn: vpnNeed, bypassWarning: ssh.bypassWarnings.contains(entry.id),
            usage: usage, lastEntry: lastEntry
        )
    }

    static let promptSentence = SSHPresentation.promptHomeSentence

    /// Kip rozette ya da sütunda yazdığı için durum metnindeki "Şifreli · " öneki atılır.
    static func detail(_ text: String, mode: SSHMode) -> String? {
        let label = SSHPresentation.modeLabel(mode)
        if text == label { return nil }
        let prefix = label + " · "
        return text.hasPrefix(prefix) ? String(text.dropFirst(prefix.count)) : text
    }

    var accessibilityStatus: String {
        let text = ssh.rowNotices[entry.id] ?? status.text.replacingOccurrences(of: " · ", with: ", ")
        return server.accessEnabled ? text : text + ", erişim kapalı"
    }

    static func tone(_ tone: SSHPresentation.Tone, enabled: Bool) -> StatusTone {
        guard enabled else { return .neutral }
        switch tone {
        case .neutral: return .neutral
        case .good: return .good
        case .warning: return .warning
        case .danger: return .danger
        }
    }

    static func color(_ tone: SSHPresentation.Tone) -> Color {
        switch tone {
        case .neutral: return Color.secondaryText
        case .good: return .toneGood
        case .warning: return .toneWarning
        case .danger: return .toneDanger
        }
    }
}

/// Durum satırı: isteğe bağlı simge ve metin (tek ya da iki satır; iki satırda kesilmez).
struct ServerLineText: View {
    let detail: ServerLine.Detail

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 3) {
            if let symbol = detail.symbol {
                Image(systemName: symbol)
                    .font(.system(size: 10))
                    .foregroundStyle(ServerLine.color(detail.tone))
                    .accessibilityHidden(true)
            }
            Text(detail.text)
                .font(.caption12)
                .foregroundStyle(detail.tone == .good ? ServerLine.color(detail.tone) : Color.secondaryText)
                .lineLimit(detail.lines)
                .truncationMode(.tail)
                .fixedSize(horizontal: false, vertical: detail.lines > 1)
        }
    }
}
