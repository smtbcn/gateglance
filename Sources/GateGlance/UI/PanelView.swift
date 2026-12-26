import GateGlanceCore
import SwiftUI

struct PanelActions {
    var editProfile: (UUID?) -> Void = { _ in }
    /// nil: yeni sunucu (Yapıştır / Bu Mac'ten al / Elle seçimi açılır).
    var editServer: (UUID?) -> Void = { _ in }
    /// "Bu Mac'ten al": ssh ayarındaki sunucuları içe aktarma ekranı.
    var importServers: () -> Void = {}
    /// Sunucudaki "Bağlantıyı dene"; sonuç satırda ve ayrıntıda görünür.
    var testServer: (UUID) -> Void = { _ in }
    var openSettings: () -> Void = {}
    var quit: () -> Void = {}
}

/// Menü simgesinin açtığı tek geniş panel (760x520): solda VPN ve sunucu listesi (280 pt), sağda seçilen öğenin ayrıntısı
/// ya da form. Soru kartı (kaydedilmemiş değişiklik, silme onayı) panelin içinde, tüm içeriğin üstünde açılır.
struct PanelRootView: View {
    @ObservedObject var navigator: PanelNavigator
    @ObservedObject var vpn: VPNModel
    @ObservedObject var ssh: SSHModel
    let settings: Settings
    let loginItem: LoginItem

    init(navigator: PanelNavigator, settings: Settings, loginItem: LoginItem) {
        self.navigator = navigator
        self.vpn = navigator.vpn
        self.ssh = navigator.ssh
        self.settings = settings
        self.loginItem = loginItem
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Radius.xl, style: .continuous)
        ZStack {
            HStack(spacing: 0) {
                PanelSidebar(navigator: navigator, vpn: vpn, ssh: ssh)
                Rectangle()
                    .fill(Color.hairline)
                    .frame(width: 1)
                    .accessibilityHidden(true)
                PanelDetailPane(navigator: navigator, vpn: vpn, ssh: ssh, settings: settings, loginItem: loginItem)
            }
            // Soru açıkken alttaki içerik devre dışıdır (kısayolları da çalışmaz) ve erişilebilirlikten gizlidir.
            .disabled(navigator.question != nil)
            .accessibilityHidden(navigator.question != nil)
            if let question = navigator.question {
                PanelQuestionCard(navigator: navigator, question: question)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .coordinateSpace(name: AutomationFrames.rootSpace)
        // Sistemin kalın odak halkası kapalı; denetimler ince zemin tonunu yalnız klavye gezintisinde çizer.
        .focusEffectDisabled()
        .foregroundStyle(Color.textPrimary)
        .background(Color.canvas)
        .clipShape(shape)
        .overlay(shape.strokeBorder(Color.hairline, lineWidth: 1))
    }
}

/// Sağ sütun: üstte sabit başlık çubuğu, altında seçilen ekran.
struct PanelDetailPane: View {
    @ObservedObject var navigator: PanelNavigator
    @ObservedObject var vpn: VPNModel
    @ObservedObject var ssh: SSHModel
    let settings: Settings
    let loginItem: LoginItem

    var body: some View {
        VStack(spacing: 0) {
            PanelHeaderBar(title: navigator.title, back: navigator.showsBack ? { navigator.back() } : nil)
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    @ViewBuilder
    private var content: some View {
        switch navigator.route {
        case .empty:
            emptyContent
        case .vpn(let id):
            VPNDetailView(navigator: navigator, vpn: vpn, id: id)
        case .server(let id):
            ServerDetailView(navigator: navigator, vpn: vpn, ssh: ssh, id: id)
        case .profileEditor:
            // Model değişince (yeni form) alanların `@State`i de yenilensin diye kimlik modelden gelir.
            if let model = navigator.profileEditor { ProfileEditorView(model: model).id(ObjectIdentifier(model)) }
        case .serverEditor:
            if let model = navigator.serverEditor { ServerEditorView(model: model, ssh: ssh).id(ObjectIdentifier(model)) }
        case .importer:
            if let model = navigator.importer { ServerImportView(model: model, ssh: ssh).id(ObjectIdentifier(model)) }
        case .settings:
            SettingsView(settings: settings, loginItem: loginItem, model: vpn, ssh: ssh)
        }
    }

    /// Hiç VPN ve sunucu yok, gösterilecek sorun da yok.
    private var isFirstRun: Bool {
        vpn.entries.isEmpty && ssh.entries.isEmpty && ssh.loadError == nil && ssh.sessionError == nil
            && vpn.notice == nil && vpn.displayStatus.state == .off
    }

    @ViewBuilder
    private var emptyContent: some View {
        if isFirstRun {
            VStack {
                Spacer(minLength: 0)
                FirstRunView(actions: navigator.actions)
                    .padding(Space.xl)
                Spacer(minLength: 0)
            }
        } else {
            // Profil yok ama bildirim (ör. yardımcıya ulaşılamadı) var: kart anlatır ve eylemini sunar.
            ScrollView {
                StatusCard(model: vpn, actions: navigator.actions)
                    .padding(Space.xl)
            }
        }
    }
}

/// Sağ sütunun üstündeki başlık çubuğu: alt ekranlarda solda "Geri", ayrıntıda yalnız başlık.
struct PanelHeaderBar: View {
    let title: String
    var back: (() -> Void)?

    var body: some View {
        HStack(spacing: Space.s) {
            if let back {
                Button(action: back) { Label("Geri", systemImage: "chevron.left").labelStyle(.titleAndIcon) }
                    .buttonStyle(.ghostAction)
                    .help("Geri")
                    .accessibilityLabel("Geri")
            }
            Text(title)
                .font(.headline15)
                .lineLimit(1)
                .truncationMode(.tail)
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, Space.l)
        .frame(height: Metrics.headerHeight)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(alignment: .bottom) { RowDivider(inset: 0) }
    }
}

/// Soru kartı: karartmalı zeminin ortasında. Vurgulu düğme ve Return güvenli seçenektir; Esc de onu seçer
/// (pencere Esc'i yakalar ve soruyu iptal eder).
struct PanelQuestionCard: View {
    @ObservedObject var navigator: PanelNavigator
    let question: PanelQuestion

    var body: some View {
        ZStack {
            Color.black.opacity(0.42)
                .contentShape(Rectangle())
                .onTapGesture {}
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: Space.m) {
                Text(question.title)
                    .font(.headline15)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                Text(question.message)
                    .font(.body13)
                    .foregroundStyle(Color.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
                if let error = navigator.questionError {
                    NoticeBox(kind: .error, text: error)
                }
                HStack(spacing: Space.s) {
                    Spacer(minLength: 0)
                    confirmButton
                    PrimaryButton(title: question.cancelTitle) { navigator.dismissQuestion() }
                        .keyboardShortcut(.defaultAction)
                        .disabled(navigator.questionBusy)
                }
            }
            .padding(Space.l)
            .frame(width: 380)
            .background(RoundedRectangle(cornerRadius: Radius.l, style: .continuous).fill(Color.surface))
            .overlay(RoundedRectangle(cornerRadius: Radius.l, style: .continuous).strokeBorder(Color.controlBorder, lineWidth: 1))
            .accessibilityElement(children: .contain)
            .accessibilityAddTraits(.isModal)
        }
    }

    @ViewBuilder
    private var confirmButton: some View {
        let title = navigator.questionBusy ? "Uygulanıyor…" : question.confirmTitle
        if question.isDestructive {
            DestructiveButton(title: title) { Task { await navigator.confirmQuestion() } }
                .disabled(navigator.questionBusy)
        } else {
            SecondaryButton(title: title) { Task { await navigator.confirmQuestion() } }
                .disabled(navigator.questionBusy)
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
