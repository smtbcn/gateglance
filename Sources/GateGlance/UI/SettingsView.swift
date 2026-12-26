import GateGlanceCore
import SwiftUI

/// Ayarlar ekranı: panelle aynı gruplu düzen; taşarsa kayar.
struct SettingsView: View {
    @ObservedObject var settings: Settings
    @ObservedObject var loginItem: LoginItem
    @ObservedObject var model: VPNModel
    @ObservedObject var ssh: SSHModel

    var body: some View {
        ScrollView { content }
            .task {
                await model.loadHelperInfo()
                await ssh.refreshConnector()
            }
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: Space.l) {
            Text("Başlangıç, bildirim, yardımcı ve terminal bağlantısı.")
                .font(.body13)
                .foregroundStyle(Color.secondaryText)

            PanelGroup(title: "Genel") {
                SwitchRow(
                    title: "Oturum açılınca başlat",
                    isOn: Binding(get: { loginItem.isEnabled }, set: { loginItem.setEnabled($0) }),
                    message: loginItem.errorMessage
                )
                RowDivider()
                SwitchRow(title: "Bağlantı koptuğunda bildirim göster", isOn: $settings.notifications)
            }

            PanelGroup(title: "Yardımcı") {
                if model.isHelperInstalled {
                    statusRow(symbol: "checkmark.circle.fill", tone: .good, title: "Yardımcı kurulu")
                    RowDivider()
                    ValueRow(title: "Kasa anahtarı", value: model.helperInfo?.vaultKey.label ?? "okunamadı")
                    if model.helperInfo?.vaultKey == .file {
                        RowDivider()
                        warningRow("Secure Enclave kullanılamadı. Anahtar bu Mac'in diskinde, root'a ait bir dosyada duruyor.")
                    }
                } else {
                    statusRow(symbol: "exclamationmark.triangle.fill", tone: .warning, title: "Yardımcı kurulu değil")
                    RowDivider()
                    ValueRow(title: "Kasa anahtarı", value: "yok (deneme kipi)")
                    RowDivider()
                    Text("Gerçek VPN bağlantısı için yardımcının kurulması gerekir. Kurulana kadar uygulama deneme kipinde çalışır.")
                        .font(.system(size: 12))
                        .foregroundStyle(Color.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, Metrics.cardPadding)
                        .padding(.vertical, 8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }

            connectorGroup

            Text("GateGlance \(AppInfo.version)")
                .font(.caption12)
                .foregroundStyle(Color.secondaryText)
                .padding(.leading, Space.xs)
        }
        .padding(Space.xl)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: Terminal bağlantısı

    private var connectorGroup: some View {
        let text = SSHPresentation.connectorText(ssh.connector)
        return PanelGroup(title: "Terminal bağlantısı") {
            statusRow(symbol: Self.symbol(text.tone, loading: ssh.connector == nil), tone: Self.tone(text.tone), title: text.title)
            if !text.detail.isEmpty {
                RowDivider()
                noteRow(text.detail)
            }
            if let error = ssh.connectorError {
                RowDivider()
                warningRow(error)
            }
            if let pending = ssh.connectorPending {
                RowDivider()
                confirmRow(pending)
            } else if let buttons = connectorButtons {
                RowDivider()
                buttons
            }
        }
    }

    private var connectorButtons: AnyView? {
        let busy = ssh.connectorBusy
        func row(@ViewBuilder _ content: () -> some View) -> AnyView {
            AnyView(
                HStack(spacing: 8) {
                    content()
                    if busy {
                        Text("Uygulanıyor…").font(.system(size: 12)).foregroundStyle(Color.secondaryText)
                    }
                    Spacer(minLength: 0)
                }
                .disabled(busy)
                .padding(.horizontal, Metrics.cardPadding)
                .padding(.vertical, 8)
                .frame(maxWidth: .infinity, minHeight: Metrics.rowHeight, alignment: .leading)
            )
        }
        switch ssh.connector {
        case nil:
            return nil
        case .notInstalled?:
            return row { Button("Kur…") { ssh.requestConnector(.install) }.buttonStyle(.action) }
        case .installed?:
            return row { Button("Kaldır…") { ssh.requestConnector(.remove) }.buttonStyle(.action) }
        case .damaged?:
            return row {
                Button("Yeniden kur…") { ssh.requestConnector(.install) }.buttonStyle(.action)
                Button("Kaldır…") { ssh.requestConnector(.remove) }.buttonStyle(.action)
            }
        case .notAtStart?:
            return row { Button("Kaldır…") { ssh.requestConnector(.remove) }.buttonStyle(.action) }
        case .unreadable?:
            return row { Button("Yeniden denetle") { Task { await ssh.refreshConnector() } }.buttonStyle(.action) }
        case .unsupported?:
            // Eski bir kurulum kalmış olabilir: kaldırma her zaman açık (blok yoksa dosyaya dokunmaz).
            return row {
                Button("Yeniden denetle") { Task { await ssh.refreshConnector() } }.buttonStyle(.action)
                Button("Kaldır…") { ssh.requestConnector(.remove) }.buttonStyle(.action)
            }
        }
    }

    /// Dosyaya yazmadan önce ne olacağı söylenir. Vazgeç vurgulu, onay sade: değişiklik yapan düğme öne çıkmaz.
    private func confirmRow(_ action: SSHModel.ConnectorAction) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(action == .install ? SSHPresentation.installConfirmation : SSHPresentation.removeConfirmation)
                .font(.system(size: 13))
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Button("Vazgeç") { ssh.cancelConnector() }.buttonStyle(.actionProminent)
                Button(action == .install ? "Kur" : "Kaldır") { ssh.confirmConnector() }.buttonStyle(.action)
            }
        }
        .padding(.horizontal, Metrics.cardPadding)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
    }

    private func noteRow(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 12))
            .foregroundStyle(Color.secondaryText)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, Metrics.cardPadding)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private static func symbol(_ tone: SSHPresentation.Tone, loading: Bool) -> String {
        if loading { return "ellipsis.circle" }
        switch tone {
        case .good: return "checkmark.circle.fill"
        case .warning, .danger: return "exclamationmark.triangle.fill"
        case .neutral: return "circle"
        }
    }

    private static func tone(_ tone: SSHPresentation.Tone) -> StatusTone {
        switch tone {
        case .good: return .good
        case .warning: return .warning
        case .danger: return .danger
        case .neutral: return .neutral
        }
    }

    private func warningRow(_ text: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(StatusTone.warning.icon)
                .accessibilityHidden(true)
            Text(text)
                .font(.system(size: 12))
                .foregroundStyle(Color.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, Metrics.cardPadding)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Uyarı. \(text)")
    }

    private func statusRow(symbol: String, tone: StatusTone, title: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: symbol)
                .foregroundStyle(tone.icon)
                .accessibilityHidden(true)
            Text(title).font(.system(size: 13))
            Spacer(minLength: 0)
        }
        .padding(.horizontal, Metrics.cardPadding)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, minHeight: Metrics.rowHeight, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}
