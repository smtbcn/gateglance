import GateGlanceCore
import SwiftUI

struct PanelActions {
    var editProfile: (UUID?) -> Void = { _ in }
    /// nil: yeni sunucu (Yapıştır / Bu Mac'ten al / Elle seçimi açılır).
    var editServer: (UUID?) -> Void = { _ in }
    /// "Bu Mac'ten al": ssh ayarındaki sunucuları içe aktarma penceresi.
    var importServers: () -> Void = {}
    /// Sunucu satırındaki "Bağlantıyı dene"; sonuç satırda görünür.
    var testServer: (UUID) -> Void = { _ in }
    var openSettings: () -> Void = {}
    var quit: () -> Void = {}
}

/// Menü çubuğu simgesine tıklayınca açılan panel (360 pt): dolu renkli durum kartı, diğer VPN'ler, sunucular, alt satır.
/// Hiç profil ve sunucu yoksa tek ilk açılış ekranı: "VPN ekle" ve "Sunucu ekle".
struct PanelView: View {
    @ObservedObject var model: VPNModel
    @ObservedObject var ssh: SSHModel
    var actions: PanelActions

    var body: some View {
        VStack(spacing: 0) {
            if isFirstRun {
                FirstRunView(actions: actions)
                    .padding(Space.l)
            } else {
                VStack(alignment: .leading, spacing: Space.l) {
                    StatusCard(model: model, actions: actions)
                    otherProfiles
                    servers
                }
                .padding(Space.m)
            }
            RowDivider(inset: 0)
            footer
                .padding(.horizontal, Space.l)
                .padding(.vertical, Space.s)
        }
        .frame(width: Metrics.panelWidth)
        .coordinateSpace(name: AutomationFrames.rootSpace)
        // Sistemin kalın odak halkası kapalı; denetimler ince halkayı yalnız klavye gezintisinde çizer.
        .focusEffectDisabled()
        .foregroundStyle(Color.textPrimary)
        .background(Color.canvas)
        // Panel penceresi boyunu anında alır (NSPopover); içerik boyu canlandırılırsa pencere ile içerik birbirini tutmaz
        // ve panel titrer. Bu yüzden düzen değişimleri canlandırılmaz; renk ve basma animasyonları kendi yerinde
        // (`animation(_:body:)` ve değere bağlı) açıktır.
        .transaction { $0.animation = nil }
    }

    /// Hiç VPN ve sunucu yok, gösterilecek sorun da yok.
    private var isFirstRun: Bool {
        model.entries.isEmpty && ssh.entries.isEmpty && ssh.loadError == nil && ssh.sessionError == nil
            && model.notice == nil && model.displayStatus.state == .off
    }

    // MARK: Diğer VPN'ler

    @ViewBuilder
    private var otherProfiles: some View {
        // Dışarıdan açılan VPN'de kart bir profili göstermez; hepsi listede kalır.
        let others = model.displayStatus.state == .external
            ? model.entries
            : model.entries.filter { $0.id != model.cardEntry?.id }
        if !model.entries.isEmpty {
            if others.isEmpty {
                AddRowButton(title: "VPN ekle", systemImage: "plus", label: "VPN profili ekle") { actions.editProfile(nil) }
            } else {
                PanelGroup(title: "Diğer VPN'ler", addLabel: "VPN profili ekle", onAdd: { actions.editProfile(nil) }) {
                    ForEach(Array(others.enumerated()), id: \.element.id) { index, entry in
                        if index > 0 { RowDivider(inset: 50) }
                        ProfileRow(model: model, entry: entry, edit: { actions.editProfile(entry.id) })
                    }
                }
            }
        }
    }

    // MARK: Sunucular

    @ViewBuilder
    private var servers: some View {
        if ssh.entries.isEmpty, ssh.loadError == nil, ssh.sessionError == nil {
            ServerCallToAction(add: { actions.editServer(nil) })
        } else {
            PanelGroup(title: "Sunucular", addLabel: "Sunucu ekle", onAdd: { actions.editServer(nil) }) {
                ServerGroupContent(ssh: ssh, vpn: model, actions: actions)
            }
        }
    }

    // MARK: Alt satır

    private var footer: some View {
        HStack(spacing: Space.s) {
            Text("GateGlance \(AppInfo.version)")
                .font(.caption12)
                .foregroundStyle(Color.secondaryText)
            if model.isSimulated || ssh.isSimulated { SimulatedBadge() }
            Spacer(minLength: Space.s)
            IconButton(systemName: "gearshape", label: "Ayarlar", help: "Ayarlar (⌘,)", action: actions.openSettings)
                .keyboardShortcut(",")
            IconButton(systemName: "power", label: "GateGlance'ten çık", help: "Çık (⌘Q)", action: actions.quit)
                .keyboardShortcut("q")
        }
    }
}

/// İlk açılış: iki büyük seçenek.
struct FirstRunView: View {
    var actions: PanelActions

    var body: some View {
        VStack(alignment: .leading, spacing: Space.l) {
            HStack(spacing: Space.m) {
                RoundedRectangle(cornerRadius: Radius.l, style: .continuous)
                    .fill(CardColors.good.fill)
                    .frame(width: 48, height: 48)
                    .overlay(
                        Image(systemName: "checkmark.shield.fill")
                            .font(.system(size: 24, weight: .semibold))
                            .foregroundStyle(CardColors.good.text)
                    )
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Hoş geldin")
                        .font(.windowTitle)
                        .accessibilityAddTraits(.isHeader)
                    Text("VPN'ini tek tıkla aç, sunucularına şifre yazmadan gir.")
                        .font(.body13)
                        .foregroundStyle(Color.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            HStack(spacing: Space.m) {
                ChoiceCard(systemImage: "shield.lefthalf.filled", title: "VPN ekle", detail: "SSL VPN profilini kaydet") {
                    actions.editProfile(nil)
                }
                ChoiceCard(systemImage: "terminal", title: "Sunucu ekle", detail: "Terminalden kısa adla gir") {
                    actions.editServer(nil)
                }
            }
        }
    }
}

/// Sunucu yokken: kısa başlık, tek cümle, belirgin "Sunucu ekle".
struct ServerCallToAction: View {
    var add: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: Space.m) {
            HStack(alignment: .top, spacing: Space.m) {
                RoundedRectangle(cornerRadius: Radius.m, style: .continuous)
                    .fill(Color.primary.opacity(0.07))
                    .frame(width: 36, height: 36)
                    .overlay(Image(systemName: "terminal").font(.system(size: 16, weight: .semibold)))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Sunucularına şifre yazmadan gir")
                        .font(.headline15)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityAddTraits(.isHeader)
                    Text("Bir kez kaydet, terminalde ssh ve kısa adı yaz.")
                        .font(.caption12)
                        .foregroundStyle(Color.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            PrimaryButton(title: "Sunucu ekle", systemImage: "plus", size: .large, fullWidth: true, action: add)
        }
        .padding(Space.m)
        .frame(maxWidth: .infinity, alignment: .leading)
        .groupSurface()
        .accessibilityElement(children: .contain)
    }
}

/// Tek satırlık ekleme düğmesi (boş liste yerine).
struct AddRowButton: View {
    let title: String
    let systemImage: String
    var label: String?
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: Space.s) {
                Image(systemName: systemImage)
                    .font(.system(size: 12, weight: .bold))
                    .accessibilityHidden(true)
                Text(title)
                Spacer(minLength: 0)
            }
        }
        .buttonStyle(SecondaryButtonStyle(size: .large, fullWidth: true))
        .accessibilityLabel(label ?? title)
    }
}

/// Sahte hizmet kullanıldığı sürece alt satırda görünen küçük rozet.
struct SimulatedBadge: View {
    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: "flask.fill")
                .font(.system(size: 10))
                .foregroundStyle(Color.toneWarning)
                .accessibilityHidden(true)
            Text("Deneme kipi")
                .font(.caption11)
        }
        .padding(.horizontal, 8)
        .frame(height: 20)
        .background(Capsule().fill(Color.primary.opacity(0.08)))
        .help("Gerçek bağlantı kurulmaz")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Deneme kipi")
        .accessibilityHint("Gerçek bağlantı kurulmaz")
    }
}

/// Diğer profillerden biri: simge, ad, her zaman görünen "Düzenle" ve anahtar. Adres ve kullanıcı gösterilmez.
struct ProfileRow: View {
    @ObservedObject var model: VPNModel
    let entry: ProfileEntry
    var edit: () -> Void

    private var switchDisabled: Bool {
        model.status.state == .disconnecting || model.displayStatus.state == .external
    }

    var body: some View {
        HStack(spacing: Space.s + 2) {
            RoundedRectangle(cornerRadius: Radius.m, style: .continuous)
                .fill(Color.primary.opacity(0.07))
                .frame(width: 28, height: 28)
                .overlay(Image(systemName: "shield").font(.system(size: 13, weight: .semibold)).foregroundStyle(Color.secondaryText))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(entry.profile.name)
                    .font(.rowTitle)
                    .lineLimit(1)
                    .truncationMode(.tail)
                if !entry.hasPassword {
                    Text("Şifre kayıtlı değil")
                        .font(.caption12)
                        .foregroundStyle(Color.secondaryText)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: Space.xs)
            Button(action: edit) { Label("Düzenle", systemImage: "pencil") }
                .buttonStyle(.ghostAction)
                .fixedSize()
                .help("Profili düzenle")
                .accessibilityLabel("\(entry.profile.name) profilini düzenle")
            PowerSwitch(label: "\(entry.profile.name) bağlantısı", isOn: false, size: .regular) {
                model.setOn($0, for: entry.id)
            }
            .disabled(switchDisabled)
            .padding(.trailing, -6)
        }
        .padding(.leading, Metrics.cardPadding)
        .padding(.trailing, Metrics.cardPadding)
        .frame(minHeight: Metrics.rowHeight + 4)
        .accessibilityElement(children: .contain)
    }
}
