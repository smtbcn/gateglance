import GateGlanceCore
import SwiftUI

/// "Sunucular" grubunun içeriği: satırlar ve okuma hatası. Çok sunucuda grup kendi içinde kayar.
struct ServerGroupContent: View {
    @ObservedObject var ssh: SSHModel
    @ObservedObject var vpn: VPNModel
    var actions: PanelActions

    /// Bu sayıdan fazla sunucuda liste kayar; yedinci satırın yarısı görünür kalır ki kaydığı anlaşılsın.
    static let visibleRows: CGFloat = 6
    static let rowHeight: CGFloat = 58

    var body: some View {
        if let message = ssh.sessionError {
            problemRow(message, retry: nil)
            if ssh.loadError != nil || !ssh.entries.isEmpty { RowDivider() }
        }
        if let message = ssh.loadError {
            problemRow(message, retry: { ssh.retryLoad() })
            if !ssh.entries.isEmpty { RowDivider() }
        }
        if ssh.entries.count > Int(Self.visibleRows) {
            ScrollView { rows }
                .frame(height: Self.rowHeight * (Self.visibleRows + 0.5))
        } else {
            rows
        }
    }

    private var rows: some View {
        VStack(spacing: 0) {
            ForEach(Array(ssh.entries.enumerated()), id: \.element.id) { index, entry in
                if index > 0 { RowDivider(inset: 32) }
                ServerRow(ssh: ssh, vpn: vpn, entry: entry, actions: actions)
            }
        }
    }

    private func problemRow(_ message: String, retry: (() -> Void)?) -> some View {
        HStack(spacing: Space.s) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 12))
                .foregroundStyle(Color.toneWarning)
                .accessibilityHidden(true)
            Text(message)
                .font(.caption12)
                .foregroundStyle(Color.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            if let retry {
                Button("Yeniden dene", action: retry).buttonStyle(.secondaryAction)
            }
        }
        .padding(.horizontal, Metrics.cardPadding)
        .padding(.vertical, Space.s)
        .frame(maxWidth: .infinity, minHeight: Metrics.rowHeight, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

/// Bir sunucu: renkli durum noktası, kısa ad, kip rozeti; altında `ssh ad` kopyalama ve durum; sağda erişim anahtarı ve
/// "…" menüsü (Düzenle, Bağlantıyı dene, Kip, Sil). Adres ve kullanıcı gösterilmez. Silme satır içinde sorulur.
struct ServerRow: View {
    @ObservedObject var ssh: SSHModel
    @ObservedObject var vpn: VPNModel
    let entry: SSHServerEntry
    var actions: PanelActions

    @State private var confirmingDelete = false
    @State private var deleteError: String?
    @State private var deleting = false

    private var server: SSHServer { entry.server }
    private var isBusy: Bool { ssh.busy.contains(entry.id) || deleting }

    private var vpnNeed: SSHPresentation.VPNNeed {
        SSHPresentation.vpnNeed(
            required: server.vpnProfileID, available: vpn.entries.map(\.id),
            active: vpn.status.profileID, activeIsOn: vpn.status.state.isOn
        )
    }

    private var status: SSHPresentation.RowStatus {
        SSHPresentation.rowStatus(
            entry: entry, session: ssh.states[entry.id], vpn: vpnNeed, bypassWarning: ssh.bypassWarnings.contains(entry.id)
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .center, spacing: Space.s) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        // Nokta ad satırıyla hizalı; alt satır adın başından başlar.
                        StatusDot(tone: Self.tone(status.tone, enabled: server.accessEnabled), size: 9)
                            .frame(width: 12)
                        Text(server.alias)
                            .font(.rowTitle)
                            .lineLimit(1)
                            .truncationMode(.tail)
                        Badge(text: SSHPresentation.modeLabel(server.mode), tone: server.mode == .passwordless ? .good : .neutral)
                    }
                    HStack(spacing: 6) {
                        CopyChip(text: "ssh \(server.alias)", accessibilityName: "ssh \(server.alias) komutunu kopyala")
                        detailLine
                    }
                    .padding(.leading, 18)
                }
                Spacer(minLength: Space.xs)
                PowerSwitch(label: "\(server.alias) erişimi", isOn: server.accessEnabled, size: .regular) {
                    ssh.setAccess(entry.id, enabled: $0)
                }
                .disabled(isBusy)
                .help(server.accessEnabled ? "Terminalden erişimi kapat" : "Terminalden erişimi aç")
                menu
            }
            .padding(.leading, Metrics.cardPadding - 2)
            .padding(.trailing, Space.s)
            .padding(.vertical, Space.s)
            .frame(minHeight: ServerGroupContent.rowHeight)

            if confirmingDelete { deleteConfirmation }
        }
        .help(ssh.rowNotices[entry.id] ?? status.help ?? "")
        .contextMenu { menuItems }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(server.alias)
        .accessibilityValue(accessibilityStatus)
    }

    // MARK: Alt satır

    @ViewBuilder
    private var detailLine: some View {
        if let notice = ssh.rowNotices[entry.id] {
            line(symbol: "exclamationmark.triangle.fill", tone: .warning, text: notice, lines: 2)
        } else if isBusy {
            line(symbol: nil, tone: .neutral, text: deleting ? "Siliniyor…" : "Uygulanıyor…", lines: 1)
        } else if ssh.trying.contains(entry.id) {
            line(symbol: nil, tone: .neutral, text: "Deneniyor…", lines: 1)
        } else if let result = ssh.tryResults[entry.id] {
            line(symbol: result.isSuccess ? "checkmark.circle.fill" : "xmark.octagon.fill", tone: result.isSuccess ? .good : .danger, text: result.text, lines: 2)
        } else if let text = Self.detail(status.text, mode: server.mode) {
            line(symbol: nil, tone: status.tone, text: text, lines: status.tone == .neutral || status.tone == .good ? 1 : 2)
        }
    }

    /// Kip rozette yazdığı için durum metnindeki "Şifreli · " öneki atılır.
    static func detail(_ text: String, mode: SSHMode) -> String? {
        let label = SSHPresentation.modeLabel(mode)
        if text == label { return nil }
        let prefix = label + " · "
        return text.hasPrefix(prefix) ? String(text.dropFirst(prefix.count)) : text
    }

    private func line(symbol: String?, tone: SSHPresentation.Tone, text: String, lines: Int) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 3) {
            if let symbol {
                Image(systemName: symbol)
                    .font(.system(size: 10))
                    .foregroundStyle(Self.color(tone))
                    .accessibilityHidden(true)
            }
            Text(text)
                .font(.caption12)
                .foregroundStyle(tone == .good ? Self.color(tone) : Color.secondaryText)
                .lineLimit(lines)
                .truncationMode(.tail)
                .fixedSize(horizontal: false, vertical: lines > 1)
        }
    }

    private var accessibilityStatus: String {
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

    static func symbol(_ tone: SSHPresentation.Tone) -> String? {
        switch tone {
        case .neutral: return nil
        case .good: return "checkmark.circle.fill"
        case .warning: return "exclamationmark.triangle.fill"
        case .danger: return "xmark.octagon.fill"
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

    // MARK: Menü

    private var menu: some View {
        Menu { menuItems } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Color.secondaryText)
                .frame(width: Metrics.minTarget, height: Metrics.minTarget)
                .contentShape(Rectangle())
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .disabled(isBusy)
        .keyboardFocusTone(cornerRadius: Radius.s)
        .help("Sunucu menüsü")
        .accessibilityLabel("\(server.alias) menüsü")
    }

    @ViewBuilder
    private var menuItems: some View {
        Button("Düzenle…") { actions.editServer(entry.id) }
        Button("Bağlantıyı dene") { actions.testServer(entry.id) }
        Divider()
        Picker("Kip", selection: Binding(
            get: { server.mode },
            set: { ssh.setMode(entry.id, to: $0) }
        )) {
            ForEach(SSHMode.allCases, id: \.self) { mode in
                Text(SSHPresentation.modeLabel(mode)).tag(mode)
            }
        }
        .pickerStyle(.inline)
        Divider()
        Button("Sil…", role: .destructive) {
            deleteError = nil
            confirmingDelete = true
        }
    }

    // MARK: Silme onayı

    /// Satır içinde sorulur (panel bir uyarı penceresiyle kapanmasın). Vurgulu düğme güvenli seçenektir: "Vazgeç".
    private var deleteConfirmation: some View {
        VStack(alignment: .leading, spacing: Space.s) {
            Text("“\(server.alias)” silinsin mi? Kayıtlı giriş bilgisi de silinir.")
                .font(.body13)
                .fixedSize(horizontal: false, vertical: true)
            if let deleteError {
                Text(deleteError)
                    .font(.caption12)
                    .foregroundStyle(Color.toneDanger)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: Space.s) {
                Button("Vazgeç") { confirmingDelete = false }
                    .buttonStyle(.primaryAction)
                Button("Sil") { delete() }
                    .buttonStyle(.secondaryAction)
                    .disabled(deleting)
            }
        }
        .padding(.horizontal, Metrics.cardPadding)
        .padding(.bottom, Space.m)
        .accessibilityElement(children: .contain)
    }

    private func delete() {
        deleting = true
        deleteError = nil
        Task { @MainActor in
            do {
                try await ssh.delete(entry.id)
                confirmingDelete = false
            } catch {
                deleteError = SSHPresentation.failureText(error, action: .delete)
            }
            deleting = false
        }
    }
}
