import GateGlanceCore
import SwiftUI

/// Panelin üstündeki durum kartı: simge karesi, durum başlığı, profil adı, anahtar; bağlıyken
/// süre ve sayaçlar; sorun varsa aynı kartta tek cümle ve düğmeler.
struct StatusCard: View {
    @ObservedObject var model: VPNModel
    var actions: PanelActions

    private var entry: ProfileEntry? { model.cardEntry }
    private var status: TunnelStatus { model.status }
    private var text: CardText { model.cardText }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            if case .on(let since) = status.state { stats(since: since) }
            if text.detail != nil { section { detailBlock } }
            if let pending = model.pendingSwitch, let target = model.entry(pending) { section { switchBlock(target: target) } }
            // Yardımcıya ulaşılamadı hem durumda hem uyarıda gelirse kart yalnız bir kez anlatır.
            if let notice = model.notice, !(notice.isHelperUnavailable && isHelperMissing) { section { noticeBlock(notice) } }
        }
        .padding(Metrics.cardPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .groupSurface()
        .accessibilityElement(children: .contain)
    }

    // MARK: Üst satır

    private var tone: StatusTone {
        switch status.state {
        case .off, .connecting: return .neutral
        case .disconnecting: return status.closeStuck ? .warning : .neutral
        case .on: return model.noResponse ? .warning : .good
        case .dropped: return .warning
        case .failed: return .danger
        case .external: return .good
        }
    }

    private var symbol: String {
        if status.state.isOn, model.noResponse { return "exclamationmark.shield.fill" }
        if status.state == .disconnecting, status.closeStuck { return "exclamationmark.shield.fill" }
        return status.state.symbolName
    }

    private var isHelperMissing: Bool {
        if case .failed(.helperMissing) = status.state { return true }
        return false
    }

    private var isOn: Bool {
        switch status.state {
        case .connecting, .on, .disconnecting: return true
        default: return false
        }
    }

    private var toggleDisabled: Bool {
        guard let entry else { return true }
        if status.state == .disconnecting { return true }
        return !entry.hasPassword && status.state == .off
    }

    private var header: some View {
        HStack(spacing: Metrics.cardPadding) {
            if let entry, status.state != .external {
                // Karttaki profil listede yer almaz; düzenlemesi de buradan açılır.
                Button { actions.editProfile(entry.id) } label: {
                    titleBlock(subtitle: entry.profile.name, editable: true)
                }
                .buttonStyle(PressScaleStyle())
                .help("Profili düzenle")
                .accessibilityLabel("\(text.title), \(entry.profile.name)")
                .accessibilityHint("Profili düzenler")
            } else {
                titleBlock(subtitle: status.state == .external ? "GateGlance dışında" : nil, editable: false)
                    .accessibilityElement(children: .combine)
            }
            if let entry, status.state != .external {
                Toggle("\(entry.profile.name) bağlantısı", isOn: Binding(
                    get: { isOn },
                    set: { model.setOn($0, for: entry.id) }
                ))
                .toggleStyle(.switch)
                .tint(.green)
                .labelsHidden()
                .disabled(toggleDisabled)
                .accessibilityLabel("\(entry.profile.name) bağlantısı")
                .accessibilityValue(text.title)
            }
        }
    }

    private func titleBlock(subtitle: String?, editable: Bool) -> some View {
        HStack(spacing: Metrics.cardPadding) {
            StatusSquare(symbol: symbol, tone: tone)
            VStack(alignment: .leading, spacing: 2) {
                Text(text.title)
                    .font(.system(size: 16, weight: .semibold))
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                if let subtitle {
                    HStack(spacing: 4) {
                        Text(subtitle)
                            .lineLimit(1)
                            .truncationMode(.tail)
                        if editable {
                            Image(systemName: "pencil")
                                .fontWeight(.medium)
                                .accessibilityHidden(true)
                        }
                    }
                    .font(.system(size: 12))
                    .foregroundStyle(Color.secondaryText)
                }
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
    }

    // MARK: Süre ve sayaçlar

    private func stats(since: Date) -> some View {
        section {
            HStack(alignment: .top, spacing: Metrics.cardPadding) {
                stat("Süre", TrafficFormat.duration(since: since, now: model.now))
                if let traffic = model.traffic {
                    stat("İndirilen", TrafficFormat.bytes(traffic.received))
                    stat("Yüklenen", TrafficFormat.bytes(traffic.sent))
                }
            }
        }
    }

    private func stat(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label)
                .font(.system(size: 12))
                .foregroundStyle(Color.secondaryText)
            Text(value)
                .font(.system(size: 13).monospacedDigit())
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    // MARK: Bölümler

    /// Kartın altına ince çizgiyle ayrılmış bölüm ekler.
    private func section<C: View>(@ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            RowDivider(inset: 0)
                .padding(.top, Metrics.cardPadding)
            VStack(alignment: .leading, spacing: 10) { content() }
                .padding(.top, Metrics.cardPadding)
        }
    }

    private func sentence(_ value: String) -> some View {
        Text(value)
            .font(.system(size: 13))
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func primary(_ title: String, action: @escaping () -> Void) -> some View {
        Button(title, action: action)
            .buttonStyle(.actionProminent)
    }

    private func secondary(_ title: String, action: @escaping () -> Void) -> some View {
        Button(title, action: action)
            .buttonStyle(.action)
    }

    // MARK: Durum açıklaması ve düğmeleri

    @ViewBuilder
    private var detailBlock: some View {
        // Zorla kapatma onayında yalnız onay cümlesi gösterilir.
        let confirmingForceClose = status.state == .disconnecting && status.closeStuck && model.pendingForceClose
        if let detail = text.detail, !confirmingForceClose {
            sentence(detail)
        }
        if case .failed(.certificateChanged(let old, let new)) = status.state {
            certificateBody(old: old, new: new)
        } else {
            detailActions
        }
    }

    @ViewBuilder
    private var detailActions: some View {
        if isHelperMissing {
            helperButtons(hide: { model.disconnect() })
        } else if model.entries.isEmpty {
            primary("Profil ekle") { actions.editProfile(nil) }
        } else if let entry {
            switch status.state {
            case .off where !entry.hasPassword:
                primary("Şifreyi ekle") { actions.editProfile(entry.id) }
            case .disconnecting where status.closeStuck:
                stuckActions
            case .dropped:
                HStack {
                    primary("Yeniden bağlan") { model.connect(entry.id) }
                    secondary("Gizle") { model.disconnect() }
                }
            case .failed(let failure):
                failureActions(failure, entry: entry)
            default:
                EmptyView()
            }
        }
    }

    /// Zorla kapatma rotaları geri almaz; bu yüzden ayrıca sorulur.
    @ViewBuilder
    private var stuckActions: some View {
        if model.pendingForceClose {
            sentence("Zorla kapatma rotaları ve DNS ayarlarını geri almaz; ağ bağlantınız bozulabilir. Yine de kapatılsın mı?")
            HStack {
                primary("Vazgeç") { model.pendingForceClose = false }
                secondary("Zorla kapat") { model.forceClose() }
            }
        } else {
            secondary("Zorla kapat…") { model.pendingForceClose = true }
        }
    }

    @ViewBuilder
    private func failureActions(_ failure: TunnelFailure, entry: ProfileEntry) -> some View {
        switch failure {
        case .wrongPassword:
            HStack {
                primary("Şifreyi güncelle") { actions.editProfile(entry.id) }
                secondary("Gizle") { model.disconnect() }
            }
        case .unreachable, .alreadyRunning, .other:
            HStack {
                primary("Yeniden dene") { model.connect(entry.id) }
                secondary("Gizle") { model.disconnect() }
            }
        case .helperMissing:
            helperButtons(hide: { model.disconnect() })
        case .otpRequired:
            secondary("Gizle") { model.disconnect() }
        case .certificateChanged:
            EmptyView()
        }
    }

    // MARK: Yardımcıya ulaşılamadı

    /// "Yeniden dene" her zaman; yardımcı kuruluysa ve istemci takılıysa "Sürümü onayla" da. Onay yalnız kullanıcı basınca
    /// ve sistem onayıyla yapılır; bu yüzden vurgulu değildir.
    @ViewBuilder
    private func helperButtons(hide: @escaping () -> Void) -> some View {
        if model.canRegisterVersion {
            if case .failed(let message) = model.registration { sentence(message) }
            let working = model.registration == .working
            ViewThatFits(in: .horizontal) {
                HStack {
                    primary("Yeniden dene") { model.retryHelper() }
                    secondary(working ? "Onaylanıyor…" : "Sürümü onayla") { model.registerVersion() }.disabled(working)
                    secondary("Gizle", action: hide)
                }
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        primary("Yeniden dene") { model.retryHelper() }
                        secondary(working ? "Onaylanıyor…" : "Sürümü onayla") { model.registerVersion() }.disabled(working)
                    }
                    secondary("Gizle", action: hide)
                }
            }
        } else {
            HStack {
                primary("Yeniden dene") { model.retryHelper() }
                secondary("Gizle", action: hide)
            }
        }
    }

    // MARK: Sertifika karşılaştırması

    /// Eski ve yeni parmak izi yan yana; güven yalnız onayla.
    private func certificateBody(old: [String], new: String?) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: Metrics.cardPadding) {
                fingerprintColumn(title: "Eski", value: old.first, extra: max(old.count - 1, 0), emptyText: "Kayıtlı yok")
                fingerprintColumn(title: "Yeni", value: new, extra: 0, emptyText: "Okunamadı")
            }
            if new != nil {
                if model.pendingTrust {
                    sentence("Parmak izini sunucu yöneticisiyle doğruladıysanız güvenin." + (old.isEmpty ? "" : " Eski parmak izi silinir."))
                    HStack {
                        primary("Vazgeç") { model.pendingTrust = false }
                        secondary("Yeni sertifikaya güven") { model.trustNewCertificate() }
                    }
                } else {
                    HStack {
                        secondary("Yeni sertifikaya güven…") { model.pendingTrust = true }
                        secondary("Gizle") { model.disconnect() }
                    }
                }
            } else {
                secondary("Gizle") { model.disconnect() }
            }
        }
    }

    private func fingerprintColumn(title: String, value: String?, extra: Int, emptyText: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Color.secondaryText)
            if let value {
                Text(FingerprintFormat.lines(value))
                    .font(.system(size: 12, design: .monospaced))
                    .fixedSize()
                    .textSelection(.enabled)
                    .accessibilityLabel("\(title) parmak izi")
                    .accessibilityValue(value)
                if extra > 0 {
                    Text("+\(extra) kayıt daha")
                        .font(.system(size: 12))
                        .foregroundStyle(Color.secondaryText)
                }
            } else {
                Text(emptyText)
                    .font(.system(size: 12))
                    .foregroundStyle(Color.secondaryText)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: Geçiş onayı ve işlem uyarısı

    private func switchBlock(target: ProfileEntry) -> some View {
        let current = entry?.profile.name ?? "Açık VPN"
        return VStack(alignment: .leading, spacing: 10) {
            sentence("\(current) açık. Onu kapatıp “\(target.profile.name)” açılsın mı?")
            HStack {
                secondary("Vazgeç") { model.cancelSwitch() }
                primary("Kapat ve aç") { model.confirmSwitch() }
            }
        }
    }

    private func noticeBlock(_ notice: CardNotice) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            sentence(notice.message)
            if notice.isHelperUnavailable {
                // Reddedilen bağlantı ile çalışmayan yardımcı dışarıdan ayırt edilemez: iki olasılık da söylenir.
                if model.canRegisterVersion { sentence(SSHPresentation.helperUnreachableDetail) }
                helperButtons(hide: { model.notice = nil })
            } else {
                secondary("Gizle") { model.notice = nil }
            }
        }
    }
}
