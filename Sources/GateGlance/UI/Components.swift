import AppKit
import GateGlanceCore
import SwiftUI

extension TunnelState {
    /// Simge rengi (menü çubuğu, panel). Metin rengi için kullanılmaz; durum ayrıca yazıyla ve şekille belirtilir.
    var tint: Color {
        switch self {
        case .off, .connecting, .disconnecting: return .secondary
        case .on, .external: return .green
        case .dropped: return .orange
        case .failed: return .red
        }
    }

    /// Menü çubuğu simgesiyle aynı şekil ailesi.
    var symbolName: String {
        switch self {
        case .off: return "shield"
        case .connecting, .disconnecting: return "shield.lefthalf.filled"
        case .on: return "checkmark.shield.fill"
        case .dropped: return "exclamationmark.shield.fill"
        case .failed: return "xmark.shield.fill"
        case .external: return "network.badge.shield.half.filled"
        }
    }

    /// Profil satırındaki durum metni.
    var rowText: String {
        switch self {
        case .off: return "Kapalı"
        case .connecting: return "Açılıyor…"
        case .on(let since): return "Açık · başlangıç \(since.formatted(.dateTime.hour(.twoDigits(amPM: .omitted)).minute()))"
        case .disconnecting: return "Kapanıyor…"
        case .dropped: return "Koptu"
        case .failed(let failure): return "Hata · \(failure.shortName)"
        case .external: return "Başka VPN açık"
        }
    }
}

/// Durum simgesi: şekil + renk.
struct StateGlyph: View {
    let state: TunnelState
    /// Tünel açık ama denetim adresi yanıt vermiyor: turuncu uyarı simgesi.
    var noResponse = false

    var body: some View {
        Image(systemName: noResponse ? "exclamationmark.shield.fill" : state.symbolName)
            .font(.system(size: 15))
            .foregroundStyle(noResponse ? Color.orange : state.tint)
            .frame(width: 20, height: 20)
            .accessibilityHidden(true)
    }
}

enum NoticeKind {
    case info, warning, error

    var color: Color {
        switch self {
        case .info: return .accentColor
        case .warning: return .orange
        case .error: return .red
        }
    }

    var symbolName: String {
        switch self {
        case .info: return "info.circle.fill"
        case .warning: return "exclamationmark.triangle.fill"
        case .error: return "xmark.octagon.fill"
        }
    }
}

/// Hata ve uyarı kutusu: renkli simge + metin (+ içerik ve düğmeler).
struct NoticeBox<Content: View>: View {
    let kind: NoticeKind
    let text: String
    @ViewBuilder var content: Content

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: kind.symbolName)
                .foregroundStyle(kind.color)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 8) {
                Text(text)
                    .font(.caption)
                    .fixedSize(horizontal: false, vertical: true)
                content
            }
            Spacer(minLength: 0)
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(kind.color.opacity(0.12)))
        .accessibilityElement(children: .contain)
    }
}

extension NoticeBox where Content == EmptyView {
    init(kind: NoticeKind, text: String) {
        self.init(kind: kind, text: text) { EmptyView() }
    }
}

/// Parmak izini 8 karakterlik gruplara bölüp 2 grup/satır gösterir.
enum FingerprintFormat {
    static func lines(_ value: String) -> String {
        let chars = Array(value)
        let groups = stride(from: 0, to: chars.count, by: 8).map { String(chars[$0..<min($0 + 8, chars.count)]) }
        return stride(from: 0, to: groups.count, by: 2)
            .map { groups[$0..<min($0 + 2, groups.count)].joined(separator: " ") }
            .joined(separator: "\n")
    }
}
