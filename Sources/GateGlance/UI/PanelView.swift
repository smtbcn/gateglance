import GateGlanceCore
import SwiftUI

struct PanelActions {
    var editProfile: (UUID?) -> Void = { _ in }
    var openSettings: () -> Void = {}
    var quit: () -> Void = {}
}

/// Menü çubuğu simgesine tıklayınca açılan panel.
struct PanelView: View {
    @ObservedObject var model: VPNModel
    var actions: PanelActions

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 10) {
                if model.isSimulated { SimulatedBanner() }
                if model.status.state == .external {
                    NoticeBox(
                        kind: .info,
                        text: "GateGlance dışında bir VPN açık. O kapanmadan buradan yeni bağlantı açılamaz."
                    )
                }
                if let notice = model.notice {
                    NoticeBox(kind: .error, text: notice)
                }
                if model.entries.isEmpty {
                    emptyState
                } else {
                    profileList
                }
            }
            .padding(14)

            Divider()
            footer
                .padding(14)
        }
        .frame(width: 330)
        .transaction { $0.animation = nil }
    }

    // MARK: Liste

    private var profileList: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(model.entries.enumerated()), id: \.element.id) { index, entry in
                if index > 0 { Divider().padding(.vertical, 8) }
                ProfileRow(model: model, entry: entry, editProfile: { actions.editProfile(entry.id) })
            }
        }
    }

    private var emptyState: some View {
        VStack(spacing: 8) {
            Image(systemName: "shield")
                .font(.system(size: 28))
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            Text("Henüz VPN profili yok")
                .font(.headline)
            Text("Bir profil ekleyin; sonra buradaki anahtarla bağlanırsınız.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            Button {
                actions.editProfile(nil)
            } label: {
                Label("Profil ekle", systemImage: "plus")
            }
            .buttonStyle(.borderedProminent)
            .padding(.top, 2)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 10)
    }

    // MARK: Alt bölüm

    private var footer: some View {
        HStack {
            if !model.entries.isEmpty {
                Button {
                    actions.editProfile(nil)
                } label: {
                    Label("Profil ekle", systemImage: "plus")
                }
            }
            Spacer()
            Button("Ayarlar", action: actions.openSettings)
            Button("Çık", action: actions.quit)
                .keyboardShortcut("q")
        }
        .controlSize(.small)
    }
}

/// Sahte hizmet kullanıldığı sürece görünen satır.
struct SimulatedBanner: View {
    var body: some View {
        Label {
            Text("Deneme kipi: gerçek bağlantı kurulmaz")
        } icon: {
            Image(systemName: "flask.fill").foregroundStyle(.orange)
        }
        .font(.caption)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

/// Tek profil: ad, durum metni, düzenle ve anahtar. Adres ve kullanıcı gösterilmez.
struct ProfileRow: View {
    @ObservedObject var model: VPNModel
    let entry: ProfileEntry
    var editProfile: () -> Void

    var body: some View {
        let state = model.state(for: entry.id)
        let unresponsive = state.isOn && model.noResponse
        let stuck = state == .disconnecting && model.status.closeStuck
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                StateGlyph(state: model.status.state == .external ? .off : state, noResponse: unresponsive)
                VStack(alignment: .leading, spacing: 1) {
                    Text(entry.profile.name)
                        .font(.callout)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Text(entry.hasPassword ? rowText(state, unresponsive: unresponsive, stuck: stuck) : "Şifre kayıtlı değil")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                .accessibilityElement(children: .combine)
                Spacer(minLength: 4)

                Button(action: editProfile) {
                    Image(systemName: "pencil")
                        .frame(width: 22, height: 22)
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .help("Profili düzenle")
                .accessibilityLabel("\(entry.profile.name) profilini düzenle")

                Toggle("\(entry.profile.name) bağlantısı", isOn: Binding(
                    get: { isOn(state) },
                    set: { model.setOn($0, for: entry.id) }
                ))
                .toggleStyle(.switch)
                .controlSize(.small)
                .labelsHidden()
                .disabled(state == .disconnecting || model.status.state == .external)
                .accessibilityLabel("\(entry.profile.name) bağlantısı")
                .accessibilityValue(rowText(state, unresponsive: unresponsive, stuck: stuck))
            }

            if model.pendingSwitch == entry.id { switchConfirm }
            if unresponsive {
                NoticeBox(kind: .warning, text: "Tünel açık görünüyor ama denetim adresi yanıt vermiyor. Bağlantı çalışmıyor olabilir.")
            }
            if stuck { stuckBox }
            problemBox(for: state)
        }
        .accessibilityElement(children: .contain)
    }

    private func rowText(_ state: TunnelState, unresponsive: Bool, stuck: Bool) -> String {
        if unresponsive { return "Açık · yanıt yok" }
        if stuck { return "Kapanmıyor…" }
        return state.rowText
    }

    private func isOn(_ state: TunnelState) -> Bool {
        switch state {
        case .connecting, .on, .disconnecting: return true
        default: return false
        }
    }

    // MARK: Başka profil açıkken geçiş

    private var switchConfirm: some View {
        let current = model.entry(model.status.profileID)?.profile.name ?? "Açık VPN"
        return NoticeBox(kind: .info, text: "\(current) açık. Onu kapatıp “\(entry.profile.name)” açılsın mı?") {
            HStack {
                Button("Vazgeç") { model.cancelSwitch() }
                Button("Kapat ve aç") { model.confirmSwitch() }
                    .buttonStyle(.borderedProminent)
            }
            .controlSize(.small)
        }
    }

    // MARK: Kapanmayan tünel

    /// Süreç kapatma isteğine yanıt vermedi. Zorla kapatma rotaları geri almaz; bu yüzden ayrıca sorulur.
    private var stuckBox: some View {
        NoticeBox(kind: .warning, text: "Bağlantı 10 saniyede kapanmadı. Birkaç saniye daha bekleyebilir ya da zorla kapatabilirsiniz.") {
            if model.pendingForceClose {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Zorla kapatma rotaları ve DNS ayarlarını geri almaz; ağ bağlantınız bozulabilir. Yine de kapatılsın mı?")
                        .font(.caption)
                        .fixedSize(horizontal: false, vertical: true)
                    HStack {
                        Button("Vazgeç") { model.pendingForceClose = false }
                        Button("Zorla kapat") { model.forceClose() }
                            .buttonStyle(.borderedProminent)
                    }
                    .controlSize(.small)
                }
            } else {
                Button("Zorla kapat…") { model.pendingForceClose = true }
                    .controlSize(.small)
            }
        }
    }

    // MARK: Hata ve uyarı

    @ViewBuilder
    private func problemBox(for state: TunnelState) -> some View {
        switch state {
        case .dropped:
            NoticeBox(kind: .warning, text: "Bağlantı koptu. Kendiliğinden yeniden bağlanmaz.") {
                HStack {
                    Button("Yeniden bağlan") { model.connect(entry.id) }
                    Button("Uyarıyı gizle") { model.disconnect() }
                }
                .controlSize(.small)
            }
        case .failed(let failure):
            failureBox(failure)
        default:
            EmptyView()
        }
    }

    @ViewBuilder
    private func failureBox(_ failure: TunnelFailure) -> some View {
        switch failure {
        case .wrongPassword:
            NoticeBox(kind: .error, text: failure.message + " Profili düzenleyip şifreyi güncelleyin.") {
                HStack {
                    Button("Profili düzenle", action: editProfile)
                    Button("Uyarıyı gizle") { model.disconnect() }
                }
                .controlSize(.small)
            }
        case .certificateChanged(let old, let new):
            NoticeBox(kind: .error, text: failure.message) {
                certificateBody(old: old, new: new)
            }
        case .unreachable, .alreadyRunning, .other:
            NoticeBox(kind: .error, text: failure.message) {
                HStack {
                    Button("Yeniden dene") { model.connect(entry.id) }
                    Button("Uyarıyı gizle") { model.disconnect() }
                }
                .controlSize(.small)
            }
        case .otpRequired, .helperMissing:
            NoticeBox(kind: .error, text: failure.message) {
                Button("Uyarıyı gizle") { model.disconnect() }
                    .controlSize(.small)
            }
        }
    }

    /// Eski ve yeni parmak izi yan yana; güven yalnız onayla.
    private func certificateBody(old: [String], new: String?) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 12) {
                fingerprintColumn(title: "Eski", value: old.first, extra: max(old.count - 1, 0), emptyText: "Kayıtlı yok")
                fingerprintColumn(title: "Yeni", value: new, extra: 0, emptyText: "Okunamadı")
            }
            if new != nil {
                if model.pendingTrust {
                    Text("Parmak izini sunucu yöneticisiyle doğruladıysanız güvenin." + (old.isEmpty ? "" : " Eski parmak izi silinir."))
                        .font(.caption)
                        .fixedSize(horizontal: false, vertical: true)
                    HStack {
                        Button("Vazgeç") { model.pendingTrust = false }
                        Button("Yeni sertifikaya güven") { model.trustNewCertificate() }
                            .buttonStyle(.borderedProminent)
                    }
                    .controlSize(.small)
                } else {
                    HStack {
                        Button("Yeni sertifikaya güven…") { model.pendingTrust = true }
                        Button("Uyarıyı gizle") { model.disconnect() }
                    }
                    .controlSize(.small)
                }
            } else {
                Button("Uyarıyı gizle") { model.disconnect() }
                    .controlSize(.small)
            }
        }
    }

    private func fingerprintColumn(title: String, value: String?, extra: Int, emptyText: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.caption.weight(.semibold))
            if let value {
                Text(FingerprintFormat.lines(value))
                    .font(.system(size: 10, design: .monospaced))
                    .fixedSize()
                    .textSelection(.enabled)
                    .accessibilityLabel("\(title) parmak izi")
                    .accessibilityValue(value)
                if extra > 0 {
                    Text("+\(extra) kayıt daha").font(.caption2).foregroundStyle(.secondary)
                }
            } else {
                Text(emptyText).font(.caption).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
