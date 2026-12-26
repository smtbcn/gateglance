import GateGlanceCore
import SwiftUI

/// Ekleme bittikten sonra aynı ekranda sonuç adımı: kaydedilenler, "Bağlantıyı dene" sonucu (tek satır) ve terminal
/// bağlantısı. Ana düğme sırayla: Yeniden dene (deneme başarısızsa), Kur (terminal bağlantısı kurulu değilse), Bitti.
struct ServerResultView: View {
    @ObservedObject var ssh: SSHModel
    let ids: [UUID]
    var failures: [(name: String, reason: String)] = []
    var back: (() -> Void)?
    var done: () -> Void

    private var names: [UUID: String] { Dictionary(ssh.entries.map { ($0.id, $0.server.alias) }, uniquingKeysWith: { first, _ in first }) }
    private var anyFailed: Bool { ids.contains { ssh.tryResults[$0]?.isSuccess == false } }
    private var anyTrying: Bool { ids.contains { ssh.trying.contains($0) } }
    private var connectorMissing: Bool {
        switch ssh.connector {
        case .notInstalled?, .damaged?, .notAtStart?: return true
        default: return false
        }
    }
    private var firstAlias: String { names[ids.first ?? UUID()] ?? "ad" }

    /// Adım başlığı: Kaydet → Dene → Terminale bağla. Şimdiki adım ilk bitmemiş olandır.
    private var stepIndex: Int {
        if anyTrying || ids.contains(where: { ssh.tryResults[$0] == nil }) { return 1 }
        if anyFailed { return 1 }
        return connectorMissing || ssh.connector == nil ? 2 : 3
    }

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
            VStack(alignment: .leading, spacing: Space.l) {
                StepHeader(titles: ["Kaydet", "Dene", "Terminale bağla"], current: min(stepIndex, 2), failed: anyFailed && !anyTrying && stepIndex == 1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                PanelGroup(title: ids.count == 1 ? "Eklendi" : "\(ids.count) sunucu eklendi") {
                    ForEach(Array(ids.enumerated()), id: \.element) { index, id in
                        if index > 0 { RowDivider() }
                        resultRow(id)
                    }
                    ForEach(Array(failures.enumerated()), id: \.offset) { _, failure in
                        RowDivider()
                        ResultRow(title: failure.name, detail: failure.reason, outcome: .failure)
                    }
                }
                // Deneme başarısızsa terminal adımı sonraya kalır; kutu gizlenir.
                if !(anyFailed && !anyTrying) { connectorGroup }
            }
            .padding(.horizontal, 20)
            .padding(.top, 20)
            .padding(.bottom, 16)
            .frame(maxWidth: .infinity, alignment: .leading)
            }
            RowDivider(inset: 0)
            buttons
        }
    }

    private func resultRow(_ id: UUID) -> some View {
        let name = names[id] ?? ""
        if ssh.trying.contains(id) { return ResultRow(title: name, detail: "Deneniyor…", outcome: .running) }
        guard let result = ssh.tryResults[id] else { return ResultRow(title: name, detail: "Sırada", outcome: .pending) }
        return ResultRow(title: name, detail: result.text, outcome: result.isSuccess ? .success : .failure)
    }

    // MARK: Terminal bağlantısı

    @ViewBuilder
    private var connectorGroup: some View {
        PanelGroup(title: "Terminal") {
            switch ssh.connector {
            case .installed?:
                ResultRow(title: "Terminalde hazır", detail: SSHPresentation.exampleCommand(alias: firstAlias), outcome: .success)
            case .notInstalled?:
                ResultRow(
                    title: "Terminale bağlanmak için bir adım var",
                    detail: "Terminalde “\(SSHPresentation.exampleCommand(alias: firstAlias))” çalışsın diye ~/.ssh/config başına birkaç satır eklenir, yedek alınır.",
                    outcome: .pending
                )
            case nil:
                ResultRow(title: "Denetleniyor…", outcome: .running)
            default:
                ResultRow(title: SSHPresentation.connectorText(ssh.connector).title, detail: SSHPresentation.connectorText(ssh.connector).detail, outcome: .warning)
            }
            if let error = ssh.connectorError {
                RowDivider()
                ResultRow(title: "Kurulamadı", detail: error, outcome: .failure)
            }
        }
    }

    // MARK: Düğmeler

    private var firstFailedID: UUID? { ids.first { ssh.tryResults[$0]?.isSuccess == false } }

    /// Her adımda tek ana düğme: deneme başarısızsa "Bilgileri düzelt" (kayıtlı sunucunun formu dolu açılır; panel formu
    /// yenisiyle değiştirir, ardından gelen `done` eski formun çağrısı olduğundan yeni ekranı kapatmaz),
    /// terminal bağlantısı yoksa "Kur", yoksa "Bitti".
    private var buttons: some View {
        HStack(spacing: Space.s) {
            if let back, !failures.isEmpty {
                SecondaryButton(title: "Geri dön", action: back)
            }
            Spacer()
            if anyFailed && !anyTrying {
                SecondaryButton(title: "Yeniden dene") { ids.forEach { ssh.tryConnection($0) } }
                MainButton(title: "Bilgileri düzelt") {
                    if let id = firstFailedID { ssh.openEditor(id) }
                    done()
                }
                .keyboardShortcut(.defaultAction)
            } else if connectorMissing {
                SecondaryButton(title: "Sonra", action: done)
                MainButton(title: ssh.connectorBusy ? "Kuruluyor…" : "Kur", enabled: !ssh.connectorBusy) { ssh.installConnectorNow() }
                    .keyboardShortcut(.defaultAction)
            } else {
                MainButton(title: "Bitti", action: done).keyboardShortcut(.defaultAction)
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
    }
}
