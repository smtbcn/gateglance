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
        formError = nil
        guard let profile = validate() else { return }
        let newPassword: Secret? = password.isEmpty ? nil : Secret(password)
        Task {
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
        Task {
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

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let formError = model.formError {
                NoticeBox(kind: .error, text: formError)
            }

            field("Ad", error: model.errors[.name]) {
                TextField("", text: bind(\.name, .name), prompt: Text("Ofis VPN"))
                    .accessibilityLabel("Ad")
            }

            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .top, spacing: 10) {
                    field("Adres", error: nil) {
                        TextField("", text: bind(\.host, .host), prompt: Text("vpn.example.com"))
                            .accessibilityLabel("Adres")
                    }
                    field("Port", error: nil) {
                        TextField("", text: bind(\.port, .port), prompt: Text("443"))
                            .accessibilityLabel("Port")
                    }
                    .frame(width: 80)
                }
                // Hata iletileri iki alanın altında, tam genişlikte.
                errorLine(model.errors[.host])
                errorLine(model.errors[.port])
            }

            field("Kullanıcı adı", error: model.errors[.username]) {
                TextField("", text: bind(\.username, .username), prompt: Text("deneme"))
                    .accessibilityLabel("Kullanıcı adı")
            }

            field("Şifre", error: model.errors[.password],
                  helper: model.hasStoredPassword ? "Kayıtlı şifre gösterilmez." : nil) {
                SecureField("", text: Binding(
                    get: { model.password },
                    set: { model.password = $0; model.clearError(.password) }
                ), prompt: Text(model.hasStoredPassword ? "Kayıtlı, değiştirmek için yazın" : "Şifre"))
                    .accessibilityLabel("Şifre")
            }

            field("Sertifika parmak izi (isteğe bağlı)", error: model.errors[.trustedCerts],
                  helper: "Her satıra bir parmak izi. İki nokta ve boşluklu yapıştırma kabul edilir.") {
                TextField("", text: bind(\.trustedCerts, .trustedCerts), prompt: Text("64 haneli onaltılık değer"), axis: .vertical)
                    .lineLimit(2...4)
                    .font(.system(.callout, design: .monospaced))
                    .accessibilityLabel("Sertifika parmak izi")
            }

            HStack(alignment: .top, spacing: 10) {
                field("Realm (isteğe bağlı)", error: model.errors[.realm]) {
                    TextField("", text: bind(\.realm, .realm))
                        .accessibilityLabel("Realm")
                }
                field("Denetim adresi (isteğe bağlı)", error: model.errors[.probeAddress]) {
                    TextField("", text: bind(\.probeAddress, .probeAddress), prompt: Text("10.0.0.1:443"))
                        .accessibilityLabel("Denetim adresi")
                }
            }

            HStack {
                if !model.isNew {
                    Button("Sil…", role: .destructive) { model.confirmingDelete = true }
                }
                Spacer()
                Button("Vazgeç") { model.close() }
                    .keyboardShortcut(.cancelAction)
                Button("Kaydet") { model.save() }
                    .keyboardShortcut(.defaultAction)
            }
            .padding(.top, 4)
        }
        .textFieldStyle(.roundedBorder)
        .padding(20)
        .frame(width: 440)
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

    /// Görünür etiket üstte, hata alanın hemen altında.
    private func field<Content: View>(
        _ label: String, error: String?, helper: String? = nil, @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label).font(.callout)
            content()
            if error != nil {
                errorLine(error)
            } else if let helper {
                Text(helper)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func errorLine(_ error: String?) -> some View {
        if let error {
            Label {
                Text(error).fixedSize(horizontal: false, vertical: true)
            } icon: {
                Image(systemName: "exclamationmark.circle.fill").foregroundStyle(.red)
            }
            .font(.caption)
            .accessibilityLabel("Hata: \(error)")
        }
    }
}
