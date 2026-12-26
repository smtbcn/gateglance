import AppKit
import SwiftUI

/// Ölçüler: 4 pt ritmi. Tıklanan her alan en az `minTarget`.
enum Metrics {
    static let panelWidth: CGFloat = 340
    static let outerPadding: CGFloat = 14
    static let cardPadding: CGFloat = 12
    static let radius: CGFloat = 10
    static let iconSquare: CGFloat = 40
    static let rowHeight: CGFloat = 40
    static let minTarget: CGFloat = 24
    static let sectionSpacing: CGFloat = 12
}

/// Sistem renklerinden türeyen anlamlı renkler. Gradyan ve gölge kullanılmaz.
extension Color {
    private static func dynamic(_ light: @escaping () -> NSColor, dark: @escaping () -> NSColor) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark() : light()
        })
    }

    /// İkincil metin. Sistemin `secondaryLabelColor` değeri açık temada 4,5:1'in altında kalır (≈3,9:1);
    /// açık temada etiket renginin daha yoğun bir tonu kullanılır, koyu temada sistem rengi (≈5,9:1).
    static let secondaryText = dynamic(
        { NSColor.labelColor.withAlphaComponent(0.68) },
        dark: { NSColor.secondaryLabelColor }
    )

    /// Kart ve grup zemini.
    static let groupFill = Color(nsColor: .controlBackgroundColor)
    /// İnce çerçeve ve ayraç.
    static let hairline = Color(nsColor: .separatorColor)

    /// Durum simgesi rengi. Açık temada sistem yeşili/turuncusu simge için 3:1'in altında kalır; biraz koyulaştırılır.
    static func statusIcon(_ base: NSColor) -> Color {
        dynamic({ base.blended(withFraction: 0.3, of: .black) ?? base }, dark: { base })
    }
}

/// Belirgin düğme zemini: sistem vurgu rengi, beyaz yazıyla en az 4,5:1 olana dek koyulaştırılır
/// (sistemin varsayılan mavisi beyazla ≈4,0:1 verir).
extension Color {
    static let prominentFill = dynamic(
        { prominentFill(for: .aqua) },
        dark: { prominentFill(for: .darkAqua) }
    )

    private static func prominentFill(for name: NSAppearance.Name) -> NSColor {
        var base = NSColor.controlAccentColor
        NSAppearance(named: name)?.performAsCurrentDrawingAppearance {
            base = NSColor.controlAccentColor.usingColorSpace(.sRGB) ?? base
        }
        guard let accent = base.usingColorSpace(.sRGB) else { return base }
        var fraction: CGFloat = 0
        var result = accent
        while contrastWithWhite(result) < 4.5, fraction < 0.7 {
            fraction += 0.05
            result = accent.blended(withFraction: fraction, of: .black) ?? accent
        }
        return result
    }

    private static func contrastWithWhite(_ color: NSColor) -> Double {
        guard let rgb = color.usingColorSpace(.sRGB) else { return 21 }
        func channel(_ value: CGFloat) -> Double {
            let v = Double(value)
            return v <= 0.03928 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4)
        }
        let luminance = 0.2126 * channel(rgb.redComponent) + 0.7152 * channel(rgb.greenComponent) + 0.0722 * channel(rgb.blueComponent)
        return 1.05 / (luminance + 0.05)
    }
}

/// Hareketi Azalt açıkken animasyon yok; değilse 200 ms'nin altında ease-out.
extension Animation {
    static let quick = Animation.easeOut(duration: 0.12)
}

extension View {
    func quickAnimation<V: Equatable>(_ reduceMotion: Bool, value: V) -> some View {
        animation(reduceMotion ? nil : .quick, value: value)
    }
}

enum AppInfo {
    static var version: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.1.0"
    }
}
