import GateGlanceCore
import SwiftUI

/// "Sunucuları içe aktar": ssh ayarındaki sunucuları işaretle, "Ekle". Sonuç adımı aynı pencerededir.
struct ServerImportView: View {
    @ObservedObject var model: SSHImportModel
    @ObservedObject var ssh: SSHModel
    /// Liste bu yükseklikten uzunsa kayar; düğmeler altta sabit kalır. nil: sınırsız (anlık görüntü).
    var maxListHeight: CGFloat? = 340

    var body: some View {
        VStack(spacing: 0) {
            switch model.step {
            case .loading:
                Text("~/.ssh/config okunuyor…")
                    .font(.system(size: 13))
                    .foregroundStyle(Color.secondaryText)
                    .frame(maxWidth: .infinity, minHeight: 160)
            case .list:
                list
                footer
            case .result:
                ServerResultView(
                    ssh: ssh, ids: model.addedIDs, failures: model.failures, back: { model.backToList() }, done: { model.close() }
                )
            }
        }
        .textFieldStyle(.plain)
        .frame(width: 480)
        .task { if model.step == .loading { await model.load() } }
    }

    // MARK: Liste

    private var list: some View {
        VStack(alignment: .leading, spacing: Metrics.sectionSpacing + 4) {
            if let problem = model.problem {
                NoticeBox(kind: .info, text: problem)
            } else {
                modeGroup
                if let maxListHeight {
                    ScrollView { rows }.frame(maxHeight: maxListHeight)
                } else {
                    rows
                }
            }
        }
        .padding(.horizontal, 20)
        .padding(.top, 20)
        .padding(.bottom, 16)
    }

    private var modeGroup: some View {
        VStack(alignment: .leading, spacing: 6) {
            Picker("Kip", selection: $model.mode) {
                Text(SSHPresentation.modeLabel(.passwordless)).tag(SSHMode.passwordless)
                Text(SSHPresentation.modeLabel(.prompt)).tag(SSHMode.prompt)
            }
            .labelsHidden()
            .pickerStyle(.segmented)
            .accessibilityLabel("Giriş kipi")
            Text(model.mode == .passwordless
                 ? "Bu Mac'teki her program, yapay zekâ araçları dahil, sormadan girebilir; sunucudaki kullanıcının yetkisi neyse onu yapar."
                 : "Terminal her girişte şifreyi sorar; GateGlance şifre vermez.")
                .font(.system(size: 12))
                .foregroundStyle(Color.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var rows: some View {
        GroupCard {
            ForEach(Array(model.rows.enumerated()), id: \.element.id) { index, row in
                if index > 0 { RowDivider() }
                ImportRowView(model: model, row: row)
            }
        }
    }

    private var footer: some View {
        VStack(spacing: 0) {
            RowDivider(inset: 0)
            HStack {
                Spacer()
                SecondaryButton(title: "Vazgeç") { model.close() }.keyboardShortcut(.cancelAction)
                PrimaryButton(title: model.adding ? "Ekleniyor…" : "Ekle (\(model.selectedCount))") { model.addSelected() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(model.selectedCount == 0 || model.adding)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
        }
    }
}

private struct ImportRowView: View {
    @ObservedObject var model: SSHImportModel
    let row: SSHImportModel.Row

    private var selectable: Bool { row.availability == .selectable }

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Toggle("", isOn: Binding(get: { row.selected }, set: { model.setSelected(row.id, $0) }))
                .toggleStyle(.checkbox)
                .labelsHidden()
                .disabled(!selectable)
                .padding(.top, 2)
                .accessibilityLabel("\(row.candidate.name) içe aktar")
            VStack(alignment: .leading, spacing: 6) {
                header
                if row.selected { details }
            }
        }
        .padding(.horizontal, Metrics.cardPadding)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .opacity(selectable || row.availability == .added ? 1 : 0.55)
        .accessibilityElement(children: .contain)
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 1) {
            HStack(spacing: 6) {
                Text(row.candidate.name).font(.system(size: 13, weight: .medium)).lineLimit(1).truncationMode(.middle)
                if row.availability == .added {
                    Label("eklendi", systemImage: "checkmark").font(.system(size: 11)).foregroundStyle(Color.secondaryText)
                }
            }
            if !row.candidate.host.isEmpty {
                Text(row.candidate.target).font(.system(size: 12)).foregroundStyle(Color.secondaryText).lineLimit(1).truncationMode(.middle)
            }
            if case .unsupported(let reason) = row.availability {
                Text(reason).font(.system(size: 12)).foregroundStyle(Color.secondaryText).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    @ViewBuilder
    private var details: some View {
        HStack(spacing: 8) {
            Text("Kısa ad").font(.system(size: 12)).foregroundStyle(Color.secondaryText)
            TextField("", text: Binding(get: { row.alias }, set: { value in model.setAlias(row.id, value) }), prompt: Text("gg-ad"))
                .font(.system(size: 13))
                .inputBox()
                .accessibilityLabel("\(row.candidate.name) için kısa ad")
        }
        keyState
        credentials
        if let error = row.error {
            Label { Text(error).fixedSize(horizontal: false, vertical: true) } icon: {
                Image(systemName: "exclamationmark.circle.fill").foregroundStyle(.red)
            }
            .font(.system(size: 12))
            .accessibilityLabel("Hata: \(error)")
        }
    }

    @ViewBuilder
    private var keyState: some View {
        switch row.key {
        case .notChecked:
            EmptyView()
        case .scanning:
            note("Parmak izi alınıyor…", symbol: "ellipsis.circle", tint: Color.secondaryText)
        case .verified:
            note("Bugün kullandığın sunucu, anahtarı aynı.", symbol: "checkmark.circle.fill", tint: StatusTone.good.icon)
        case .approved:
            note("Parmak izi onaylandı.", symbol: "checkmark.circle.fill", tint: StatusTone.good.icon)
        case .needsApproval(let keys):
            VStack(alignment: .leading, spacing: 6) {
                note("Bu sunucu known_hosts'unuzda yok. Parmak izini sunucu yöneticisiyle karşılaştırın.", symbol: "questionmark.circle.fill", tint: StatusTone.warning.icon)
                if let key = SSHPaste.primary(keys) {
                    Text(key.fingerprint)
                        .font(.system(size: 11, design: .monospaced))
                        .textSelection(.enabled)
                        .fixedSize()
                }
                Button("Parmak izini onayla") { model.approve(row.id) }.buttonStyle(.action)
            }
        case .mismatch:
            NoticeBox(kind: .error, text: "Sunucunun anahtarı known_hosts'takinden farklı. Sunucu değişmiş ya da biri araya girmiş olabilir; kaydedilemez.")
        case .revoked:
            NoticeBox(kind: .error, text: "Bu anahtar known_hosts'ta iptal edilmiş (@revoked); kaydedilemez.")
        case .failed(let message):
            VStack(alignment: .leading, spacing: 6) {
                note(message, symbol: "exclamationmark.circle.fill", tint: .red)
                Button("Yeniden dene") { model.retryScan(row.id) }.buttonStyle(.action)
            }
        }
    }

    @ViewBuilder
    private var credentials: some View {
        if model.mode == .passwordless {
            if row.needsPassword(mode: model.mode) {
                SecureField("", text: Binding(get: { row.password }, set: { model.setPassword(row.id, $0) }), prompt: Text("Şifre"))
                    .font(.system(size: 13))
                    .inputBox()
                    .accessibilityLabel("\(row.candidate.name) şifresi")
            } else if let path = row.candidate.identityFile {
                Text("Anahtar: \((path as NSString).lastPathComponent)").font(.system(size: 12)).foregroundStyle(Color.secondaryText)
                if row.needsPassphrase {
                    SecureField("", text: Binding(get: { row.passphrase }, set: { model.setPassphrase(row.id, $0) }), prompt: Text("Anahtar parolası"))
                        .font(.system(size: 13))
                        .inputBox()
                        .accessibilityLabel("\(row.candidate.name) anahtar parolası")
                }
            }
        }
    }

    private func note(_ text: String, symbol: String, tint: Color) -> some View {
        HStack(alignment: .top, spacing: 6) {
            Image(systemName: symbol).font(.system(size: 12)).foregroundStyle(tint).accessibilityHidden(true)
            Text(text).font(.system(size: 12)).foregroundStyle(Color.secondaryText).fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }
}

private extension View {
    /// Satır içi giriş alanı: çerçeveli kutu (kendi satırındaki etiketsiz alanlar yazı gibi görünmesin).
    func inputBox() -> some View {
        padding(.horizontal, 8)
            .frame(minHeight: 28)
            .background(RoundedRectangle(cornerRadius: Radius.s, style: .continuous).fill(Color.canvas))
            .overlay(RoundedRectangle(cornerRadius: Radius.s, style: .continuous).strokeBorder(Color.controlBorder, lineWidth: 1))
    }
}
