import GateGlanceCore
import SwiftUI

/// Profil düzenleme penceresinin durumu. Şifre yalnız bu nesnede ve yalnız pencere açıkken tutulur.
@MainActor
final class ProfileEditorModel: ObservableObject {
    let id: UUID
    let isNew: Bool
    let hasStoredPassword: Bool
    private let vpn: VPNModel

    @Published var draft: ProfileDraft
    @Published var password = ""
    @Published var errors: [ProfileField: String] = [:]
    @Published var formError: String?
    @Published var confirmingDelete = false
    @Published private(set) var saving = false

    var close: () -> Void = {}

    init(vpn: VPNModel, entry: ProfileEntry?) {
        self.vpn = vpn
        id = entry?.id ?? UUID()
        isNew = entry == nil
        hasStoredPassword = entry?.hasPassword ?? false
        draft = entry.map { ProfileDraft(profile: $0.profile) } ?? ProfileDraft()
    }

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
        // İstek sürerken ikinci kayıt ya da silme gönderilmez (onay penceresi beklerken de).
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

    func delete() {
        guard !saving else { return }
        saving = true
        formError = nil
        Task {
            defer { saving = false }
            do {
                try await vpn.delete(id)
                clearSecrets()
                close()
            } catch let error as VPNServiceError {
                formError = error.message
            } catch {
                formError = "Silinemedi."
            }
        }
    }

    /// Pencere kapanırken çağrılır.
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

    init(model: ProfileEditorModel) {
        self.model = model
        let draft = model.draft
        let hasAdvanced = !draft.realm.isEmpty || !draft.probeAddress.isEmpty
        let hasAdvancedError = model.errors[.realm] != nil || model.errors[.probeAddress] != nil
        _advancedOpen = State(initialValue: hasAdvanced || hasAdvancedError)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Metrics.sectionSpacing + 4) {
            if let formError = model.formError {
                NoticeBox(kind: .error, text: formError)
            }

            PanelGroup(title: "Bağlantı") {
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
                FormRow(label: "Port", error: model.errors[.port]) {
                    TextField("", text: bind(\.port, .port), prompt: Text("443"))
                        .accessibilityLabel("Port")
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

            PanelGroup(title: "Sertifika (isteğe bağlı)") {
                FormRow(label: "Sertifika parmak izi", error: model.errors[.trustedCerts],
                        helper: "Her satıra bir parmak izi. İki nokta ve boşluklu yapıştırma kabul edilir.", stacked: true) {
                    TextField("", text: bind(\.trustedCerts, .trustedCerts), prompt: Text("64 haneli onaltılık değer"), axis: .vertical)
                        .lineLimit(2...4)
                        .font(.system(.callout, design: .monospaced))
                        .accessibilityLabel("Sertifika parmak izi")
                }
            }

            AdvancedGroup(title: "Gelişmiş", isOpen: $advancedOpen) {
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
            .padding(.top, 4)
        }
        .textFieldStyle(.plain)
        .padding(20)
        .frame(width: 440)
        .onChange(of: model.errors) { _, errors in
            if errors[.realm] != nil || errors[.probeAddress] != nil { advancedOpen = true }
        }
        .confirmationDialog(
            "“\(model.draft.name)” silinsin mi?",
            isPresented: $model.confirmingDelete,
            titleVisibility: .visible
        ) {
            Button("Sil", role: .destructive) { model.delete() }
            Button("Vazgeç", role: .cancel) {}
        } message: {
            Text("Kayıtlı şifre de silinir. Bu işlem geri alınamaz.")
        }
    }

    private func bind(_ keyPath: WritableKeyPath<ProfileDraft, String>, _ field: ProfileField) -> Binding<String> {
        Binding(
            get: { model.draft[keyPath: keyPath] },
            set: { model.draft[keyPath: keyPath] = $0; model.clearError(field) }
        )
    }
}
