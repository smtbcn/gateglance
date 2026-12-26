import GateGlanceCore
import SwiftUI

/// Sol sütun (280 pt): "Ana sayfa", VPN profilleri, sunucular; altta sürüm, deneme kipi rozeti, ayarlar ve çıkış. Liste
/// taşarsa yalnız liste kayar, alt satır sabit kalır. Satırın kendisi sağda ayrıntıyı açar; anahtar bağımsızdır ve
/// ekranı değiştirmez: açma anahtarı yalnız burada durur.
struct PanelSidebar: View {
    @ObservedObject var navigator: PanelNavigator
    @ObservedObject var vpn: VPNModel
    @ObservedObject var ssh: SSHModel

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: Space.l) {
                    HomeListRow(navigator: navigator)
                    vpnSection
                    serverSection
                }
                .padding(Space.m)
            }
            RowDivider(inset: 0)
            footer
                .padding(.horizontal, Space.m)
                .padding(.vertical, Space.s)
        }
        .frame(width: Metrics.sidebarWidth)
    }

    // MARK: VPN

    private var vpnSection: some View {
        VStack(alignment: .leading, spacing: Space.xs) {
            SidebarHeader(title: "VPN", addLabel: "VPN profili ekle") { navigator.showProfileEditor(for: nil) }
            if vpn.entries.isEmpty {
                SidebarHint(text: "Henüz VPN profili yok.")
            }
            ForEach(vpn.entries) { entry in
                VPNListRow(navigator: navigator, vpn: vpn, entry: entry)
            }
        }
    }

    // MARK: Sunucular

    private var serverSection: some View {
        VStack(alignment: .leading, spacing: Space.xs) {
            SidebarHeader(title: "Sunucular", addLabel: "Sunucu ekle") { navigator.showServerEditor(for: nil) }
            if let message = ssh.sessionError {
                SidebarProblem(message: message, retry: nil)
            }
            if let message = ssh.loadError {
                SidebarProblem(message: message, retry: { ssh.retryLoad() })
            }
            if ssh.entries.isEmpty, ssh.loadError == nil, ssh.sessionError == nil {
                SidebarHint(text: "Henüz sunucu yok.")
            }
            ForEach(ssh.entries) { entry in
                ServerListRow(navigator: navigator, vpn: vpn, ssh: ssh, entry: entry)
            }
        }
    }

    // MARK: Alt satır

    private var footer: some View {
        HStack(spacing: Space.s) {
            Text("v\(AppInfo.version)")
                .font(.caption12)
                .foregroundStyle(Color.secondaryText)
                .lineLimit(1)
                .accessibilityLabel("GateGlance sürüm \(AppInfo.version)")
            if vpn.isSimulated || ssh.isSimulated { SimulatedBadge() }
            Spacer(minLength: Space.xs)
            IconButton(systemName: "gearshape", label: "Ayarlar", help: "Ayarlar (⌘,)") { navigator.showSettings() }
                .keyboardShortcut(",")
            IconButton(systemName: "power", label: "GateGlance'ten çık", help: "Çık (⌘Q)") { navigator.quit() }
                .keyboardShortcut("q")
        }
    }
}

/// Grup başlığı ve sağında "+" düğmesi.
private struct SidebarHeader: View {
    let title: String
    let addLabel: String
    let add: () -> Void

    var body: some View {
        HStack(spacing: Space.s) {
            Text(title)
                .font(.sectionTitle)
                .foregroundStyle(Color.secondaryText)
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: Space.s)
            IconButton(systemName: "plus", label: addLabel, help: addLabel, action: add)
        }
        .padding(.leading, Space.s + 2)
        .frame(minHeight: Metrics.minTarget)
    }
}

private struct SidebarHint: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.caption12)
            .foregroundStyle(Color.secondaryText)
            .padding(.horizontal, Space.s + 2)
            .padding(.vertical, Space.xs)
    }
}

/// Liste okunamadı ya da oturum hizmeti başlamadı.
private struct SidebarProblem: View {
    let message: String
    let retry: (() -> Void)?

    var body: some View {
        VStack(alignment: .leading, spacing: Space.s) {
            HStack(alignment: .firstTextBaseline, spacing: Space.s) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 12))
                    .foregroundStyle(Color.toneWarning)
                    .accessibilityHidden(true)
                Text(message)
                    .font(.caption12)
                    .foregroundStyle(Color.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let retry {
                Button("Yeniden dene", action: retry).buttonStyle(.secondaryAction)
            }
        }
        .padding(.horizontal, Space.s + 2)
        .padding(.vertical, Space.s)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
    }
}

/// "Ana sayfa" satırı: ev simgesi ve ad. Sunucu ve VPN satırlarından alçaktır; anahtarı yoktur.
private struct HomeListRow: View {
    @ObservedObject var navigator: PanelNavigator

    @State private var hovering = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let selected = navigator.highlightsHome
        let shape = RoundedRectangle(cornerRadius: Radius.m, style: .continuous)
        Button { navigator.select(.home) } label: {
            HStack(spacing: Space.s) {
                Image(systemName: "house")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(selected ? Color.textPrimary : Color.secondaryText)
                    .frame(width: 12)
                    .accessibilityHidden(true)
                Text("Ana sayfa")
                    .font(.rowTitle)
                Spacer(minLength: 0)
            }
            .padding(.leading, Space.s + 2)
            .frame(maxWidth: .infinity, minHeight: 36, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .keyboardFocusTone(cornerRadius: Radius.m)
        .background(shape.fill(selected ? Color.surface : (hovering ? Color.primary.opacity(0.06) : Color.clear)))
        .overlay(shape.strokeBorder(selected ? Color.controlBorder : Color.clear, lineWidth: 1))
        .onHover { hovering = $0 }
        .quickAnimation(reduceMotion, value: hovering)
        .accessibilityLabel("Ana sayfa")
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
    }
}

/// Satırın ortak kabuğu: solda seçilebilir bilgi alanı, sağda bağımsız anahtar. Seçili satırın zemini belirgindir.
struct SidebarRowShell<Info: View, Trailing: View>: View {
    let selected: Bool
    let name: String
    let status: String
    let select: () -> Void
    @ViewBuilder var info: Info
    @ViewBuilder var trailing: Trailing

    @State private var hovering = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Radius.m, style: .continuous)
        HStack(spacing: Space.xs) {
            Button(action: select) {
                info
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, Space.s)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .keyboardFocusTone(cornerRadius: Radius.m)
            .accessibilityLabel(name)
            .accessibilityValue(status)
            .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
            trailing
        }
        .padding(.leading, Space.s + 2)
        .padding(.trailing, Space.xxs)
        .frame(minHeight: 54)
        .background(shape.fill(selected ? Color.surface : (hovering ? Color.primary.opacity(0.06) : Color.clear)))
        .overlay(shape.strokeBorder(selected ? Color.controlBorder : Color.clear, lineWidth: 1))
        .onHover { hovering = $0 }
        .quickAnimation(reduceMotion, value: hovering)
        .accessibilityElement(children: .contain)
    }
}

// MARK: VPN satırı

/// VPN satırı: durum noktası, ad, tek satır durum ve anahtar.
struct VPNListRow: View {
    @ObservedObject var navigator: PanelNavigator
    @ObservedObject var vpn: VPNModel
    let entry: ProfileEntry

    private var state: TunnelState { vpn.state(for: entry.id) }
    private var line: VPNLine { VPNLine(vpn: vpn, entry: entry) }

    private var isOn: Bool { state == .connecting || state.isOn }

    private var switchDisabled: Bool {
        vpn.status.state == .disconnecting || vpn.displayStatus.state == .external
    }

    var body: some View {
        let line = line
        SidebarRowShell(
            selected: navigator.highlightedVPN == entry.id, name: entry.profile.name, status: line.text,
            select: { navigator.select(.vpn(entry.id)) }
        ) {
            HStack(alignment: .center, spacing: Space.s) {
                StatusDot(tone: line.tone, size: 9).frame(width: 12)
                VStack(alignment: .leading, spacing: 2) {
                    Text(entry.profile.name)
                        .font(.rowTitle)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Text(line.text)
                        .font(.caption12)
                        .foregroundStyle(line.tone == .good ? Color.toneGood : Color.secondaryText)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            }
        } trailing: {
            PowerSwitch(
                label: "\(entry.profile.name) bağlantısı", isOn: isOn,
                isBusy: state == .connecting || state == .disconnecting, size: .regular
            ) { on in
                // Ekran değişmez; işlem hemen yapılır.
                vpn.setOn(on, for: entry.id)
            }
            .disabled(switchDisabled)
            // Denetim için yalnız kartın gösterdiği profilin anahtarı kaydedilir (tek tık ölçümü bunu tıklar).
            .automationFrame(entry.id == vpn.cardEntry?.id ? AutomationFrames.vpnSwitch : "vpn-anahtari-\(entry.id.uuidString)",
                             value: isOn ? "açık" : "kapalı")
        }
    }
}

/// VPN satırının tek satır durumu ve rengi. Yalnız ilgili profile yazılır: etkin tünel hangi profildeyse onun durumu
/// gelir (`displayStatus` ve onun profileID'si), diğerleri "Bağlı değil" der.
@MainActor
struct VPNLine {
    let vpn: VPNModel
    let entry: ProfileEntry

    var text: String { value.text }
    var tone: StatusTone { value.tone }

    private var value: (text: String, tone: StatusTone) {
        if vpn.pendingSwitch == entry.id { return ("Geçiş onayı bekliyor", .warning) }
        let shown = vpn.displayStatus
        switch vpn.state(for: entry.id) {
        case .off:
            return entry.hasPassword ? ("Bağlı değil", .neutral) : ("Şifre kayıtlı değil", .neutral)
        case .connecting:
            return ("Bağlanıyor…", .progress)
        case .on:
            return vpn.noResponse ? ("Bağlı, yanıt yok", .warning) : ("Bağlı", .good)
        case .disconnecting:
            return shown.closeStuck ? ("Kapanmıyor", .warning) : ("Kapanıyor…", .progress)
        case .dropped:
            return ("Koptu", .danger)
        case .failed(let failure):
            return (failure.cardText.title, .danger)
        case .external:
            return ("Bağlı değil", .neutral)
        }
    }
}

// MARK: Sunucu satırı

/// Sunucu satırı: durum noktası, kısa ad, altında durum metni ve erişim anahtarı. Sağ tık menüsü bütün eylemleri taşır.
struct ServerListRow: View {
    @ObservedObject var navigator: PanelNavigator
    @ObservedObject var vpn: VPNModel
    @ObservedObject var ssh: SSHModel
    let entry: SSHServerEntry

    private var info: ServerLine { ServerLine(entry: entry, ssh: ssh, vpn: vpn) }

    var body: some View {
        let info = info
        let server = entry.server
        SidebarRowShell(
            selected: navigator.highlightedServer == entry.id, name: server.alias, status: info.accessibilityStatus,
            select: { navigator.select(.server(entry.id)) }
        ) {
            HStack(alignment: .top, spacing: Space.s) {
                StatusDot(tone: info.dotTone, size: 9).frame(width: 12).padding(.top, 4)
                VStack(alignment: .leading, spacing: 2) {
                    Text(server.alias)
                        .font(.rowTitle)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    if let detail = info.detail { ServerLineText(detail: detail) }
                }
            }
        } trailing: {
            PowerSwitch(label: "\(server.alias) erişimi", isOn: server.accessEnabled, size: .regular) {
                ssh.setAccess(entry.id, enabled: $0)
            }
            .disabled(info.isBusy)
            .help(server.accessEnabled ? "Terminalden erişimi kapat" : "Terminalden erişimi aç")
        }
        .help(ssh.rowNotices[entry.id] ?? info.status.help ?? "")
        .contextMenu { ServerActionsMenu(navigator: navigator, ssh: ssh, entry: entry) }
    }
}

/// Sunucu eylemleri: sağ tık menüsünün maddeleri (Düzenle, Bağlantıyı dene, Kip, Sil).
struct ServerActionsMenu: View {
    @ObservedObject var navigator: PanelNavigator
    @ObservedObject var ssh: SSHModel
    let entry: SSHServerEntry

    var body: some View {
        Button("Düzenle…") { navigator.showServerEditor(for: entry.id) }
        Button("Bağlantıyı dene") { ssh.tryConnection(entry.id) }
        Divider()
        Picker("Kip", selection: Binding(
            get: { entry.server.mode },
            set: { ssh.setMode(entry.id, to: $0) }
        )) {
            ForEach(SSHMode.allCases, id: \.self) { mode in
                Text(SSHPresentation.modeLabel(mode)).tag(mode)
            }
        }
        .pickerStyle(.inline)
        Divider()
        Button("Sil…", role: .destructive) { navigator.askDeleteServer(entry.id) }
    }
}
