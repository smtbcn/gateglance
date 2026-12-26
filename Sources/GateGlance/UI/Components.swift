import AppKit
import GateGlanceCore
import SwiftUI

// MARK: Durum

/// Durumun görsel tonu. Renk tek başına anlam taşımaz: başlık yazıyla, simge şekille de ayırır.
enum StatusTone {
    case neutral, good, warning, danger

    private var base: NSColor? {
        switch self {
        case .neutral: return nil
        case .good: return .systemGreen
        case .warning: return .systemOrange
        case .danger: return .systemRed
        }
    }

    /// Simge rengi (≥3:1).
    var icon: Color { base.map { Color.statusIcon($0) } ?? Color.secondaryText }
    /// Simge karesinin soluk zemini.
    var fill: Color { base.map { Color(nsColor: $0).opacity(0.16) } ?? Color.primary.opacity(0.08) }
}

extension TunnelState {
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
}

/// Karttaki 40 pt yuvarlatılmış kare ve içindeki kalkan.
struct StatusSquare: View {
    let symbol: String
    let tone: StatusTone

    var body: some View {
        RoundedRectangle(cornerRadius: Metrics.radius, style: .continuous)
            .fill(tone.fill)
            .frame(width: Metrics.iconSquare, height: Metrics.iconSquare)
            .overlay(
                Image(systemName: symbol)
                    .font(.system(size: 20, weight: .regular))
                    .foregroundStyle(tone.icon)
            )
            .accessibilityHidden(true)
    }
}

// MARK: Gruplu yüzey

extension View {
    /// Kart ve grup yüzeyi: sistem zemini, ince çerçeve, 10 pt köşe. Gölge yok.
    func groupSurface() -> some View {
        let shape = RoundedRectangle(cornerRadius: Metrics.radius, style: .continuous)
        return background(shape.fill(Color.groupFill))
            .clipShape(shape)
            .overlay(shape.strokeBorder(Color.hairline, lineWidth: 1))
    }
}

/// Satırları tek yuvarlatılmış grupta toplar. Satır araları `RowDivider` ile ayrılır.
struct GroupCard<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) { content }
            .frame(maxWidth: .infinity, alignment: .leading)
            .groupSurface()
    }
}

struct RowDivider: View {
    var inset: CGFloat = Metrics.cardPadding

    var body: some View {
        Rectangle()
            .fill(Color.hairline)
            .frame(height: 1)
            .padding(.leading, inset)
            .accessibilityHidden(true)
    }
}

/// Grup başlığı (12 pt orta kalın, ikincil renk) ve isteğe bağlı sağ "+" düğmesi. İçerik bir `GroupCard`'tır.
/// Panelde "Diğer VPN'ler" ve (2a ile) "Sunucular" bu bileşenle kurulur.
struct PanelGroup<Content: View>: View {
    let title: String
    var addLabel: String?
    var onAdd: (() -> Void)?
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 0) {
                Text(title)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Color.secondaryText)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 8)
                if let addLabel, let onAdd {
                    IconButton(systemName: "plus", label: addLabel, size: Metrics.minTarget, action: onAdd)
                }
            }
            .padding(.leading, 4)
            GroupCard { content }
        }
    }
}

/// Grup içinde boş durum satırı.
struct EmptyRow: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.system(size: 12))
            .foregroundStyle(Color.secondaryText)
            .frame(maxWidth: .infinity, minHeight: Metrics.rowHeight, alignment: .leading)
            .padding(.horizontal, Metrics.cardPadding)
    }
}

// MARK: Düğmeler

/// Basılınca hafifçe küçülür; yerleşimi değiştirmez.
struct PressScaleStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .opacity(configuration.isPressed ? 0.8 : 1)
    }
}

/// Panel ve pencere düğmeleri: 28 pt yükseklik, 7 pt köşe. Belirgin düğme beyaz yazılı ve ≥4,5:1 zeminlidir.
struct ActionButtonStyle: ButtonStyle {
    var prominent = false
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: 7, style: .continuous)
        return configuration.label
            .font(.system(size: 13, weight: .medium))
            .lineLimit(1)
            .foregroundStyle(prominent ? Color.white : Color.primary)
            .padding(.horizontal, 14)
            .frame(minHeight: 28)
            .background(shape.fill(prominent ? Color.prominentFill : Color.primary.opacity(0.08)))
            .overlay(shape.strokeBorder(prominent ? Color.clear : Color.hairline, lineWidth: 1))
            .contentShape(shape)
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .opacity(isEnabled ? (configuration.isPressed ? 0.85 : 1) : 0.4)
    }
}

extension ButtonStyle where Self == ActionButtonStyle {
    static var action: ActionButtonStyle { ActionButtonStyle() }
    static var actionProminent: ActionButtonStyle { ActionButtonStyle(prominent: true) }
}

/// Yalnız simgeli düğme: erişilebilirlik etiketi, ipucu, en az 24 pt alan. Klavye odağında sistemin odak halkası çizilir.
struct IconButton: View {
    let systemName: String
    let label: String
    var help: String?
    var size: CGFloat = 28
    let action: () -> Void

    @State private var hovering = false
    @FocusState private var focused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(hovering || focused ? Color.primary : Color.secondaryText)
                .frame(width: size, height: size)
                .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Color.primary.opacity(hovering ? 0.08 : 0)))
                .contentShape(Rectangle())
        }
        .buttonStyle(PressScaleStyle())
        .focused($focused)
        .onHover { hovering = $0 }
        .quickAnimation(reduceMotion, value: hovering)
        .help(help ?? label)
        .accessibilityLabel(label)
    }
}

// MARK: Uyarı kutusu (pencerelerde)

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

/// Pencerelerdeki hata ve uyarı kutusu: renkli simge + metin (+ içerik). Metin birincil renktedir.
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
                    .font(.system(size: 13))
                    .fixedSize(horizontal: false, vertical: true)
                content
            }
            Spacer(minLength: 0)
        }
        .padding(Metrics.cardPadding)
        .background(RoundedRectangle(cornerRadius: Metrics.radius, style: .continuous).fill(kind.color.opacity(0.12)))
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

extension FingerprintFormat {
    /// "SHA256:..." izini satırlara böler (sabit genişlikli yazıyla dar sütuna sığsın diye).
    static func ssh(_ value: String, perLine: Int) -> String {
        let chars = Array(value)
        return stride(from: 0, to: chars.count, by: perLine)
            .map { String(chars[$0..<min($0 + perLine, chars.count)]) }
            .joined(separator: "\n")
    }
}
