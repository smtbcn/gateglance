import GateGlanceCore
import SwiftUI

/// Profil formunun durumu. Şifre yalnız bu nesnede ve yalnız form açıkken tutulur.
@MainActor
final class ProfileEditorModel: ObservableObject {
    let id: UUID
    let isNew: Bool
    let hasStoredPassword: Bool
    private let vpn: VPNModel

    @Published var draft: ProfileDraft
    /// Form açıldığındaki alanlar; çıkarken kaydedilmemiş değişiklik bununla anlaşılır.
    private let initialDraft: ProfileDraft
    @Published var password = ""
    @Published var errors: [ProfileField: String] = [:]
    @Published var formError: String?
    @Published private(set) var saving = false

    /// Kayıt ya da silme bitince çağrılır (ve "Vazgeç"te). Panel geçersiz kalmış formun çağrısını kimlikle ayıklar.
    var close: () -> Void = {}
    /// "Sil…" düğmesi: panelin içindeki soru kartını açar.
    var askDelete: () -> Void = {}

    init(vpn: VPNModel, entry: ProfileEntry?) {
        self.vpn = vpn
        id = entry?.id ?? UUID()
        isNew = entry == nil
        hasStoredPassword = entry?.hasPassword ?? false
        let start = entry.map { ProfileDraft(profile: $0.profile) } ?? ProfileDraft()
        draft = start
        initialDraft = start
    }

    /// Alanlardan biri değişti ya da şifre yazıldı.
    var hasUnsavedChanges: Bool { draft != initialDraft || !password.isEmpty }

    var title: String { isNew ? "Profil ekle" : "Profili düzenle" }

    /// Anlık görüntü için: alanları doldurup doğrulamayı çalıştırır.
    func prepareInvalidPreview(_ draft: ProfileDraft, password: String) {
        self.draft = draft
        self.password = password
        _ = validate()
    }

    @discardableResult
    func validate() -> VPNProfile? {
        let result = ProfileValidator.validate(draft, id: id)
        var found = result.errors
        let secret = Secret(password)
        if !password.isEmpty || isNew || !hasStoredPassword {
            if let issue = ProfileValidator.validatePassword(secret) { found[.password] = issue.message }
        }
        errors = found
        return found.isEmpty ? result.profile : nil
    }

    func save() {
        guard !saving else { return }
        formError = nil
        guard let profile = validate() else { return }
        let newPassword: Secret? = password.isEmpty ? nil : Secret(password)
        // İstek sürerken ikinci kayıt ya da silme gönderilmez.
        saving = true
        Task {
            defer { saving = false }
            do {
                try await vpn.save(profile, password: newPassword)
                clearSecrets()
                close()
            } catch let error as VPNServiceError {
                switch error {
                case .invalid(let found): errors = found
                case .authorizationRequired: formError = ProfileChangePolicy.deniedMessage
                default: formError = error.message
                }
            } catch {
                formError = "Kaydedilemedi."
            }
        }
    }

    /// Soru kartındaki "Sil" onayı. Başarıda form kapanır ve nil döner; hata varsa kartta gösterilecek metni verir.
    func confirmDelete() async -> String? {
        guard !saving else { return nil }
        saving = true
        formError = nil
        defer { saving = false }
        do {
            try await vpn.delete(id)
            clearSecrets()
            close()
            return nil
        } catch let error as VPNServiceError {
            return error.message
        } catch {
            return "Silinemedi."
        }
    }

    /// Formdan çıkarken ve panel kapanırken çağrılır.
    func clearSecrets() {
        password = ""
    }

    func clearError(_ field: ProfileField) {
        errors[field] = nil
    }
}

struct ProfileEditorView: View {
    @ObservedObject var model: ProfileEditorModel
    @State private var advancedOpen: Bool
    @State private var certificateOpen: Bool

    private static let advancedFields: [ProfileField] = [.port, .realm, .probeAddress]

    init(model: ProfileEditorModel) {
        self.model = model
        let draft = model.draft
        let hasAdvanced = !draft.realm.isEmpty || !draft.probeAddress.isEmpty || (!draft.port.isEmpty && draft.port != "443")
        let hasAdvancedError = Self.advancedFields.contains { model.errors[$0] != nil }
        _advancedOpen = State(initialValue: hasAdvanced || hasAdvancedError)
        _certificateOpen = State(initialValue: !draft.trustedCerts.isEmpty || model.errors[.trustedCerts] != nil)
    }

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: Space.l) {
                    Text(model.isNew ? "Bir kez kaydedin, panelden tek tıkla bağlanın." : "Değişiklik kaydedilince bir sonraki bağlantıda kullanılır.")
                        .font(.body13)
                        .foregroundStyle(Color.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)

                    if let formError = model.formError {
                        NoticeBox(kind: .error, text: formError)
                    }

                    GroupCard {
                        FormRow(label: "Ad", error: model.errors[.name]) {
                            TextField("", text: bind(\.name, .name), prompt: Text("Ofis VPN"))
                                .accessibilityLabel("Ad")
                        }
                        RowDivider()
                        FormRow(label: "Adres", error: model.errors[.host]) {
                            TextField("", text: bind(\.host, .host), prompt: Text("vpn.example.com"))
                                .accessibilityLabel("Adres")
                        }
                        RowDivider()
                        FormRow(label: "Kullanıcı adı", error: model.errors[.username]) {
                            TextField("", text: bind(\.username, .username), prompt: Text("deneme"))
                                .accessibilityLabel("Kullanıcı adı")
                        }
                        RowDivider()
                        FormRow(label: "Şifre", error: model.errors[.password],
                                helper: model.hasStoredPassword ? "Kayıtlı şifre gösterilmez." : nil) {
                            SecureField("", text: Binding(
                                get: { model.password },
                                set: { model.password = $0; model.clearError(.password) }
                            ), prompt: Text(model.hasStoredPassword ? "Kayıtlı, değiştirmek için yazın" : "Şifre"))
                                .accessibilityLabel("Şifre")
                        }
                    }

                    DisclosureSection("Sertifika", summary: model.draft.trustedCerts.isEmpty ? "isteğe bağlı" : "parmak izi kayıtlı", isOpen: $certificateOpen) {
                        FormRow(label: "Sertifika parmak izi", error: model.errors[.trustedCerts],
                                helper: "Her satıra bir parmak izi. İki nokta ve boşluklu yapıştırma kabul edilir.", stacked: true) {
                            TextField("", text: bind(\.trustedCerts, .trustedCerts), prompt: Text("64 haneli onaltılık değer"), axis: .vertical)
                                .lineLimit(2...4)
                                .font(.system(.callout, design: .monospaced))
                                .accessibilityLabel("Sertifika parmak izi")
                        }
                    }

                    DisclosureSection("Gelişmiş", summary: "port, realm, denetim adresi", isOpen: $advancedOpen) {
                        FormRow(label: "Port", error: model.errors[.port]) {
                            TextField("", text: bind(\.port, .port), prompt: Text("443"))
                                .accessibilityLabel("Port")
                        }
                        RowDivider()
                        FormRow(label: "Realm", error: model.errors[.realm]) {
                            TextField("", text: bind(\.realm, .realm), prompt: Text("İsteğe bağlı"))
                                .accessibilityLabel("Realm")
                        }
                        RowDivider()
                        FormRow(label: "Denetim adresi", error: model.errors[.probeAddress],
                                helper: "Tünel açıkken canlılığı denetler (isteğe bağlı).") {
                            TextField("", text: bind(\.probeAddress, .probeAddress), prompt: Text("10.0.0.1:443"))
                                .accessibilityLabel("Denetim adresi")
                        }
                    }
                }
                .padding(Space.xl)
            }

            // Kaydet satırı sabit altta durur; alanlar kayar.
            RowDivider(inset: 0)
            HStack(spacing: Space.s) {
                if !model.isNew {
                    Button("Sil…") { model.askDelete() }
                        .buttonStyle(GhostButtonStyle(color: .toneDanger))
                        .disabled(model.saving)
                }
                Spacer()
                Button("Vazgeç") { model.close() }
                    .buttonStyle(.secondaryLarge)
                Button(model.saving ? "Kaydediliyor…" : "Kaydet") { model.save() }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.primaryLarge)
                    .disabled(model.saving)
            }
            .padding(.horizontal, Space.xl)
            .padding(.vertical, Space.m)
        }
        .textFieldStyle(.plain)
        .onChange(of: model.errors) { _, errors in
            if Self.advancedFields.contains(where: { errors[$0] != nil }) { advancedOpen = true }
            if errors[.trustedCerts] != nil { certificateOpen = true }
        }
    }

    private func bind(_ keyPath: WritableKeyPath<ProfileDraft, String>, _ field: ProfileField) -> Binding<String> {
        Binding(
            get: { model.draft[keyPath: keyPath] },
            set: { model.draft[keyPath: keyPath] = $0; model.clearError(field) }
        )
    }
}
