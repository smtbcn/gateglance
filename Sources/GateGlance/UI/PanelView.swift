import GateGlanceCore
import SwiftUI

struct PanelActions {
    var editProfile: (UUID?) -> Void = { _ in }
    /// nil: yeni sunucu (Yapıştır / Bu Mac'ten al / Elle seçimi açılır).
    var editServer: (UUID?) -> Void = { _ in }
    /// "Bu Mac'ten al": ssh ayarındaki sunucuları içe aktarma penceresi.
    var importServers: () -> Void = {}
    var openSettings: () -> Void = {}
    var quit: () -> Void = {}
}

/// Menü çubuğu simgesine tıklayınca açılan panel: durum kartı, "Diğer VPN'ler" grubu, alt satır.
/// "Sunucular" grubu profil grubunun altındadır.
struct PanelView: View {
    @ObservedObject var model: VPNModel
    @ObservedObject var ssh: SSHModel
    var actions: PanelActions

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: Metrics.sectionSpacing) {
                StatusCard(model: model, actions: actions)
                if !model.entries.isEmpty { profileGroup }
                serverGroup
            }
            .padding(Metrics.outerPadding)

            RowDivider(inset: 0)
            footer
                .padding(.horizontal, Metrics.outerPadding)
                .padding(.vertical, 8)
        }
        .frame(width: Metrics.panelWidth)
        .transaction { $0.animation = nil }
    }

    // MARK: Diğer VPN'ler

    private var profileGroup: some View {
        // Dışarıdan açılan VPN'de kart bir profili göstermez; hepsi listede kalır.
        let others = model.status.state == .external
            ? model.entries
            : model.entries.filter { $0.id != model.cardEntry?.id }
        return PanelGroup(
            title: "Diğer VPN'ler",
            addLabel: "VPN profili ekle",
            onAdd: { actions.editProfile(nil) }
        ) {
            if others.isEmpty {
                EmptyRow(text: "Başka VPN profili yok")
            } else {
                ForEach(Array(others.enumerated()), id: \.element.id) { index, entry in
                    if index > 0 { RowDivider(inset: 42) }
                    ProfileRow(model: model, entry: entry, edit: { actions.editProfile(entry.id) })
                }
            }
        }
    }

    // MARK: Sunucular

    private var serverGroup: some View {
        PanelGroup(
            title: "Sunucular",
            addLabel: "Sunucu ekle",
            onAdd: { actions.editServer(nil) }
        ) {
            ServerGroupContent(ssh: ssh, vpn: model, edit: { actions.editServer($0) })
        }
    }

    // MARK: Alt satır

    private var footer: some View {
        HStack(spacing: 8) {
            Text("GateGlance \(AppInfo.version)")
                .font(.system(size: 12))
                .foregroundStyle(Color.secondaryText)
            if model.isSimulated || ssh.isSimulated { SimulatedBadge() }
            Spacer(minLength: 8)
            IconButton(systemName: "gearshape", label: "Ayarlar", help: "Ayarlar (⌘,)", action: actions.openSettings)
                .keyboardShortcut(",")
            IconButton(systemName: "power", label: "GateGlance'ten çık", help: "Çık (⌘Q)", action: actions.quit)
                .keyboardShortcut("q")
        }
    }
}

/// Sahte hizmet kullanıldığı sürece alt satırda görünen küçük rozet.
struct SimulatedBadge: View {
    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: "flask.fill")
                .font(.system(size: 10))
                .foregroundStyle(Color.statusIcon(.systemOrange))
                .accessibilityHidden(true)
            Text("Deneme kipi")
                .font(.system(size: 12, weight: .medium))
        }
        .padding(.horizontal, 8)
        .frame(height: Metrics.minTarget - 4)
        .background(Capsule().fill(Color.primary.opacity(0.08)))
        .help("Gerçek bağlantı kurulmaz")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Deneme kipi")
        .accessibilityHint("Gerçek bağlantı kurulmaz")
    }
}

/// Diğer profillerden biri: simge, ad, anahtar. Satıra tıklamak ya da klavyeyle seçmek profili düzenler;
/// kalem üzerine gelince ve odakta görünür. Adres ve kullanıcı gösterilmez.
struct ProfileRow: View {
    @ObservedObject var model: VPNModel
    let entry: ProfileEntry
    var edit: () -> Void

    @State private var hovering = false
    @FocusState private var focused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var toggleDisabled: Bool {
        model.status.state == .disconnecting || model.status.state == .external
    }

    var body: some View {
        HStack(spacing: 8) {
            Button(action: edit) {
                HStack(spacing: 10) {
                    Image(systemName: "shield")
                        .font(.system(size: 15))
                        .foregroundStyle(Color.secondaryText)
                        .frame(width: 20)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(entry.profile.name)
                            .font(.system(size: 13))
                            .lineLimit(1)
                            .truncationMode(.tail)
                        if !entry.hasPassword {
                            Text("Şifre kayıtlı değil")
                                .font(.system(size: 12))
                                .foregroundStyle(Color.secondaryText)
                                .lineLimit(1)
                        }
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
            .help("Profili düzenle")
            .accessibilityLabel("\(entry.profile.name) profilini düzenle")

            Toggle("\(entry.profile.name) bağlantısı", isOn: Binding(
                get: { false },
                set: { model.setOn($0, for: entry.id) }
            ))
            .toggleStyle(.switch)
            .tint(.green)
            .labelsHidden()
            .disabled(toggleDisabled)
            .accessibilityLabel("\(entry.profile.name) bağlantısı")
            .accessibilityValue("Bağlı değil")
        }
        .padding(.horizontal, Metrics.cardPadding)
        .background(Color.primary.opacity(hovering ? 0.05 : 0))
        .onHover { hovering = $0 }
        .quickAnimation(reduceMotion, value: hovering)
        .accessibilityElement(children: .contain)
    }
}
