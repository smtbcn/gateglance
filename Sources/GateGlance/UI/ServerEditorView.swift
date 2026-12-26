import GateGlanceCore
import SwiftUI

/// Sunucu penceresi: profil penceresiyle aynı gruplu düzen. Adres, kullanıcı ve sırlar yalnız burada görünür.
struct ServerEditorView: View {
    @ObservedObject var model: SSHEditorModel
    /// Form bu yükseklikten uzunsa kayar; düğmeler altta sabit kalır. nil: sınırsız (anlık görüntü).
    var maxContentHeight: CGFloat? = 600

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 0) {
            if let maxContentHeight {
                ScrollView { content }
                    .frame(maxHeight: maxContentHeight)
            } else {
                content
            }
            footer
        }
        .textFieldStyle(.plain)
        .frame(width: 440)
        .quickAnimation(reduceMotion, value: model.scan)
        .confirmationDialog(
            "“\(model.form.alias)” silinsin mi?",
            isPresented: $model.confirmingDelete,
            titleVisibility: .visible
        ) {
            Button("Sil", role: .destructive) { model.delete() }
            Button("Vazgeç", role: .cancel) {}
        } message: {
            Text("Kayıtlı şifre ve anahtar da silinir; terminalde “\(SSHPresentation.exampleCommand(alias: model.form.alias))” çalışmaz. Bu işlem geri alınamaz.")
        }
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: Metrics.sectionSpacing + 4) {
            if let formError = model.formError { NoticeBox(kind: .error, text: formError) }
            if let formNotice = model.formNotice { NoticeBox(kind: .warning, text: formNotice) }
            serverGroup
            modeGroup
            loginGroup
            hostKeyGroup
        }
        .padding(.horizontal, 20)
        .padding(.top, 20)
        .padding(.bottom, 16)
    }

    // MARK: Sunucu

    private var serverGroup: some View {
        PanelGroup(title: "Sunucu") {
            FormRow(
                label: "Kısa ad", error: model.errors[.alias],
                helper: "Terminalde: \(SSHPresentation.exampleCommand(alias: model.form.alias))"
            ) {
                TextField("", text: bind(\.alias, .alias), prompt: Text("sunucu1"))
                    .accessibilityLabel("Kısa ad")
            }
            RowDivider()
            FormRow(label: "Adres", error: model.errors[.host]) {
                TextField("", text: bind(\.host, .host), prompt: Text("sunucu1.example.com"))
                    .accessibilityLabel("Adres")
            }
            RowDivider()
            FormRow(label: "Port", error: model.errors[.port]) {
                TextField("", text: bind(\.port, .port), prompt: Text("22"))
                    .accessibilityLabel("Port")
            }
            RowDivider()
            FormRow(label: "Kullanıcı adı", error: model.errors[.username]) {
                TextField("", text: bind(\.username, .username), prompt: Text("deneme"))
                    .accessibilityLabel("Kullanıcı adı")
            }
            RowDivider()
            FormRow(
                label: "VPN", helper: model.vpnProfiles.isEmpty
                    ? "VPN profili yok."
                    : "İsteğe bağlı. Kapalıyken panelde “VPN kapalı” yazar."
            ) {
                Picker("VPN", selection: Binding(get: { model.selectedVPN }, set: { model.vpnProfileID = $0 })) {
                    Text("Yok").tag(UUID?.none)
                    ForEach(model.vpnProfiles) { profile in Text(profile.name).tag(UUID?.some(profile.id)) }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .fixedSize()
                .disabled(model.vpnProfiles.isEmpty)
                .accessibilityLabel("VPN profili")
            }
        }
    }

    // MARK: Kip

    private var modeGroup: some View {
        PanelGroup(title: "Kip") {
            ModeChoiceRow(mode: .prompt, selected: model.mode == .prompt) { model.mode = .prompt }
            RowDivider()
            ModeChoiceRow(mode: .passwordless, selected: model.mode == .passwordless) { model.mode = .passwordless }
            if model.needsSystemApproval {
                RowDivider()
                noteRow("Bu değişiklik kaydedilirken sistem onayı istenir.", symbol: "lock.fill")
            }
        }
    }

    // MARK: Giriş bilgisi

    private var loginGroup: some View {
        PanelGroup(title: "Giriş bilgisi") {
            noteRow(
                model.mode == .passwordless
                    ? "Şifresiz kip için gerekli. Bağlantıyı GateGlance bu bilgiyle açar, terminal şifre sormaz."
                    : "İsteğe bağlı ve önerilmez. Şifreli kipte terminal şifreyi her seferinde sorar; kayıtlı bilgi yalnız Şifresiz kipe geçince kullanılır.",
                symbol: model.mode == .passwordless ? "info.circle.fill" : "exclamationmark.triangle.fill"
            )
            RowDivider()
            FormRow(label: "Tür") {
                Picker("Tür", selection: Binding(get: { model.authKind }, set: { model.selectAuthKind($0) })) {
                    Text("Şifre").tag(SSHAuthKind.password)
                    Text("Özel anahtar").tag(SSHAuthKind.privateKey)
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .accessibilityLabel("Giriş türü")
            }
            RowDivider()
            switch model.authKind {
            case .password: passwordRows
            case .privateKey: keyRows
            }
        }
    }

    @ViewBuilder
    private var passwordRows: some View {
        FormRow(label: "Şifre", error: model.errors[.password]) {
            SecureField("", text: Binding(
                get: { model.password },
                set: { model.password = $0; model.clearError(.password) }
            ), prompt: Text(model.storedPassword && !model.removePassword ? "Kayıtlı, değiştirmek için yazın" : "Şifre"))
                .accessibilityLabel("Şifre")
                .disabled(model.removePassword)
        }
        if model.storedPassword {
            RowDivider()
            removeRow(noun: "şifre", removed: model.removePassword) { model.toggleRemove(.password) }
        }
    }

    @ViewBuilder
    private var keyRows: some View {
        FormRow(
            label: "Özel anahtar", error: model.errors[.privateKey],
            helper: model.storedPrivateKey
                ? "Değiştirmek için yeni dosya seçin. Dosyanın içeriği kasaya yazılır; dosya yolu saklanmaz."
                : "Dosyanın içeriği kasaya yazılır; dosya yolu saklanmaz."
        ) {
            HStack(spacing: 8) {
                Text(keyStatusText)
                    .font(.system(size: 13))
                    .foregroundStyle(model.loadedKey == nil ? Color.secondaryText : Color.primary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 4)
                Button("Dosya seç…") { model.chooseKeyFile() }
                    .buttonStyle(.action)
                    .disabled(model.removePrivateKey)
            }
        }
        if model.storedPrivateKey {
            RowDivider()
            removeRow(noun: "özel anahtar", removed: model.removePrivateKey) { model.toggleRemove(.privateKey) }
        }
        RowDivider()
        FormRow(label: "Anahtar parolası", error: model.errors[.passphrase]) {
            SecureField("", text: Binding(
                get: { model.passphrase },
                set: { model.passphrase = $0; model.clearError(.passphrase) }
            ), prompt: Text(model.storedPassphrase && !model.removePassphrase ? "Kayıtlı, değiştirmek için yazın" : "Yoksa boş bırakın"))
                .accessibilityLabel("Anahtar parolası")
                .disabled(model.removePassphrase || model.removePrivateKey)
        }
        if model.storedPassphrase && !model.removePrivateKey {
            RowDivider()
            removeRow(noun: "anahtar parolası", removed: model.removePassphrase) { model.toggleRemove(.passphrase) }
        }
    }

    private var keyStatusText: String {
        if let loaded = model.loadedKey { return loaded.fileName + " seçildi" }
        if model.removePrivateKey { return "Kayıtlı anahtar kaldırılacak" }
        return model.storedPrivateKey ? "Kayıtlı" : "Seçilmedi"
    }

    private func removeRow(noun: String, removed: Bool, action: @escaping () -> Void) -> some View {
        HStack(spacing: 8) {
            Text(removed ? "Kayıtlı \(noun) kaldırılacak" : "Kayıtlı \(noun) var")
                .font(.system(size: 13))
                .foregroundStyle(removed ? Color.primary : Color.secondaryText)
            Spacer(minLength: 8)
            Button(removed ? "Geri al" : "Kaldır", action: action)
                .buttonStyle(.action)
                .accessibilityLabel(removed ? "Kayıtlı \(noun) kaldırmayı geri al" : "Kayıtlı \(noun) kaldır")
        }
        .padding(.horizontal, Metrics.cardPadding)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, minHeight: Metrics.rowHeight, alignment: .leading)
    }

    // MARK: Sunucu anahtarı

    private var hostKeyGroup: some View {
        PanelGroup(title: "Sunucu anahtarı") {
            let keys = model.hostKeys
            FormRow(
                label: "Durum", error: model.errors[.hostKeys],
                helper: keys.isEmpty && model.errors[.hostKeys] == nil && model.mode == .passwordless
                    ? "Şifresiz kip için onaylı anahtar gerekir." : nil
            ) {
                VStack(alignment: .leading, spacing: 8) {
                    if keys.isEmpty {
                        Text("Onaylanmadı").font(.system(size: 13))
                    } else {
                        KeyList(keys: SSHHostKeyComparison.display(stored: keys), perLine: 25)
                        if model.hostKeysPendingSave {
                            Text("Onaylandı. Kaydedince geçerli olur.")
                                .font(.system(size: 12))
                                .foregroundStyle(Color.secondaryText)
                        }
                    }
                    if model.scan == .idle {
                        Button(keys.isEmpty ? "Anahtarı al" : "Yeniden al") { model.scanHostKeys() }
                            .buttonStyle(.action)
                            .accessibilityHint("Sunucuya bağlanıp anahtarını okur; hiçbir şey kaydetmez")
                    }
                }
            }
            scanBlock
        }
    }

    @ViewBuilder
    private var scanBlock: some View {
        switch model.scan {
        case .idle:
            EmptyView()
        case .scanning:
            RowDivider()
            HStack(spacing: 8) {
                Text("Sunucudan anahtar alınıyor…")
                    .font(.system(size: 13))
                    .foregroundStyle(Color.secondaryText)
                Spacer(minLength: 8)
                Button("Vazgeç") { model.cancelScan() }.buttonStyle(.action)
            }
            .padding(.horizontal, Metrics.cardPadding)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, minHeight: Metrics.rowHeight, alignment: .leading)
            .accessibilityElement(children: .contain)
        case .failed(let message):
            RowDivider()
            VStack(alignment: .leading, spacing: 8) {
                Label {
                    Text(message).fixedSize(horizontal: false, vertical: true)
                } icon: {
                    Image(systemName: "exclamationmark.circle.fill").foregroundStyle(.red)
                }
                .font(.system(size: 13))
                .accessibilityLabel("Hata: \(message)")
                Button("Tamam") { model.cancelScan() }.buttonStyle(.action)
            }
            .scanPadding()
        case .done(let keys, let comparison):
            RowDivider()
            VStack(alignment: .leading, spacing: 10) {
                switch comparison {
                case .firstTime(let new):
                    sentence("Sunucu şu anahtarları gösterdi. İzi sunucu yöneticisiyle ya da güvendiğiniz başka bir yolla doğruladıysanız onaylayın.")
                    KeyList(keys: new, perLine: 25)
                    approvalButtons(title: "Anahtarı onayla", keys: keys)
                case .same(let same):
                    sentence("Sunucunun anahtarı kayıtlıyla aynı.")
                    KeyList(keys: same, perLine: 25)
                    Button("Tamam") { model.cancelScan() }.buttonStyle(.actionProminent)
                case .changed(let old, let new):
                    NoticeBox(
                        kind: .warning,
                        text: "Sunucunun anahtarı değişmiş. Sunucu yeniden kurulmuş olabilir ya da biri araya girmiş olabilir. Yöneticisiyle doğrulamadan onaylamayın."
                    )
                    HStack(alignment: .top, spacing: Metrics.cardPadding) {
                        keyColumn(title: "Eski", keys: old)
                        keyColumn(title: "Yeni", keys: new)
                    }
                    approvalButtons(title: "Yeni anahtarı onayla", keys: keys)
                }
            }
            .scanPadding()
        }
    }

    /// Vazgeç vurgulu, onay sade: güven verme eylemi öne çıkmaz.
    private func approvalButtons(title: String, keys: [SSHHostKey]) -> some View {
        HStack {
            Button("Vazgeç") { model.cancelScan() }.buttonStyle(.actionProminent)
            Button(title) { model.approveScanned() }.buttonStyle(.action)
        }
    }

    private func keyColumn(title: String, keys: [SSHHostKeyDisplay]) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Color.secondaryText)
            KeyList(keys: keys, perLine: 18)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func sentence(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 13))
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func noteRow(_ text: String, symbol: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: symbol)
                .font(.system(size: 12))
                .foregroundStyle(Color.secondaryText)
                .padding(.top, 1)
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
    }

    // MARK: Düğmeler

    private var footer: some View {
        VStack(spacing: 0) {
            RowDivider(inset: 0)
            HStack {
                if !model.isNew {
                    Button("Sil…") { model.confirmingDelete = true }
                        .buttonStyle(.action)
                        .disabled(model.saving)
                }
                Spacer()
                Button("Vazgeç") { model.close() }
                    .keyboardShortcut(.cancelAction)
                    .buttonStyle(.action)
                Button("Kaydet") { model.save() }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.actionProminent)
                    .disabled(model.saving)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
        }
    }

    private func bind(_ keyPath: WritableKeyPath<SSHFormDraft, String>, _ field: SSHField) -> Binding<String> {
        Binding(
            get: { model.form[keyPath: keyPath] },
            set: { model.form[keyPath: keyPath] = $0; model.clearError(field); model.clearError(.hostKeys) }
        )
    }
}

private extension View {
    func scanPadding() -> some View {
        padding(.horizontal, Metrics.cardPadding)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Kip seçeneği: radyo simgesi, ad ve tek cümlelik açıklama. Satırın tamamı tıklanır.
struct ModeChoiceRow: View {
    let mode: SSHMode
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: selected ? "largecircle.fill.circle" : "circle")
                    .font(.system(size: 15))
                    .foregroundStyle(selected ? Color.accentColor : Color.secondaryText)
                    .frame(width: 20)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(SSHPresentation.modeLabel(mode)).font(.system(size: 13, weight: .medium))
                    Text(SSHPresentation.modeSentence(mode))
                        .font(.system(size: 12))
                        .foregroundStyle(Color.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, Metrics.cardPadding)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, minHeight: Metrics.rowHeight, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressScaleStyle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(SSHPresentation.modeLabel(mode)). \(SSHPresentation.modeSentence(mode))")
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
    }
}

/// Sunucu anahtarı listesi: tür ve satırlara bölünmüş iz (seçilip kopyalanabilir).
struct KeyList: View {
    let keys: [SSHHostKeyDisplay]
    let perLine: Int

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(keys) { key in
                VStack(alignment: .leading, spacing: 1) {
                    Text(key.type).font(.system(size: 12, weight: .medium))
                    Text(FingerprintFormat.ssh(key.fingerprint, perLine: perLine))
                        .font(.system(size: 12, design: .monospaced))
                        .fixedSize()
                        .textSelection(.enabled)
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("\(key.type) anahtarı")
                .accessibilityValue(key.fingerprint)
            }
        }
    }
}
