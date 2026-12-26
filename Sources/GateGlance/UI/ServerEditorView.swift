import GateGlanceCore
import SwiftUI
import UniformTypeIdentifiers

/// Sunucu penceresi. Yeni sunucuda adımlar: seçim (Yapıştır / Bu Mac'ten al / Elle) → form → parmak izi sorusu → sonuç.
/// Görünen form en çok ad, adres, kullanıcı ve şifre ya da anahtardır; port, kip, VPN ve anahtar parolası "Gelişmiş"tedir.
struct ServerEditorView: View {
    @ObservedObject var model: SSHEditorModel
    @ObservedObject var ssh: SSHModel
    /// Form bu yükseklikten uzunsa kayar; düğmeler altta sabit kalır. nil: sınırsız (anlık görüntü).
    var maxContentHeight: CGFloat? = 600

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 0) {
            switch model.step {
            case .choose:
                chooseStep
            case .form:
                scrolling { formContent }
                formFooter
            case .fingerprint:
                scrolling { fingerprintContent }
                fingerprintFooter
            case .result:
                ServerResultView(ssh: ssh, ids: model.savedID.map { [$0] } ?? [], done: { model.close() })
            }
        }
        .textFieldStyle(.plain)
        .frame(width: 480)
        .quickAnimation(reduceMotion, value: model.step)
        .quickAnimation(reduceMotion, value: model.advancedOpen)
        .onDrop(of: [UTType.fileURL], isTargeted: nil) { providers in
            guard model.step == .form, let provider = providers.first else { return false }
            _ = provider.loadObject(ofClass: URL.self) { url, _ in
                guard let url else { return }
                Task { @MainActor in model.loadKey(from: url) }
            }
            return true
        }
        .task { await model.loadHomeHints() }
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

    @ViewBuilder
    private func scrolling<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        if let maxContentHeight {
            ScrollView { content() }.frame(maxHeight: maxContentHeight)
        } else {
            content()
        }
    }

    private func page<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: Metrics.sectionSpacing + 4) { content() }
            .padding(.horizontal, 20)
            .padding(.top, 20)
            .padding(.bottom, 16)
    }

    // MARK: Seçim

    private var chooseStep: some View {
        VStack(spacing: 0) {
            page {
                Text("Sunucu bilgisini nasıl vereceksiniz?").font(.system(size: 15, weight: .semibold))
                HStack(alignment: .top, spacing: 10) {
                    ChoiceCard(systemImage: "doc.on.clipboard", title: "Yapıştır", detail: "IP, kullanıcı ve şifre ya da ssh komutu", isSelected: true) {
                        model.pasteFromPasteboard()
                    }
                    ChoiceCard(systemImage: "macbook", title: "Bu Mac'ten al", detail: "ssh ayarınızdaki sunucular") {
                        model.openImport()
                    }
                    ChoiceCard(systemImage: "keyboard", title: "Elle", detail: "Alanları kendiniz doldurun") {
                        model.startManually()
                    }
                }
                PasteBox(text: $model.pasteText) { model.applyTypedPaste() }
            }
            footerBar {
                SecondaryButton(title: "Vazgeç") { model.close() }.keyboardShortcut(.cancelAction)
                PrimaryButton(title: "Devam") { model.applyTypedPaste() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(model.pasteText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
    }

    // MARK: Form

    private var formContent: some View {
        page {
            if let formError = model.formError { NoticeBox(kind: .error, text: formError) }
            if let formNotice = model.formNotice { NoticeBox(kind: .warning, text: formNotice) }
            if model.pastedSummary {
                Text("Yapıştırdığınız bilgilerden dolduruldu. Yalnız eksikler soruluyor.")
                    .font(.system(size: 12))
                    .foregroundStyle(Color.secondaryText)
            }
            serverGroup
            loginGroup
            advancedGroup
        }
    }

    /// Yapıştırılan özette bulunan ve emin olunan alan salt gösterilir; eksik ya da tahmin edilen alan girdi olur.
    private func isInput(_ field: SSHField) -> Bool {
        !model.pastedSummary || model.asking.contains(field) || model.uncertain.contains(field)
    }

    private func checkNote(_ field: SSHField) -> String? {
        model.uncertain.contains(field) ? "Kontrol edin" : nil
    }

    private var serverGroup: some View {
        PanelGroup(title: "Sunucu") {
            FormRow(
                label: "Kısa ad", error: model.errors[.alias],
                helper: model.aliasWarning ?? "Terminalde: \(SSHPresentation.exampleCommand(alias: model.form.alias))"
            ) {
                TextField("", text: bind(\.alias, .alias), prompt: Text("sunucu1"))
                    .accessibilityLabel("Kısa ad")
            }
            RowDivider()
            if isInput(.host) {
                FormRow(label: "Adres", error: model.errors[.host], helper: checkNote(.host)) {
                    TextField("", text: bind(\.host, .host), prompt: Text("sunucu1.example.com"))
                        .accessibilityLabel("Adres")
                }
            } else {
                ValueRow(title: "Adres", value: model.form.host)
            }
            RowDivider()
            if isInput(.username) {
                FormRow(label: "Kullanıcı adı", error: model.errors[.username], helper: checkNote(.username)) {
                    TextField("", text: bind(\.username, .username), prompt: Text("deneme"))
                        .accessibilityLabel("Kullanıcı adı")
                }
            } else {
                ValueRow(title: "Kullanıcı adı", value: model.form.username)
            }
        }
    }

    // MARK: Giriş bilgisi

    private var loginGroup: some View {
        PanelGroup(title: "Giriş") {
            if !model.pastedSummary || model.asking.contains(.password) || model.uncertain.contains(.password) || model.authKind == .privateKey {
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
            }
            switch model.authKind {
            case .password: passwordRows
            case .privateKey: keyRows
            }
            if model.mode == .passwordless {
                RowDivider()
                noteRow(
                    "Şifresiz kip: bu Mac'teki her program sormadan girebilir.",
                    symbol: "info.circle.fill"
                )
            }
        }
    }

    @ViewBuilder
    private var passwordRows: some View {
        if model.pastedSummary, !model.asking.contains(.password), !model.uncertain.contains(.password), !model.password.isEmpty {
            // Şifre kapalı gösterilir; metin kutusu yok.
            ValueRow(title: "Şifre", value: String(repeating: "•", count: 8))
        } else {
            FormRow(label: "Şifre", error: model.errors[.password], helper: checkNote(.password)) {
                SecureField("", text: Binding(
                    get: { model.password },
                    set: { model.password = $0; model.clearError(.password) }
                ), prompt: Text(model.storedPassword && !model.removePassword ? "Kayıtlı, değiştirmek için yazın" : "Şifre"))
                    .accessibilityLabel("Şifre")
                    .disabled(model.removePassword)
            }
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
            helper: model.errors[.privateKey] != nil ? nil
                : (model.storedPrivateKey ? "Değiştirmek için yeni dosya seçin. Dosyanın içeriği kasaya yazılır." : "Dosyayı pencereye bırakın, seçin ya da metni yapıştırın.")
        ) {
            VStack(alignment: .leading, spacing: 8) {
                Text(keyStatusText)
                    .font(.system(size: 13))
                    .foregroundStyle(model.loadedKey == nil ? Color.secondaryText : Color.primary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                HStack(spacing: 8) {
                    Button("Dosya seç…") { model.chooseKeyFile() }
                        .buttonStyle(.action)
                        .disabled(model.removePrivateKey)
                    Button("Yapıştır") { model.pasteKeyFromPasteboard() }
                        .buttonStyle(.action)
                        .disabled(model.removePrivateKey)
                    if !model.keyCandidates.isEmpty {
                        Menu("~/.ssh") {
                            ForEach(model.keyCandidates) { candidate in
                                Button(candidate.name) { model.loadKey(from: URL(fileURLWithPath: candidate.path)) }
                            }
                        }
                        .menuStyle(.borderlessButton)
                        .fixedSize()
                        .accessibilityLabel("~/.ssh içindeki anahtarlar")
                    }
                }
                if model.publicKeyPeer != nil {
                    Button("Özel anahtarı kullan") { model.usePeerPrivateKey() }
                        .buttonStyle(.action)
                        .accessibilityHint("Seçilen açık anahtarın eşi olan özel anahtar dosyasını yükler")
                }
            }
        }
        if model.storedPrivateKey {
            RowDivider()
            removeRow(noun: "özel anahtar", removed: model.removePrivateKey) { model.toggleRemove(.privateKey) }
        }
    }

    private var keyStatusText: String {
        if let loaded = model.loadedKey { return loaded.fileName + " seçildi" }
        if model.removePrivateKey { return "Kayıtlı anahtar kaldırılacak" }
        return model.storedPrivateKey ? "Kayıtlı" : "Seçilmedi"
    }

    // MARK: Gelişmiş

    private var advancedGroup: some View {
        DisclosureSection("Gelişmiş", isOpen: $model.advancedOpen) {
            FormRow(label: "Port", error: model.errors[.port], helper: checkNote(.port)) {
                TextField("", text: bind(\.port, .port), prompt: Text("22"))
                    .accessibilityLabel("Port")
            }
            RowDivider()
            ModeChoiceRow(mode: .passwordless, selected: model.mode == .passwordless) { model.mode = .passwordless }
            RowDivider()
            ModeChoiceRow(mode: .prompt, selected: model.mode == .prompt) { model.mode = .prompt }
            if model.needsSystemApproval {
                RowDivider()
                noteRow("Bu değişiklik kaydedilirken sistem onayı istenir.", symbol: "lock.fill")
            }
            if model.authKind == .privateKey {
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
            if !model.isNew {
                RowDivider()
                hostKeyRow
            }
        }
    }

    /// Var olan sunucuda onaylı anahtarın durumu; yeniden almak parmak izi adımını açar.
    private var hostKeyRow: some View {
        let keys = model.hostKeys
        return FormRow(
            label: "Sunucu anahtarı", error: model.errors[.hostKeys],
            helper: keys.isEmpty && model.errors[.hostKeys] == nil && model.mode == .passwordless ? "Şifresiz kip için onaylı anahtar gerekir." : nil
        ) {
            VStack(alignment: .leading, spacing: 8) {
                if keys.isEmpty {
                    Text("Onaylanmadı").font(.system(size: 13))
                } else {
                    if let key = SSHPaste.primary(model.hostKeyDisplay) {
                        Text(key.type).font(.system(size: 12, weight: .medium))
                        Text(FingerprintFormat.ssh(key.fingerprint, perLine: 32))
                            .font(.system(size: 11, design: .monospaced))
                            .textSelection(.enabled)
                            .fixedSize()
                    }
                    if model.hostKeysPendingSave {
                        Text("Onaylandı. Kaydedince geçerli olur.").font(.system(size: 12)).foregroundStyle(Color.secondaryText)
                    }
                }
                Button(keys.isEmpty ? "Anahtarı al" : "Yeniden al") { model.rescanFromForm() }
                    .buttonStyle(.action)
                    .accessibilityHint("Sunucuya bağlanıp anahtarını okur; hiçbir şey kaydetmez")
            }
        }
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

    // MARK: Parmak izi

    /// Tek sade soru, tek iz (ed25519 varsa o); diğerleri kapalı "Ayrıntı"da.
    private var fingerprintContent: some View {
        page {
            switch model.scan {
            case .idle:
                if let refusal = model.fingerprintRefusal {
                    NoticeBox(kind: .error, text: refusal)
                } else {
                    EmptyView()
                }
            case .scanning:
                Text("Sunucudan parmak izi alınıyor…").font(.system(size: 13)).foregroundStyle(Color.secondaryText)
            case .failed(let message):
                NoticeBox(kind: .error, text: message)
            case .done(_, let comparison):
                if let refusal = model.fingerprintRefusal {
                    NoticeBox(kind: .error, text: refusal)
                }
                switch comparison {
                case .firstTime(let keys), .same(let keys):
                    if model.fingerprintRefusal == nil {
                        VStack(alignment: .leading, spacing: Space.xs) {
                            Text("Bu sunucuya ilk kez bağlanılıyor.").font(.headline15)
                            Text("Bilgiyi verenden parmak izi aldıysan karşılaştır.")
                                .font(.body13)
                                .foregroundStyle(Color.secondaryText)
                        }
                    } else {
                        Text("Sunucunun gösterdiği parmak izi:").font(.body13)
                    }
                    singleKey(keys)
                case .changed(let old, let new):
                    NoticeBox(
                        kind: .warning,
                        text: "Sunucunun anahtarı değişmiş. Sunucu yeniden kurulmuş olabilir ya da biri araya girmiş olabilir. Yöneticisiyle doğrulamadan onaylamayın."
                    )
                    HStack(alignment: .top, spacing: Metrics.cardPadding) {
                        keyColumn(title: "Eski", keys: SSHPaste.primary(old).map { [$0] } ?? [])
                        keyColumn(title: "Yeni", keys: SSHPaste.primary(new).map { [$0] } ?? [])
                    }
                }
            }
        }
    }

    private func singleKey(_ keys: [SSHHostKeyDisplay]) -> some View {
        let shown = SSHPaste.primary(keys)
        let others = keys.filter { $0.id != shown?.id }
        return VStack(alignment: .leading, spacing: 8) {
            if let shown {
                VStack(alignment: .leading, spacing: 4) {
                    Text("\(model.endpoint.host) · \(shown.type)").font(.system(size: 12, weight: .medium)).foregroundStyle(Color.secondaryText)
                    Text(shown.fingerprint)
                        .font(.system(size: 12, design: .monospaced))
                        .textSelection(.enabled)
                        .fixedSize()
                }
                .padding(Metrics.cardPadding)
                .frame(maxWidth: .infinity, alignment: .leading)
                .groupSurface()
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("\(shown.type) anahtarı")
                .accessibilityValue(shown.fingerprint)
            }
            if !others.isEmpty {
                DisclosureGroup("Ayrıntı") {
                    KeyList(keys: others, perLine: 60).padding(.top, 6)
                }
                .font(.system(size: 12))
            }
        }
    }

    private func keyColumn(title: String, keys: [SSHHostKeyDisplay]) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.system(size: 12, weight: .medium)).foregroundStyle(Color.secondaryText)
            KeyList(keys: keys, perLine: 22)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var fingerprintFooter: some View {
        footerBar {
            switch model.scan {
            case .scanning:
                Button("Vazgeç") { model.cancelScan() }.keyboardShortcut(.cancelAction).buttonStyle(.actionProminent)
            case .failed:
                Button("Geri") { model.cancelScan() }.keyboardShortcut(.cancelAction).buttonStyle(.action)
                Button("Yeniden dene") { model.scanHostKeys() }.buttonStyle(.actionProminent)
            case .done(_, .changed):
                // Değişmiş anahtar: güvenli seçenek (vazgeç) vurgulu, onay sade.
                Button("Yeni anahtarı onayla") { model.approveFingerprint() }.buttonStyle(.action)
                Button("Vazgeç") { model.cancelScan() }.keyboardShortcut(.cancelAction).buttonStyle(.actionProminent)
            case .done where model.fingerprintRefusal != nil:
                Button("Geri") { model.cancelScan() }.keyboardShortcut(.defaultAction).buttonStyle(.actionProminent)
            case .done:
                Button("Geri") { model.cancelScan() }.keyboardShortcut(.cancelAction).buttonStyle(.action)
                Button("Devam et") { model.approveFingerprint() }.keyboardShortcut(.defaultAction).buttonStyle(.actionProminent).disabled(model.saving)
            case .idle:
                Button("Geri") { model.cancelScan() }.keyboardShortcut(.cancelAction).buttonStyle(.actionProminent)
            }
        }
    }

    // MARK: Ortak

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

    private func footerBar<Buttons: View>(@ViewBuilder _ buttons: () -> Buttons) -> some View {
        VStack(spacing: 0) {
            RowDivider(inset: 0)
            HStack { Spacer(); buttons() }
                .padding(.horizontal, 20)
                .padding(.vertical, 12)
        }
    }

    private var formFooter: some View {
        VStack(spacing: 0) {
            RowDivider(inset: 0)
            HStack {
                if !model.isNew {
                    Button("Sil…") { model.confirmingDelete = true }
                        .buttonStyle(.action)
                        .disabled(model.saving)
                }
                if model.pastedSummary {
                    Button("Düzenle") { model.editPastedFields() }.buttonStyle(.action)
                }
                Spacer()
                Button("Vazgeç") { model.close() }
                    .keyboardShortcut(.cancelAction)
                    .buttonStyle(.action)
                Button(model.isNew ? "Devam" : "Kaydet") { model.save() }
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

