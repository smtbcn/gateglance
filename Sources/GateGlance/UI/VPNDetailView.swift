import GateGlanceCore
import SwiftUI

/// VPN ayrıntısı: üstte seçili profilin durum kartı (geçiş onayı, sertifika, hata ve yardımcı bildirimleri hep orada;
/// grafik yok), altında profilin bilgi satırları (sunucu adresi, port, kullanıcı), en altta "Düzenle" ve "Sil…".
/// Açma anahtarı yalnız soldaki listededir. "Düzenle" ekranda tek yerde durur (kartın içinde değil).
struct VPNDetailView: View {
    @ObservedObject var navigator: PanelNavigator
    @ObservedObject var vpn: VPNModel
    let id: UUID

    var body: some View {
        ScrollView {
            if let entry = vpn.entry(id) {
                VStack(alignment: .leading, spacing: Space.l) {
                    StatusCard(model: vpn, actions: navigator.actions, subject: id)
                    infoRows(entry.profile)
                    HStack(spacing: Space.s) {
                        SecondaryButton(title: "Düzenle", systemImage: "pencil", size: .regular) {
                            navigator.showProfileEditor(for: entry.id)
                        }
                        .help("Profili düzenle")
                        .accessibilityLabel("\(entry.profile.name) profilini düzenle")
                        Button("Sil…") { navigator.askDeleteProfile(entry.id) }
                            .buttonStyle(GhostButtonStyle(color: .toneDanger))
                            .accessibilityLabel("\(entry.profile.name) profilini sil")
                        Spacer(minLength: 0)
                    }
                }
                .padding(Space.xl)
            }
        }
    }

    /// Kayıttan okunan, düzenleme formunda da görünen alanlar. Şifre ve parmak izi gösterilmez.
    private func infoRows(_ profile: VPNProfile) -> some View {
        GroupCard {
            infoRow("Sunucu adresi", profile.host)
            RowDivider()
            infoRow("Port", String(profile.port))
            RowDivider()
            infoRow("Kullanıcı", profile.username)
        }
        .accessibilityElement(children: .contain)
    }

    private func infoRow(_ title: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Space.m) {
            Text(title)
                .font(.body13)
                .foregroundStyle(Color.secondaryText)
            Spacer(minLength: Space.m)
            Text(value)
                .font(.body13)
                .lineLimit(1)
                .truncationMode(.middle)
                .textSelection(.enabled)
        }
        .padding(.horizontal, Space.m)
        .frame(minHeight: Metrics.rowHeight)
        .accessibilityElement(children: .combine)
    }
}
