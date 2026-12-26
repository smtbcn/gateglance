import GateGlanceCore
import SwiftUI

/// Panelin üstündeki durum kartı. Zemin duruma göre dolu renktir (bağlı yeşil, bağlanıyor mavi, kapalı lacivert-gri,
/// hata kırmızı, dışarıdan açık kehribar); durum bir bakışta, uzaktan okunur. Solda 48 pt simge, ortada büyük başlık ve
/// profil adı + "Düzenle", sağda büyük güç anahtarı. Bağlıyken süre ve sayaçlar, sorun varsa tek cümle ve düğmeler.
struct StatusCard: View {
    @ObservedObject var model: VPNModel
    var actions: PanelActions

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var entry: ProfileEntry? { model.cardEntry }
    /// Gösterilen durum: yoldaki istek de sayılır (tek tıkta hemen "Bağlanıyor…").
    private var status: TunnelStatus { model.displayStatus }
    private var text: CardText { model.cardText }
    private var colors: CardColors { tone.card }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            if case .on(let since) = status.state { stats(since: since) }
            if let warning = model.alongsideWarning { CardAlertRow(text: warning).padding(.top, Space.m) }
            if text.detail != nil { section { detailBlock } }
            if let pending = model.pendingSwitch, let target = model.entry(pending) { section { switchBlock(target: target) } }
            // Yardımcıya ulaşılamadı hem durumda hem uyarıda gelirse kart yalnız bir kez anlatır.
            if let notice = model.notice, !(notice.isHelperUnavailable && isHelperMissing) { section { noticeBlock(notice) } }
        }
        .padding(Space.l)
        .frame(maxWidth: .infinity, alignment: .leading)
        .foregroundStyle(colors.text)
        .tint(colors.text)
        .background {
            // Yalnız renk canlandırılır; kartın boyu canlandırılmaz (panel penceresi boyunu anında alır).
            RoundedRectangle(cornerRadius: Radius.xl, style: .continuous)
                .animation(reduceMotion ? nil : Motion.stateChange) { $0.foregroundStyle(colors.fill) }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Durum")
    }

    // MARK: Ton

    private var tone: StatusTone {
        switch status.state {
        case .off: return .neutral
        case .connecting: return .progress
        case .disconnecting: return status.closeStuck ? .warning : .progress
        case .on: return model.noResponse ? .warning : .good
        case .dropped, .failed: return .danger
        case .external: return .warning
        }
    }

    private var symbol: String {
        if status.state.isOn, model.noResponse { return "exclamationmark.shield.fill" }
        if status.state == .disconnecting, status.closeStuck { return "exclamationmark.shield.fill" }
        if status.state == .off { return "shield.slash.fill" }
        return status.state.symbolName
    }

    private var isBusy: Bool {
        (status.state == .connecting || status.state == .disconnecting) && !status.closeStuck
    }

    private var isHelperMissing: Bool {
        if case .failed(.helperMissing) = status.state { return true }
        return false
    }

    /// Kapanırken anahtar hemen kapalı görünür (tık işlendi); başlık "Kapanıyor…" der.
    private var isOn: Bool {
        switch status.state {
        case .connecting, .on: return true
        default: return false
        }
    }

    private var switchDisabled: Bool {
        guard let entry else { return true }
        if model.status.state == .disconnecting { return true }
        return !entry.hasPassword && status.state == .off
    }

    // MARK: Üst satır

    private var header: some View {
        HStack(alignment: .center, spacing: Space.m) {
            statusIcon
            VStack(alignment: .leading, spacing: 3) {
                Text(text.title)
                    .font(.statusTitle)
                    .lineLimit(2)
                    .minimumScaleFactor(0.8)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                subtitle
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if let entry, status.state != .external {
                PowerSwitch(
                    label: "\(entry.profile.name) bağlantısı", isOn: isOn, size: .large, style: .onCard(colors)
                ) { model.setOn($0, for: entry.id) }
                .disabled(switchDisabled)
                .automationFrame(AutomationFrames.cardSwitch, value: isOn ? "açık" : "kapalı")
                // Büyük tıklama alanı kart kenar boşluğuna taşar; görünen iz içerikle hizalı kalır.
                .padding(.trailing, -8)
                .padding(.vertical, -10)
            }
        }
    }

    private var statusIcon: some View {
        ZStack {
            Circle().fill(colors.text.opacity(0.16))
            Image(systemName: symbol)
                .font(.system(size: 22, weight: .semibold))
                .contentTransition(.symbolEffect(.replace))
                .animation(reduceMotion ? nil : Motion.stateChange, value: symbol)
            if isBusy {
                BusyRing(color: colors.text, lineWidth: 2.5)
                    .padding(-1)
            }
        }
        .frame(width: Metrics.statusIcon, height: Metrics.statusIcon)
        .accessibilityHidden(true)
    }

    @ViewBuilder
    private var subtitle: some View {
        if status.state == .external {
            Text("GateGlance dışında")
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(colors.secondary)
        } else if let entry {
            HStack(spacing: Space.s) {
                Text(entry.profile.name)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(colors.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Button { actions.editProfile(entry.id) } label: {
                    Label("Düzenle", systemImage: "pencil")
                }
                .buttonStyle(CardChipStyle(colors: colors))
                .fixedSize()
                .layoutPriority(1)
                .help("Profili düzenle")
                .accessibilityLabel("\(entry.profile.name) profilini düzenle")
            }
        }
    }

    // MARK: Süre ve sayaçlar

    private func stats(since: Date) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            divider.padding(.top, Space.m)
            HStack(alignment: .top, spacing: Space.m) {
                TimelineView(.periodic(from: since, by: 1)) { context in
                    stat(symbol: "clock", label: "Süre", value: Self.clock(since: since, now: max(context.date, model.now)))
                }
                if let traffic = model.traffic {
                    stat(symbol: "arrow.down", label: "İndirilen", value: TrafficFormat.bytes(traffic.received))
                    stat(symbol: "arrow.up", label: "Yüklenen", value: TrafficFormat.bytes(traffic.sent))
                }
            }
            .padding(.top, Space.m)
        }
    }

    /// Canlı süre: bir saatten kısa ise "dd:ss", uzun ise "s:dd:ss".
    static func clock(since: Date, now: Date) -> String {
        let total = max(0, Int(now.timeIntervalSince(since)))
        let hours = total / 3600, minutes = (total % 3600) / 60, seconds = total % 60
        return hours > 0
            ? String(format: "%d:%02d:%02d", hours, minutes, seconds)
            : String(format: "%02d:%02d", minutes, seconds)
    }

    private func stat(symbol: String, label: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 3) {
                Image(systemName: symbol)
                    .font(.system(size: 10, weight: .bold))
                    .accessibilityHidden(true)
                Text(label)
                    .font(.caption11)
            }
            .foregroundStyle(colors.secondary)
            Text(value)
                .font(.statValue)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
        .accessibilityValue(value)
    }

    // MARK: Bölümler

    private var divider: some View {
        Rectangle()
            .fill(colors.text.opacity(0.22))
            .frame(height: 1)
            .accessibilityHidden(true)
    }

    /// Kartın altına ince çizgiyle ayrılmış bölüm ekler.
    private func section<C: View>(@ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            divider.padding(.top, Space.m)
            VStack(alignment: .leading, spacing: 10) { content() }
                .padding(.top, Space.m)
        }
    }

    private func sentence(_ value: String) -> some View {
        Text(value)
            .font(.body13)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// Kartta tek belirgin düğme: yazı rengi zemin, kart renginde yazı.
    private func primary(_ title: String, action: @escaping () -> Void) -> some View {
        Button(title, action: action)
            .buttonStyle(OnCardButtonStyle(colors: colors, prominent: true))
    }

    private func secondary(_ title: String, action: @escaping () -> Void) -> some View {
        Button(title, action: action)
            .buttonStyle(OnCardButtonStyle(colors: colors, prominent: false))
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
            primary("VPN ekle") { actions.editProfile(nil) }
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

    /// Zorla kapatma rotaları geri almaz; bu yüzden ayrıca sorulur. Onayda vurgulu düğme güvenli seçenektir.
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

    /// Eski ve yeni parmak izi yan yana; güven yalnız onayla. Onayda vurgulu düğme "Vazgeç"tir.
    private func certificateBody(old: [String], new: String?) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: Space.m) {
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
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(colors.secondary)
            if let value {
                Text(FingerprintFormat.lines(value))
                    .font(.system(size: 12, design: .monospaced))
                    .fixedSize()
                    .textSelection(.enabled)
                    .accessibilityLabel("\(title) parmak izi")
                    .accessibilityValue(value)
                if extra > 0 {
                    Text("+\(extra) kayıt daha")
                        .font(.caption12)
                        .foregroundStyle(colors.secondary)
                }
            } else {
                Text(emptyText)
                    .font(.caption12)
                    .foregroundStyle(colors.secondary)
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

/// Dolu renkli kartın içindeki kehribar uyarı satırı (ör. kendi tünel açıkken dış VPN de açık). Yazı koyu, ≥4,5:1.
struct CardAlertRow: View {
    let text: String

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: Space.s) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 12, weight: .semibold))
                .accessibilityHidden(true)
            Text(text)
                .font(.system(size: 12, weight: .medium))
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .foregroundStyle(CardColors.warning.text)
        .padding(.horizontal, Space.m - 2)
        .padding(.vertical, Space.s)
        .background(RoundedRectangle(cornerRadius: Radius.m, style: .continuous).fill(CardColors.warning.fill))
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Uyarı. \(text)")
    }
}

/// Kart üstündeki küçük yazılı düğme ("Düzenle"): yarı saydam kapsül, kart yazı renginde.
struct CardChipStyle: ButtonStyle {
    let colors: CardColors

    func makeBody(configuration: Configuration) -> some View {
        CardChipBody(configuration: configuration, colors: colors)
    }

    private struct CardChipBody: View {
        let configuration: ButtonStyleConfiguration
        let colors: CardColors
        @State private var hovering = false
        @Environment(\.accessibilityReduceMotion) private var reduceMotion

        var body: some View {
            configuration.label
                .font(.system(size: 12, weight: .semibold))
                .labelStyle(.titleAndIcon)
                .foregroundStyle(colors.text)
                .padding(.horizontal, 8)
                .frame(height: 22)
                .background(Capsule().fill(colors.text.opacity(configuration.isPressed ? 0.3 : (hovering ? 0.24 : 0.16))))
                .contentShape(Capsule())
                .scaleEffect(configuration.isPressed && !reduceMotion ? 0.97 : 1)
                .onHover { hovering = $0 }
                .animation(reduceMotion ? nil : Motion.press, value: hovering)
                .keyboardFocusTone(cornerRadius: 11, tone: colors.focusTone)
        }
    }
}
