import AppKit
import GateGlanceCore
import SwiftUI

// MARK: Durum

/// Durumun görsel tonu. Renk tek başına anlam taşımaz: başlık yazıyla, simge şekille de ayırır.
enum StatusTone: Equatable {
    case neutral, good, warning, danger, progress

    /// Nötr yüzey üstündeki simge rengi (≥3:1).
    var icon: Color {
        switch self {
        case .neutral: return .secondaryText
        case .good: return .toneGood
        case .warning: return .toneWarning
        case .danger: return .toneDanger
        case .progress: return .toneProgress
        }
    }

    /// Simge karesinin soluk zemini.
    var fill: Color { self == .neutral ? Color.primary.opacity(0.08) : icon.opacity(0.16) }

    /// Durum kartının dolu zemini.
    var card: CardColors {
        switch self {
        case .neutral: return .neutral
        case .good: return .good
        case .warning: return .warning
        case .danger: return .danger
        case .progress: return .progress
        }
    }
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

/// Yuvarlatılmış kare içinde kalkan (pencerelerde ve satırlarda).
struct StatusSquare: View {
    let symbol: String
    let tone: StatusTone
    var size: CGFloat = Metrics.iconSquare

    var body: some View {
        RoundedRectangle(cornerRadius: Radius.m, style: .continuous)
            .fill(tone.fill)
            .frame(width: size, height: size)
            .overlay(
                Image(systemName: symbol)
                    .font(.system(size: size * 0.5, weight: .regular))
                    .foregroundStyle(tone.icon)
            )
            .accessibilityHidden(true)
    }
}

/// Satır başındaki renkli durum noktası; renk anlamı yanındaki yazıda da vardır.
struct StatusDot: View {
    let tone: StatusTone
    var size: CGFloat = 8

    var body: some View {
        Circle()
            .fill(tone == .neutral ? Color.secondaryText.opacity(0.6) : tone.icon)
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}

// MARK: Yüzeyler

extension View {
    /// Kart ve grup yüzeyi: belirteç zemini, ince çerçeve, 12 pt köşe. Gölge yok.
    func groupSurface(radius: CGFloat = Radius.l) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        return background(shape.fill(Color.surface))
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

/// Grup başlığı: solda başlık, sağda isteğe bağlı yazılı eylem ("Ekle"). Eylem her zaman görünür.
struct SectionHeader: View {
    let title: String
    var actionTitle: String?
    var actionSymbol: String = "plus"
    var actionLabel: String?
    var action: (() -> Void)?

    var body: some View {
        HStack(spacing: Space.s) {
            Text(title)
                .font(.sectionTitle)
                .foregroundStyle(Color.secondaryText)
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: Space.s)
            if let actionTitle, let action {
                Button(action: action) {
                    Label(actionTitle, systemImage: actionSymbol)
                        .labelStyle(.titleAndIcon)
                }
                .buttonStyle(.ghostAction)
                .accessibilityLabel(actionLabel ?? actionTitle)
            }
        }
        .padding(.leading, Space.xs)
        .frame(minHeight: Metrics.minTarget)
    }
}

/// Grup başlığı ve içerik kartı. Eski API korunur: `addLabel` verilirse sağda yazılı "Ekle" düğmesi çıkar.
struct PanelGroup<Content: View>: View {
    let title: String
    var addLabel: String?
    var onAdd: (() -> Void)?
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: Space.xs + 2) {
            if let addLabel, let onAdd {
                SectionHeader(title: title, actionTitle: "Ekle", actionLabel: addLabel, action: onAdd)
            } else {
                SectionHeader(title: title)
            }
            GroupCard { content }
        }
    }
}

/// Grup içinde boş durum satırı (pencerelerde). Panelde boş gri kutu yerine çağrı düğmesi kullanılır.
struct EmptyRow: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.caption12)
            .foregroundStyle(Color.secondaryText)
            .frame(maxWidth: .infinity, minHeight: Metrics.rowHeight, alignment: .leading)
            .padding(.horizontal, Metrics.cardPadding)
    }
}

/// Pencerelerin üst başlığı: büyük başlık, altında tek cümle, solda isteğe bağlı simge.
struct WindowHeader: View {
    let title: String
    var subtitle: String?
    var systemImage: String?
    var tone: StatusTone = .good

    var body: some View {
        HStack(alignment: .center, spacing: Space.m) {
            if let systemImage {
                RoundedRectangle(cornerRadius: Radius.l, style: .continuous)
                    .fill(tone.card.fill)
                    .frame(width: 44, height: 44)
                    .overlay(
                        Image(systemName: systemImage)
                            .font(.system(size: 21, weight: .semibold))
                            .foregroundStyle(tone.card.text)
                    )
                    .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: Space.xxs) {
                Text(title)
                    .font(.windowTitle)
                    .foregroundStyle(Color.textPrimary)
                    .accessibilityAddTraits(.isHeader)
                if let subtitle {
                    Text(subtitle)
                        .font(.body13)
                        .foregroundStyle(Color.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 0)
        }
    }
}

/// Küçük metin rozeti (kip, durum).
struct Badge: View {
    let text: String
    var tone: StatusTone = .neutral

    var body: some View {
        Text(text)
            .font(.caption11)
            .foregroundStyle(tone == .neutral ? Color.secondaryText : tone.icon)
            .lineLimit(1)
            .padding(.horizontal, 6)
            .frame(height: 18)
            .background(Capsule().fill(tone == .neutral ? Color.primary.opacity(0.07) : tone.icon.opacity(0.13)))
            .fixedSize()
    }
}

// MARK: Klavye odağı

/// Odak halkası yalnız klavyeyle gezinirken görünür (web'deki `:focus-visible`): Tab ya da ok tuşu basılınca açılır,
/// fareyle tıklayınca kapanır. Panel fareyle açılınca ilk odak görünmez; klavyeyle erişim aynı kalır.
@MainActor
final class KeyboardFocusVisibility: ObservableObject {
    static let shared = KeyboardFocusVisibility()

    @Published private(set) var isKeyboardNavigating = false
    /// Panel penceresi: burada ilk Tab odağı taşımaz, yalnız o an odaktaki öğeyi gösterir (panel açılınca ilk
    /// denetim görünmeden odaktadır; yoksa ilk Tab onu atlardı). Panelde yazı alanı yoktur.
    weak var revealWindow: NSWindow?
    private var monitor: Any?

    /// Yalnız uygulamanın kendi olaylarını dinler; boşta iş yapmaz.
    func install() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] event in
            guard let self else { return event }
            return self.observe(event) ? event : nil
        }
    }

    /// false: olay tüketildi.
    @discardableResult
    func observe(_ event: NSEvent) -> Bool {
        switch event.type {
        case .keyDown:
            // Tab (48) ve ok tuşları (123-126) gezinmedir; harf yazmak değildir.
            guard [48, 123, 124, 125, 126].contains(event.keyCode), !isKeyboardNavigating else { return true }
            isKeyboardNavigating = true
            if event.keyCode == 48, let window = revealWindow, event.window === window || event.windowNumber == window.windowNumber {
                return false
            }
        case .leftMouseDown, .rightMouseDown, .otherMouseDown:
            if isKeyboardNavigating { isKeyboardNavigating = false }
        default:
            break
        }
        return true
    }

    /// Panel fareyle açılınca çağrılır.
    func reset() {
        if isKeyboardNavigating { isKeyboardNavigating = false }
    }
}

/// Odak görünümü çizgi değildir: klavyeyle gezinirken odaktaki denetimin arkasına hafif bir zemin tonu gelir, fareyle
/// kullanınca kalkar. Sistem odak efekti kapalıdır. Düğme stillerinin içinde `@Environment(\.isFocused)`, dışında
/// `@FocusState` odağı verir.
struct KeyboardFocusTone: ViewModifier {
    var cornerRadius: CGFloat
    var tone: Color = .focusTone

    @FocusState private var focused: Bool
    @ObservedObject private var visibility = KeyboardFocusVisibility.shared

    func body(content: Content) -> some View {
        content
            .focusEffectDisabled()
            .focused($focused)
            .background(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(tone)
                    .opacity(focused && visibility.isKeyboardNavigating ? 1 : 0)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            )
    }
}

/// Düğme stilinin gövdesinde: odak klavyeyle gezinilirken mi görünür?
@propertyWrapper
struct KeyboardFocusVisible: DynamicProperty {
    @Environment(\.isFocused) private var isFocused
    @ObservedObject private var visibility = KeyboardFocusVisibility.shared

    var wrappedValue: Bool { isFocused && visibility.isKeyboardNavigating }
}

extension View {
    func keyboardFocusTone(cornerRadius: CGFloat, tone: Color = .focusTone) -> some View {
        modifier(KeyboardFocusTone(cornerRadius: cornerRadius, tone: tone))
    }

    /// Eski ad: artık halka çizmez, `keyboardFocusTone` ile aynı zemin tonunu verir; `color` ve `outset` yok sayılır.
    func keyboardFocusRing(cornerRadius: CGFloat, color: Color = .focusRing, outset: CGFloat = 2) -> some View {
        keyboardFocusTone(cornerRadius: cornerRadius)
    }
}

// MARK: Düğmeler

enum ButtonSize {
    /// 28 pt yükseklik, 13 pt yazı.
    case regular
    /// 36 pt yükseklik, 14 pt yarı kalın yazı.
    case large

    var height: CGFloat { self == .large ? 36 : 28 }
    var font: Font { self == .large ? .system(size: 14, weight: .semibold) : .system(size: 13, weight: .medium) }
    var padding: CGFloat { self == .large ? 18 : 12 }
}

/// Ortak düğme gövdesi: dolgu, çerçeve, basınca 0,97 ölçek (yerleşim değişmez), devre dışıyken soluk.
private struct FilledButtonBody: View {
    let configuration: ButtonStyleConfiguration
    let size: ButtonSize
    let fullWidth: Bool
    let fill: Color
    let label: Color
    var border: Color = .clear
    /// Klavye odağında dolgu ve yazı (çizgi yok).
    var focusFill: Color?
    var focusLabel: Color?

    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @KeyboardFocusVisible private var showsFocus

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Radius.m, style: .continuous)
        configuration.label
            .font(size.font)
            .lineLimit(1)
            .foregroundStyle(showsFocus ? (focusLabel ?? label) : label)
            .padding(.horizontal, size.padding)
            .frame(maxWidth: fullWidth ? .infinity : nil, minHeight: size.height)
            .background(shape.fill(showsFocus ? (focusFill ?? fill) : fill))
            .overlay(shape.fill(Color.black.opacity(configuration.isPressed ? 0.12 : 0)))
            .overlay(shape.strokeBorder(border, lineWidth: 1))
            .contentShape(shape)
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.97 : 1)
            .opacity(isEnabled ? 1 : 0.45)
            .animation(reduceMotion ? nil : Motion.press, value: configuration.isPressed)
    }
}

/// Ana düğme: dolu, belirgin. Bir görünümde tek ana düğme olur.
struct PrimaryButtonStyle: ButtonStyle {
    var size: ButtonSize = .regular
    var fullWidth = false

    func makeBody(configuration: Configuration) -> some View {
        FilledButtonBody(configuration: configuration, size: size, fullWidth: fullWidth, fill: .primaryFill, label: .primaryLabel, focusFill: .primaryFillFocused)
    }
}

/// İkincil düğme: belirgin kontrastlı dolgu ve çerçeve (yüzeyde kaybolmaz).
struct SecondaryButtonStyle: ButtonStyle {
    var size: ButtonSize = .regular
    var fullWidth = false

    func makeBody(configuration: Configuration) -> some View {
        FilledButtonBody(
            configuration: configuration, size: size, fullWidth: fullWidth, fill: .secondaryFill, label: .textPrimary, border: .controlBorder,
            focusFill: .secondaryFillFocused
        )
    }
}

/// Yıkıcı düğme (sil, zorla kapat). Tehlikeli onaylarda vurgulu olan güvenli seçenektir; bu stil yalnız eylemin kendisi içindir.
struct DestructiveButtonStyle: ButtonStyle {
    var size: ButtonSize = .regular
    var fullWidth = false

    func makeBody(configuration: Configuration) -> some View {
        FilledButtonBody(configuration: configuration, size: size, fullWidth: fullWidth, fill: .destructiveFill, label: .destructiveLabel, focusFill: .destructiveFillFocused)
    }
}

/// Dolu renkli durum kartının üstündeki düğmeler: ana = yazı rengi zemin + kart renginde yazı; ikincil = çerçeveli.
struct OnCardButtonStyle: ButtonStyle {
    let colors: CardColors
    var prominent = true
    var size: ButtonSize = .regular

    func makeBody(configuration: Configuration) -> some View {
        FilledButtonBody(
            configuration: configuration, size: size, fullWidth: false,
            fill: prominent ? colors.text : colors.text.opacity(0.12),
            label: prominent ? colors.fill : colors.text,
            border: prominent ? .clear : colors.text.opacity(0.75),
            focusFill: prominent ? colors.focusButtonFill : colors.focusTone,
            focusLabel: prominent ? colors.focusButtonLabel : nil
        )
    }
}

/// Yazılı, zeminsiz küçük düğme (grup başlığındaki "Ekle", satırdaki "Düzenle").
struct GhostButtonStyle: ButtonStyle {
    var color: Color = .secondaryText

    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        GhostBody(configuration: configuration, color: color, isEnabled: isEnabled)
    }

    private struct GhostBody: View {
        let configuration: ButtonStyleConfiguration
        let color: Color
        let isEnabled: Bool
        @State private var hovering = false
        @Environment(\.accessibilityReduceMotion) private var reduceMotion
        @KeyboardFocusVisible private var showsFocus

        var body: some View {
            let shape = RoundedRectangle(cornerRadius: Radius.s, style: .continuous)
            configuration.label
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(hovering || showsFocus ? Color.textPrimary : color)
                .padding(.horizontal, Space.s)
                .frame(minHeight: 24)
                .background(shape.fill(showsFocus ? Color.focusTone : Color.primary.opacity(configuration.isPressed ? 0.12 : (hovering ? 0.07 : 0))))
                .contentShape(shape)
                .scaleEffect(configuration.isPressed && !reduceMotion ? 0.97 : 1)
                .opacity(isEnabled ? 1 : 0.45)
                .onHover { hovering = $0 }
                .animation(reduceMotion ? nil : Motion.press, value: hovering)
        }
    }
}

extension ButtonStyle where Self == PrimaryButtonStyle {
    static var primaryAction: PrimaryButtonStyle { PrimaryButtonStyle() }
    static var primaryLarge: PrimaryButtonStyle { PrimaryButtonStyle(size: .large) }
}

extension ButtonStyle where Self == SecondaryButtonStyle {
    static var secondaryAction: SecondaryButtonStyle { SecondaryButtonStyle() }
    static var secondaryLarge: SecondaryButtonStyle { SecondaryButtonStyle(size: .large) }
}

extension ButtonStyle where Self == DestructiveButtonStyle {
    static var destructiveAction: DestructiveButtonStyle { DestructiveButtonStyle() }
}

extension ButtonStyle where Self == GhostButtonStyle {
    static var ghostAction: GhostButtonStyle { GhostButtonStyle() }
}

/// Eski ad: `.action` ikincil, `.actionProminent` ana düğmedir.
struct ActionButtonStyle: ButtonStyle {
    var prominent = false

    func makeBody(configuration: Configuration) -> some View {
        if prominent {
            PrimaryButtonStyle().makeBody(configuration: configuration)
        } else {
            SecondaryButtonStyle().makeBody(configuration: configuration)
        }
    }
}

extension ButtonStyle where Self == ActionButtonStyle {
    static var action: ActionButtonStyle { ActionButtonStyle() }
    static var actionProminent: ActionButtonStyle { ActionButtonStyle(prominent: true) }
}

/// Hazır düğmeler: başlık, isteğe bağlı simge, boyut.
struct PrimaryButton: View {
    let title: String
    var systemImage: String?
    var size: ButtonSize = .large
    var fullWidth = false
    let action: () -> Void

    var body: some View {
        Button(action: action) { ButtonLabel(title: title, systemImage: systemImage) }
            .buttonStyle(PrimaryButtonStyle(size: size, fullWidth: fullWidth))
    }
}

struct SecondaryButton: View {
    let title: String
    var systemImage: String?
    var size: ButtonSize = .large
    var fullWidth = false
    let action: () -> Void

    var body: some View {
        Button(action: action) { ButtonLabel(title: title, systemImage: systemImage) }
            .buttonStyle(SecondaryButtonStyle(size: size, fullWidth: fullWidth))
    }
}

struct DestructiveButton: View {
    let title: String
    var systemImage: String?
    var size: ButtonSize = .large
    var fullWidth = false
    let action: () -> Void

    var body: some View {
        Button(action: action) { ButtonLabel(title: title, systemImage: systemImage) }
            .buttonStyle(DestructiveButtonStyle(size: size, fullWidth: fullWidth))
    }
}

private struct ButtonLabel: View {
    let title: String
    let systemImage: String?

    var body: some View {
        if let systemImage {
            HStack(spacing: 6) {
                Image(systemName: systemImage).accessibilityHidden(true)
                Text(title)
            }
        } else {
            Text(title)
        }
    }
}

/// Basılınca hafifçe küçülür; yerleşimi değiştirmez.
struct PressScaleStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        PressScaleBody(configuration: configuration)
    }

    private struct PressScaleBody: View {
        let configuration: ButtonStyleConfiguration
        @Environment(\.accessibilityReduceMotion) private var reduceMotion

        var body: some View {
            configuration.label
                .scaleEffect(configuration.isPressed && !reduceMotion ? 0.97 : 1)
                .opacity(configuration.isPressed ? 0.85 : 1)
                .animation(reduceMotion ? nil : Motion.press, value: configuration.isPressed)
        }
    }
}

/// Yalnız simgeli düğme: erişilebilirlik etiketi, ipucu, en az 28 pt alan.
struct IconButton: View {
    let systemName: String
    let label: String
    var help: String?
    var size: CGFloat = Metrics.minTarget
    var color: Color = .secondaryText
    let action: () -> Void

    @State private var hovering = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(hovering ? Color.textPrimary : color)
                .frame(width: size, height: size)
                .background(RoundedRectangle(cornerRadius: Radius.s, style: .continuous).fill(Color.primary.opacity(hovering ? 0.08 : 0)))
                .contentShape(Rectangle())
        }
        .buttonStyle(PressScaleStyle())
        .keyboardFocusTone(cornerRadius: Radius.s)
        .onHover { hovering = $0 }
        .quickAnimation(reduceMotion, value: hovering)
        .help(help ?? label)
        .accessibilityLabel(label)
    }
}

/// Panodan kopyalayan küçük düğme (`ssh sunucu1`). Basınca kısa süre "Kopyalandı" işareti.
struct CopyChip: View {
    let text: String
    var accessibilityName: String?

    @State private var copied = false
    @State private var hovering = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
            copied = true
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(1.2))
                copied = false
            }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: copied ? "checkmark" : "doc.on.doc")
                    .font(.system(size: 10, weight: .semibold))
                    .accessibilityHidden(true)
                Text(text)
                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .foregroundStyle(copied ? Color.toneGood : (hovering ? Color.textPrimary : Color.secondaryText))
            .padding(.horizontal, 7)
            .frame(height: 22)
            .background(RoundedRectangle(cornerRadius: Radius.s, style: .continuous).fill(Color.primary.opacity(hovering ? 0.1 : 0.06)))
            .contentShape(Rectangle())
        }
        .buttonStyle(PressScaleStyle())
        .keyboardFocusTone(cornerRadius: Radius.s)
        .onHover { hovering = $0 }
        .quickAnimation(reduceMotion, value: hovering)
        .help(copied ? "Kopyalandı" : "Komutu kopyala")
        .accessibilityLabel(accessibilityName ?? "\(text) komutunu kopyala")
        .accessibilityValue(copied ? "Kopyalandı" : "")
    }
}

// MARK: Güç anahtarı

/// Kendi çizdiğimiz anahtar: tek tıkla (ya da Boşluk) değişir, sürükleme gerekmez. Durum dışarıdan gelir; tıklayınca
/// `onChange(!isOn)` çağrılır ve model aynı anda iyimser durumu yazar. Büyük boy 64×36, tıklama alanı 80×56.
struct PowerSwitch: View {
    enum Size {
        case large, regular

        var track: CGSize { self == .large ? CGSize(width: 64, height: 36) : CGSize(width: 42, height: 24) }
        var hitArea: CGSize { self == .large ? CGSize(width: 80, height: 56) : CGSize(width: 52, height: 36) }
    }

    enum Style {
        /// Nötr yüzeyde: kapalı gri iz, açık yeşil iz.
        case standard
        /// Dolu renkli kartta: kapalı koyu iz + açık çerçeve, açık beyaz iz + kart renginde topuz.
        case onCard(CardColors)
    }

    let label: String
    let isOn: Bool
    var isBusy = false
    var size: Size = .large
    var style: Style = .standard
    /// Topuzdaki güç işareti (ayar anahtarlarında kapalı).
    var showsGlyph = true
    let onChange: (Bool) -> Void

    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button { onChange(!isOn) } label: { track }
            .buttonStyle(SwitchPressStyle())
            .frame(width: size.hitArea.width, height: size.hitArea.height)
            .contentShape(Rectangle())
            .keyboardFocusTone(cornerRadius: Radius.l, tone: focusTone)
            .accessibilityLabel(label)
            .accessibilityValue(isOn ? "Açık" : "Kapalı")
            .accessibilityAddTraits(.isToggle)
            .help(isOn ? "Kapat" : "Aç")
    }

    private var focusTone: Color {
        if case .onCard(let colors) = style { return colors.focusTone }
        return .focusTone
    }

    private var track: some View {
        let trackSize = size.track
        let knob = trackSize.height - 6
        return ZStack(alignment: isOn ? .trailing : .leading) {
            Capsule()
                .fill(trackFill)
                .overlay(Capsule().inset(by: 0.75).stroke(trackBorder, lineWidth: 1.5))
            Circle()
                .fill(knobFill)
                .frame(width: knob, height: knob)
                .overlay(knobMark(diameter: knob))
                .shadow(color: .black.opacity(0.18), radius: 1.5, y: 1)
                .padding(3)
        }
        .frame(width: trackSize.width, height: trackSize.height)
        .opacity(isEnabled ? 1 : 0.5)
        .animation(reduceMotion ? nil : Motion.stateChange, value: isOn)
    }

    @ViewBuilder
    private func knobMark(diameter: CGFloat) -> some View {
        if isBusy {
            BusyRing(color: knobMarkColor, lineWidth: 2)
                .frame(width: diameter * 0.55, height: diameter * 0.55)
        } else if showsGlyph {
            Image(systemName: "power")
                .font(.system(size: diameter * 0.42, weight: .bold))
                .foregroundStyle(knobMarkColor)
        }
    }

    private var trackFill: Color {
        switch style {
        case .standard: return isOn ? .primaryFill : Color(Palette.switchOffTrack)
        case .onCard(let colors): return isOn ? colors.text : Color.black.opacity(0.22)
        }
    }

    private var trackBorder: Color {
        switch style {
        case .standard: return .clear
        case .onCard(let colors): return isOn ? .clear : colors.text.opacity(0.75)
        }
    }

    private var knobFill: Color {
        switch style {
        case .standard: return .white
        case .onCard(let colors): return isOn ? colors.fill : colors.text
        }
    }

    private var knobMarkColor: Color {
        switch style {
        case .standard: return isOn ? Color(Palette.switchOnTrack) : Color(Palette.switchOffTrack)
        case .onCard(let colors): return isOn ? colors.text : colors.fill
        }
    }

    private struct SwitchPressStyle: ButtonStyle {
        func makeBody(configuration: Configuration) -> some View {
            SwitchPressBody(configuration: configuration)
        }
    }

    private struct SwitchPressBody: View {
        let configuration: ButtonStyleConfiguration
        @Environment(\.accessibilityReduceMotion) private var reduceMotion

        var body: some View {
            configuration.label
                .scaleEffect(configuration.isPressed && !reduceMotion ? 0.97 : 1)
                .animation(reduceMotion ? nil : Motion.press, value: configuration.isPressed)
        }
    }
}

/// Dönen ilerleme halkası. Hareketi Azalt açıkken sabit yay çizer; panel kapanınca görünüm atıldığı için boşta CPU harcamaz.
struct BusyRing: View {
    var color: Color = .white
    var lineWidth: CGFloat = 2.5

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        if reduceMotion {
            arc(rotation: .degrees(-90))
        } else {
            TimelineView(.animation(minimumInterval: 1.0 / 30)) { context in
                let phase = context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1)
                arc(rotation: .degrees(phase * 360))
            }
        }
    }

    private func arc(rotation: Angle) -> some View {
        Circle()
            .trim(from: 0, to: 0.7)
            .stroke(color, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
            .rotationEffect(rotation)
            .accessibilityHidden(true)
    }
}

// MARK: Seçim kartı, adım başlığı, sonuç satırı, katlanır bölüm

/// Simge + başlık + kısa açıklama. Üç yol yan yana (`HStack` içinde eşit genişlik) için.
struct ChoiceCard: View {
    let systemImage: String
    let title: String
    let detail: String
    var isSelected = false
    let action: () -> Void

    @State private var hovering = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Radius.l, style: .continuous)
        Button(action: action) {
            VStack(alignment: .leading, spacing: Space.s) {
                RoundedRectangle(cornerRadius: Radius.m, style: .continuous)
                    .fill(isSelected ? Color.primaryFill : Color.toneGood.opacity(0.14))
                    .frame(width: 34, height: 34)
                    .overlay(
                        Image(systemName: systemImage)
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(isSelected ? Color.primaryLabel : Color.toneGood)
                    )
                    .accessibilityHidden(true)
                Text(title)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Color.textPrimary)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                Text(detail)
                    .font(.caption12)
                    .foregroundStyle(Color.secondaryText)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
            .padding(Space.m)
            .frame(maxWidth: .infinity, minHeight: 112, alignment: .topLeading)
            .background(shape.fill(hovering ? Color.surfaceHover : Color.surface))
            .overlay(shape.strokeBorder(isSelected ? Color.primaryFill : Color.controlBorder, lineWidth: isSelected ? 2 : 1))
            .contentShape(shape)
        }
        .buttonStyle(PressScaleStyle())
        .keyboardFocusTone(cornerRadius: Radius.l)
        .onHover { hovering = $0 }
        .quickAnimation(reduceMotion, value: hovering)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityHint(detail)
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }
}

/// Adım başlığı: "Kaydet → Dene → Terminale bağla". Biten adım tikli, şimdiki dolu, hata çarpılı.
struct StepHeader: View {
    enum StepState: Equatable { case upcoming, current, done, failed }

    struct Step: Identifiable, Equatable {
        let id: Int
        let title: String
        let state: StepState
    }

    let steps: [Step]

    init(steps: [Step]) {
        self.steps = steps
    }

    /// `current` sıfırdan sayılır; önceki adımlar bitmiş, sonrakiler bekliyor sayılır.
    init(titles: [String], current: Int, failed: Bool = false) {
        steps = titles.enumerated().map { index, title in
            let state: StepState
            if index < current { state = .done }
            else if index == current { state = failed ? .failed : .current }
            else { state = .upcoming }
            return Step(id: index, title: title, state: state)
        }
    }

    var body: some View {
        HStack(spacing: Space.s) {
            ForEach(steps) { step in
                if step.id != steps.first?.id {
                    Rectangle()
                        .fill(step.state == .upcoming ? Color.hairline : Color.primaryFill)
                        .frame(height: 2)
                        .frame(minWidth: 12, maxWidth: 32)
                        .accessibilityHidden(true)
                }
                HStack(spacing: 6) {
                    marker(step)
                    Text(step.title)
                        .font(.system(size: 12, weight: step.state == .current ? .semibold : .medium))
                        .foregroundStyle(step.state == .upcoming ? Color.secondaryText : Color.textPrimary)
                        .lineLimit(1)
                        .fixedSize()
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Adım \(step.id + 1): \(step.title)")
                .accessibilityValue(Self.stateText(step.state))
            }
        }
        .accessibilityElement(children: .contain)
    }

    private func marker(_ step: Step) -> some View {
        let fill: Color
        switch step.state {
        case .done, .current: fill = .primaryFill
        case .failed: fill = .destructiveFill
        case .upcoming: fill = Color.primary.opacity(0.1)
        }
        return Circle()
            .fill(fill)
            .frame(width: 20, height: 20)
            .overlay(markerContent(step))
            .accessibilityHidden(true)
    }

    @ViewBuilder
    private func markerContent(_ step: Step) -> some View {
        switch step.state {
        case .done:
            Image(systemName: "checkmark").font(.system(size: 10, weight: .bold)).foregroundStyle(Color.primaryLabel)
        case .failed:
            Image(systemName: "xmark").font(.system(size: 10, weight: .bold)).foregroundStyle(Color.destructiveLabel)
        case .current:
            Text("\(step.id + 1)").font(.system(size: 11, weight: .bold)).foregroundStyle(Color.primaryLabel)
        case .upcoming:
            Text("\(step.id + 1)").font(.system(size: 11, weight: .bold)).foregroundStyle(Color.secondaryText)
        }
    }

    static func stateText(_ state: StepState) -> String {
        switch state {
        case .upcoming: return "Sırada"
        case .current: return "Şimdiki adım"
        case .done: return "Tamamlandı"
        case .failed: return "Başarısız"
        }
    }
}

/// Bir denemenin sonucu: simge + başlık + (varsa) neden. "Çalışıyor" ya da "Bağlanamadı: neden".
struct ResultRow: View {
    enum Outcome: Equatable { case pending, running, success, warning, failure }

    let title: String
    var detail: String?
    let outcome: Outcome

    var body: some View {
        HStack(alignment: .top, spacing: Space.s + 2) {
            icon
                .frame(width: 18, height: 18)
                .padding(.top, 1)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.rowTitle)
                    .foregroundStyle(Color.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
                if let detail {
                    Text(detail)
                        .font(.caption12)
                        .foregroundStyle(Color.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, Metrics.cardPadding)
        .padding(.vertical, Space.s + 2)
        .frame(maxWidth: .infinity, minHeight: Metrics.rowHeight, alignment: .leading)
        .accessibilityElement(children: .combine)
        .accessibilityValue(Self.outcomeText(outcome))
    }

    @ViewBuilder
    private var icon: some View {
        switch outcome {
        case .pending:
            Image(systemName: "circle.dashed").foregroundStyle(Color.secondaryText).accessibilityHidden(true)
        case .running:
            BusyRing(color: .toneProgress, lineWidth: 2).padding(2)
        case .success:
            Image(systemName: "checkmark.circle.fill").foregroundStyle(Color.toneGood).accessibilityHidden(true)
        case .warning:
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Color.toneWarning).accessibilityHidden(true)
        case .failure:
            Image(systemName: "xmark.octagon.fill").foregroundStyle(Color.toneDanger).accessibilityHidden(true)
        }
    }

    static func outcomeText(_ outcome: Outcome) -> String {
        switch outcome {
        case .pending: return "Bekliyor"
        case .running: return "Deneniyor"
        case .success: return "Çalışıyor"
        case .warning: return "Uyarı"
        case .failure: return "Başarısız"
        }
    }
}

/// "Ayrıntı" ya da "Gelişmiş" gibi katlanır bölüm. Kapalı gelir; başlık satırı düğmedir (klavye ve VoiceOver erişimli).
struct DisclosureSection<Content: View>: View {
    let title: String
    var summary: String?
    private let external: Binding<Bool>?
    @ViewBuilder var content: Content

    @State private var internalOpen = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// Kendi durumunu tutar, kapalı başlar.
    init(_ title: String, summary: String? = nil, @ViewBuilder content: () -> Content) {
        self.title = title
        self.summary = summary
        self.external = nil
        self.content = content()
    }

    /// Açıklığı dışarıdan yönetilir (ör. hatalı alan varsa açılır).
    init(_ title: String, summary: String? = nil, isOpen: Binding<Bool>, @ViewBuilder content: () -> Content) {
        self.title = title
        self.summary = summary
        self.external = isOpen
        self.content = content()
    }

    private var isOpen: Bool { external?.wrappedValue ?? internalOpen }

    private func toggle() {
        if let external { external.wrappedValue.toggle() } else { internalOpen.toggle() }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Space.xs + 2) {
            Button(action: toggle) {
                HStack(spacing: 6) {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 10, weight: .bold))
                        .rotationEffect(.degrees(isOpen ? 90 : 0))
                        .frame(width: 12)
                        .accessibilityHidden(true)
                    Text(title).font(.sectionTitle)
                    if let summary, !isOpen {
                        Text(summary)
                            .font(.caption12)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                    Spacer(minLength: 0)
                }
                .foregroundStyle(Color.secondaryText)
                .padding(.horizontal, Space.xs)
                .frame(minHeight: Metrics.minTarget)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .keyboardFocusTone(cornerRadius: Radius.s)
            .accessibilityLabel(title)
            .accessibilityValue(isOpen ? "Açık" : "Kapalı")
            .accessibilityHint(isOpen ? "Bölümü gizler" : "Bölümü gösterir")
            if isOpen { GroupCard { content } }
        }
        .quickAnimation(reduceMotion, value: isOpen)
    }
}

// MARK: Uyarı kutusu (pencerelerde)

enum NoticeKind {
    case info, warning, error

    var color: Color {
        switch self {
        case .info: return .toneProgress
        case .warning: return .toneWarning
        case .error: return .toneDanger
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
        HStack(alignment: .top, spacing: Space.s) {
            Image(systemName: kind.symbolName)
                .foregroundStyle(kind.color)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: Space.s) {
                Text(text)
                    .font(.body13)
                    .foregroundStyle(Color.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
                content
            }
            Spacer(minLength: 0)
        }
        .padding(Metrics.cardPadding)
        .background(RoundedRectangle(cornerRadius: Radius.l, style: .continuous).fill(kind.color.opacity(0.12)))
        .overlay(RoundedRectangle(cornerRadius: Radius.l, style: .continuous).strokeBorder(kind.color.opacity(0.35), lineWidth: 1))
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
