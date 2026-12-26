import GateGlanceCore
import SwiftUI

/// Sunucu ayrıntısı: ad, kip rozeti, durum; `ssh ad` kopyalama; "Bağlantıyı dene" ve sonucu; kip seçimi; erişim anahtarı;
/// "Düzenle" ve "Sil…". Adres ve kullanıcı gösterilmez; ad değişikliği "Düzenle"dedir.
struct ServerDetailView: View {
    @ObservedObject var navigator: PanelNavigator
    @ObservedObject var vpn: VPNModel
    @ObservedObject var ssh: SSHModel
    let id: UUID

    var body: some View {
        ScrollView {
            if let entry = ssh.entry(id) {
                content(entry)
                    .padding(Space.xl)
            }
        }
    }

    private func content(_ entry: SSHServerEntry) -> some View {
        let info = ServerLine(entry: entry, ssh: ssh, vpn: vpn)
        let server = entry.server
        return VStack(alignment: .leading, spacing: Space.l) {
            // Ad, kip ve durum.
            VStack(alignment: .leading, spacing: Space.m) {
                HStack(spacing: Space.s) {
                    StatusDot(tone: info.dotTone, size: 11).frame(width: 14)
                    Text(server.alias)
                        .font(.windowTitle)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Badge(text: SSHPresentation.modeLabel(server.mode), tone: server.mode == .passwordless ? .good : .neutral)
                    Spacer(minLength: 0)
                }
                // Şifreli sunucunun açıklaması aşağıda ayrıca yazılır; aynı cümle iki kez çıkmasın.
                if let detail = info.detail, detail.text != ServerLine.promptSentence { ServerLineText(detail: detail) }
                HStack(spacing: Space.s) {
                    CopyChip(text: "ssh \(server.alias)", accessibilityName: "ssh \(server.alias) komutunu kopyala")
                    Text("Terminalde bu komutla girilir.")
                        .font(.caption12)
                        .foregroundStyle(Color.secondaryText)
                }
                if server.mode == .prompt {
                    Text(ServerLine.promptSentence)
                        .font(.body13)
                        .foregroundStyle(Color.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if ssh.rowNotices[entry.id] == nil, let help = info.status.help {
                    Text(help)
                        .font(.caption12)
                        .foregroundStyle(Color.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(Space.m)
            .frame(maxWidth: .infinity, alignment: .leading)
            .groupSurface()
            .accessibilityElement(children: .contain)

            // Bağlantıyı dene.
            tryBlock(entry)

            // Kip ve erişim.
            GroupCard {
                VStack(alignment: .leading, spacing: Space.s) {
                    Text("Giriş kipi").font(.rowTitle)
                    Picker("Kip", selection: Binding(
                        get: { server.mode },
                        set: { ssh.setMode(entry.id, to: $0) }
                    )) {
                        Text(SSHPresentation.modeLabel(.passwordless)).tag(SSHMode.passwordless)
                        Text(SSHPresentation.modeLabel(.prompt)).tag(SSHMode.prompt)
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .disabled(info.isBusy)
                    .accessibilityLabel("Giriş kipi")
                    if server.mode == .passwordless {
                        Text(SSHPresentation.modeSentence(server.mode))
                            .font(.caption12)
                            .foregroundStyle(Color.secondaryText)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(Space.m)
                .frame(maxWidth: .infinity, alignment: .leading)
                RowDivider()
                HStack(spacing: Space.s) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Terminalden erişim").font(.rowTitle)
                        Text(server.accessEnabled ? "Açık" : "Kapalı: ssh hemen hata verir.")
                            .font(.caption12)
                            .foregroundStyle(Color.secondaryText)
                    }
                    Spacer(minLength: Space.s)
                    PowerSwitch(label: "\(server.alias) erişimi", isOn: server.accessEnabled, size: .regular) {
                        ssh.setAccess(entry.id, enabled: $0)
                    }
                    .disabled(info.isBusy)
                    .padding(.trailing, -6)
                    .help(server.accessEnabled ? "Terminalden erişimi kapat" : "Terminalden erişimi aç")
                }
                .padding(.horizontal, Space.m)
                .padding(.vertical, Space.s)
                .frame(minHeight: Metrics.rowHeight)
            }

            HStack(spacing: Space.s) {
                SecondaryButton(title: "Düzenle", systemImage: "pencil", size: .regular) {
                    navigator.showServerEditor(for: entry.id)
                }
                .help("Sunucuyu düzenle")
                Button("Sil…") { navigator.askDeleteServer(entry.id) }
                    .buttonStyle(GhostButtonStyle(color: .toneDanger))
                    .disabled(info.isBusy)
                    .accessibilityLabel("\(server.alias) sunucusunu sil")
                Spacer(minLength: 0)
            }
        }
    }

    @ViewBuilder
    private func tryBlock(_ entry: SSHServerEntry) -> some View {
        let trying = ssh.trying.contains(entry.id)
        HStack(alignment: .center, spacing: Space.m) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Bağlantıyı dene").font(.rowTitle)
                tryResult(entry.id, trying: trying)
            }
            Spacer(minLength: Space.s)
            SecondaryButton(title: trying ? "Deneniyor…" : "Dene", size: .regular) { ssh.tryConnection(entry.id) }
                .disabled(trying)
                .accessibilityLabel("Bağlantıyı dene")
        }
        .padding(Space.m)
        .frame(maxWidth: .infinity, alignment: .leading)
        .groupSurface()
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder
    private func tryResult(_ id: UUID, trying: Bool) -> some View {
        if trying {
            Text("Deneniyor…").font(.caption12).foregroundStyle(Color.secondaryText)
        } else if let result = ssh.tryResults[id] {
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Image(systemName: result.isSuccess ? "checkmark.circle.fill" : "xmark.octagon.fill")
                    .font(.system(size: 11))
                    .foregroundStyle(result.isSuccess ? Color.toneGood : Color.toneDanger)
                    .accessibilityHidden(true)
                Text(result.text)
                    .font(.caption12)
                    .foregroundStyle(Color.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
        } else {
            Text("Sunucuya ulaşılıp ulaşılamadığı denenir; sunucuda komut çalıştırılmaz.")
                .font(.caption12)
                .foregroundStyle(Color.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
