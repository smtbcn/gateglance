import GateGlanceCore
import SwiftUI

/// "Sunucular" grubunun içeriği: satırlar, boş hâl ve okuma hatası. Çok sunucuda grup kendi içinde kayar.
struct ServerGroupContent: View {
    @ObservedObject var ssh: SSHModel
    @ObservedObject var vpn: VPNModel
    var edit: (UUID) -> Void

    /// Bu sayıdan fazla sunucuda liste kayar; yedinci satırın yarısı görünür kalır ki kaydığı anlaşılsın.
    static let visibleRows: CGFloat = 6
    static let rowHeight: CGFloat = 45

    var body: some View {
        if let message = ssh.sessionError {
            problemRow(message, retry: nil)
            RowDivider()
        }
        if let message = ssh.loadError {
            problemRow(message, retry: { ssh.retryLoad() })
            if !ssh.entries.isEmpty { RowDivider() }
        } else if ssh.entries.isEmpty {
            EmptyRow(text: "Sunucu yok. Ekleyin, terminalde kısa adıyla bağlanın.")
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
                if index > 0 { RowDivider(inset: 42) }
                ServerRow(ssh: ssh, vpn: vpn, entry: entry, edit: { edit(entry.id) })
            }
        }
    }

    private func problemRow(_ message: String, retry: (() -> Void)?) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 12))
                .foregroundStyle(StatusTone.warning.icon)
                .accessibilityHidden(true)
            Text(message)
                .font(.system(size: 12))
                .foregroundStyle(Color.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            if let retry {
                Button("Yeniden dene", action: retry).buttonStyle(.action)
            }
        }
        .padding(.horizontal, Metrics.cardPadding)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, minHeight: Metrics.rowHeight, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

/// Bir sunucu: simge, kısa ad, alt satırda kip ve durum; sağda kip menüsü ve erişim anahtarı.
/// Satıra tıklamak düzenler. Kip yalnız menüden (ya da sağ tıkla) değişir; adres ve kullanıcı gösterilmez.
struct ServerRow: View {
    @ObservedObject var ssh: SSHModel
    @ObservedObject var vpn: VPNModel
    let entry: SSHServerEntry
    var edit: () -> Void

    @State private var hovering = false
    @FocusState private var focused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var server: SSHServer { entry.server }
    private var isBusy: Bool { ssh.busy.contains(entry.id) }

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
        HStack(spacing: 4) {
            Button(action: edit) {
                HStack(spacing: 10) {
                    Image(systemName: "terminal")
                        .font(.system(size: 15))
                        .foregroundStyle(Color.secondaryText)
                        .frame(width: 20)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(server.alias)
                            .font(.system(size: 13))
                            .lineLimit(1)
                            .truncationMode(.tail)
                        subtitle
                    }
                    Spacer(minLength: 4)
                    Image(systemName: "pencil")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(Color.secondaryText)
                        .opacity(hovering || focused ? 1 : 0)
                        .accessibilityHidden(true)
                }
                .padding(.vertical, 6)
                .frame(maxWidth: .infinity, minHeight: Metrics.rowHeight, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(PressScaleStyle())
            .focused($focused)
            .help(ssh.rowNotices[entry.id] ?? status.help ?? "Sunucuyu düzenle")
            .accessibilityLabel("\(server.alias) sunucusunu düzenle")
            .accessibilityValue(accessibilityStatus)

            Menu {
                modeItems
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(Color.secondaryText)
                    .frame(width: Metrics.minTarget, height: Metrics.minTarget)
                    .contentShape(Rectangle())
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .disabled(isBusy)
            .help("Kip ve düzenleme menüsü")
            .accessibilityLabel("\(server.alias) için kip menüsü")

            Toggle("\(server.alias) erişimi", isOn: Binding(
                get: { server.accessEnabled },
                set: { ssh.setAccess(entry.id, enabled: $0) }
            ))
            .toggleStyle(.switch)
            .tint(.green)
            .labelsHidden()
            .disabled(isBusy)
            .accessibilityLabel("\(server.alias) erişimi")
            .accessibilityValue(server.accessEnabled ? "Açık" : "Kapalı")
        }
        .padding(.horizontal, Metrics.cardPadding)
        .background(Color.primary.opacity(hovering ? 0.05 : 0))
        .onHover { hovering = $0 }
        .quickAnimation(reduceMotion, value: hovering)
        .contextMenu { modeItems }
        .accessibilityElement(children: .contain)
    }

    // MARK: Alt satır

    @ViewBuilder
    private var subtitle: some View {
        if let notice = ssh.rowNotices[entry.id] {
            line(symbol: "exclamationmark.triangle.fill", tone: .warning, text: notice, lines: 3)
        } else if isBusy {
            line(symbol: nil, tone: .neutral, text: "Uygulanıyor…", lines: 1)
        } else if ssh.trying.contains(entry.id) {
            line(symbol: nil, tone: .neutral, text: "Deneniyor…", lines: 1)
        } else if let result = ssh.tryResults[entry.id] {
            line(symbol: result.isSuccess ? "checkmark.circle.fill" : "xmark.octagon.fill", tone: result.isSuccess ? .good : .danger, text: result.text, lines: 2)
        } else {
            // Uyarılar kısaltılmaz: gerekirse ikinci satıra sarar.
            line(symbol: Self.symbol(status.tone), tone: status.tone, text: status.text, lines: status.tone == .neutral || status.tone == .good ? 1 : 2)
        }
    }

    private func line(symbol: String?, tone: SSHPresentation.Tone, text: String, lines: Int) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            if let symbol {
                Image(systemName: symbol)
                    .font(.system(size: 10))
                    .foregroundStyle(Self.color(tone))
                    .accessibilityHidden(true)
            }
            Text(text)
                .font(.system(size: 12))
                .foregroundStyle(Color.secondaryText)
                .lineLimit(lines)
                .truncationMode(.tail)
                .fixedSize(horizontal: false, vertical: lines > 1)
        }
    }

    private var accessibilityStatus: String {
        ssh.rowNotices[entry.id] ?? status.text.replacingOccurrences(of: " · ", with: ", ")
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
        case .good: return StatusTone.good.icon
        case .warning: return StatusTone.warning.icon
        case .danger: return StatusTone.danger.icon
        }
    }

    // MARK: Menü

    @ViewBuilder
    private var modeItems: some View {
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
        Button("Bağlantıyı dene") { ssh.tryConnection(entry.id) }
            .disabled(ssh.trying.contains(entry.id))
        Button("Düzenle…", action: edit)
    }
}
