import GateGlanceCore
import SwiftUI

/// VPN ayrıntısı: üstte durum kartı (geçiş onayı, sertifika, hata ve yardımcı bildirimleri hep orada). Seçilen profil
/// kartın gösterdiği profil değilse kartın altında o profilin kendi bloğu, en altta "Sil…". "Düzenle" aynı profil için ekranda tek yerde durur:
/// kartın içinde (kart bu profili gösterirken) ya da profil bloğunda (kart başka profili gösterirken ya da bağlantı dışarıdan açıkken).
struct VPNDetailView: View {
    @ObservedObject var navigator: PanelNavigator
    @ObservedObject var vpn: VPNModel
    let id: UUID

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Space.l) {
                StatusCard(model: vpn, actions: navigator.actions)
                if let entry = vpn.entry(id), entry.id != vpn.cardEntry?.id || vpn.displayStatus.state == .external {
                    ProfileBlock(navigator: navigator, vpn: vpn, entry: entry)
                }
                if let entry = vpn.entry(id) {
                    HStack(spacing: Space.s) {
                        Button("Sil…") { navigator.askDeleteProfile(entry.id) }
                            .buttonStyle(GhostButtonStyle(color: .toneDanger))
                            .accessibilityLabel("\(entry.profile.name) profilini sil")
                        Spacer(minLength: 0)
                    }
                }
            }
            .padding(Space.xl)
        }
    }
}

/// Kartın göstermediği seçili profil: ad, durum, "Düzenle" ve anahtar.
private struct ProfileBlock: View {
    @ObservedObject var navigator: PanelNavigator
    @ObservedObject var vpn: VPNModel
    let entry: ProfileEntry

    private var state: TunnelState { vpn.state(for: entry.id) }
    private var line: VPNLine { VPNLine(vpn: vpn, entry: entry) }

    var body: some View {
        let line = line
        HStack(spacing: Space.m) {
            StatusDot(tone: line.tone, size: 10).frame(width: 12)
            VStack(alignment: .leading, spacing: 2) {
                Text(entry.profile.name)
                    .font(.headline15)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Text(line.text)
                    .font(.caption12)
                    .foregroundStyle(line.tone == .good ? Color.toneGood : Color.secondaryText)
                    .lineLimit(1)
            }
            Spacer(minLength: Space.s)
            Button { navigator.showProfileEditor(for: entry.id) } label: { Label("Düzenle", systemImage: "pencil") }
                .buttonStyle(.ghostAction)
                .fixedSize()
                .help("Profili düzenle")
                .accessibilityLabel("\(entry.profile.name) profilini düzenle")
            PowerSwitch(
                label: "\(entry.profile.name) bağlantısı", isOn: state == .connecting || state.isOn,
                isBusy: state == .connecting || state == .disconnecting, size: .regular
            ) { vpn.setOn($0, for: entry.id) }
            .disabled(vpn.status.state == .disconnecting || vpn.displayStatus.state == .external)
            .padding(.trailing, -5)
        }
        .padding(.horizontal, Space.l)
        .padding(.vertical, Space.s)
        .frame(maxWidth: .infinity, minHeight: Metrics.rowHeight + 8, alignment: .leading)
        .groupSurface()
        .accessibilityElement(children: .contain)
    }
}
