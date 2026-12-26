import SwiftUI

/// Ayarlar penceresi.
struct SettingsView: View {
    @ObservedObject var settings: Settings
    @ObservedObject var loginItem: LoginItem
    @ObservedObject var model: VPNModel

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 8) {
                Text("Genel").font(.headline)
                VStack(alignment: .leading, spacing: 4) {
                    Toggle("Oturum açılınca başlat", isOn: Binding(
                        get: { loginItem.isEnabled },
                        set: { loginItem.setEnabled($0) }
                    ))
                    if let message = loginItem.errorMessage {
                        Label {
                            Text(message).fixedSize(horizontal: false, vertical: true)
                        } icon: {
                            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                        }
                        .font(.caption)
                    }
                }
                Toggle("Bağlantı koptuğunda bildirim göster", isOn: $settings.notifications)
            }
            .toggleStyle(.checkbox)

            Divider()

            VStack(alignment: .leading, spacing: 6) {
                Text("Yardımcı").font(.headline)
                if model.isHelperInstalled {
                    Label {
                        Text("Yardımcı kurulu")
                    } icon: {
                        Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                    }
                    .font(.callout)
                    Text("Kasa anahtarı: \(model.helperInfo?.vaultKey.label ?? "okunamadı")")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    Label {
                        Text("Yardımcı kurulu değil")
                    } icon: {
                        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    }
                    .font(.callout)
                    Text("Gerçek VPN bağlantısı için yardımcının kurulması gerekir. Kurulana kadar uygulama deneme kipinde çalışır.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Text("Kasa anahtarı: yok (deneme kipi)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Divider()

            Text("GateGlance \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.1.0")")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(20)
        .frame(width: 400)
        .task { await model.loadHelperInfo() }
    }
}
