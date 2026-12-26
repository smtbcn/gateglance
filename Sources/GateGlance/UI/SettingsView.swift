import SwiftUI

/// Ayarlar penceresi: panelle aynı gruplu düzen.
struct SettingsView: View {
    @ObservedObject var settings: Settings
    @ObservedObject var loginItem: LoginItem
    @ObservedObject var model: VPNModel

    var body: some View {
        VStack(alignment: .leading, spacing: Metrics.sectionSpacing + 4) {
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

            Text("GateGlance \(AppInfo.version)")
                .font(.system(size: 12))
                .foregroundStyle(Color.secondaryText)
                .padding(.leading, 4)
        }
        .padding(20)
        .frame(width: 400)
        .task { await model.loadHelperInfo() }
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
