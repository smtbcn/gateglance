import AppKit
import GateGlanceCore
import SwiftUI

// MARK: Ölçüler

/// Boşluk ölçeği: 4 pt ritmi.
enum Space {
    static let xxs: CGFloat = 2
    static let xs: CGFloat = 4
    static let s: CGFloat = 8
    static let m: CGFloat = 12
    static let l: CGFloat = 16
    static let xl: CGFloat = 20
    static let xxl: CGFloat = 24
    static let xxxl: CGFloat = 32
}

/// Köşe ölçeği. İç içe yüzeylerde içteki köşe = dıştaki köşe − aradaki boşluk.
enum Radius {
    /// Rozet, küçük simge düğmesi.
    static let s: CGFloat = 6
    /// Düğme, satır vurgusu, giriş alanı.
    static let m: CGFloat = 8
    /// Grup ve seçim kartı.
    static let l: CGFloat = 12
    /// Durum kartı.
    static let xl: CGFloat = 16
}

/// Ölçüler. Eski adlar korunur; yeni bileşenler `Space` ve `Radius` kullanır.
enum Metrics {
    /// Panel penceresinin tercih edilen ölçüsü; ekrana sığmıyorsa küçülür.
    static let panelSize = CGSize(width: 760, height: 520)
    /// Sol sütun: VPN ve sunucu listesi.
    static let sidebarWidth: CGFloat = 280
    /// Sağ sütunun üstündeki başlık çubuğu.
    static let headerHeight: CGFloat = 48
    static let outerPadding: CGFloat = Space.l
    static let cardPadding: CGFloat = Space.m
    static let radius: CGFloat = Radius.l
    static let iconSquare: CGFloat = 40
    static let rowHeight: CGFloat = 44
    /// Simge düğmelerinin en küçük tıklama alanı.
    static let minTarget: CGFloat = 28
    static let sectionSpacing: CGFloat = Space.m
    /// Durum kartındaki büyük simge.
    static let statusIcon: CGFloat = 48
}

// MARK: Renkler

extension NSColor {
    /// Açık/koyu temaya göre değişen sistem rengi.
    convenience init(_ themed: ThemedColor) {
        self.init(name: nil) { appearance in
            let value = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? themed.dark : themed.light
            return NSColor(srgbRed: value.red, green: value.green, blue: value.blue, alpha: 1)
        }
    }
}

extension Color {
    init(_ themed: ThemedColor) {
        self.init(nsColor: NSColor(themed))
    }

    // Yüzeyler
    /// Panel ve pencere zemini.
    static let canvas = Color(Palette.canvas)
    /// Grup ve kart yüzeyi.
    static let surface = Color(Palette.surface)
    static let surfaceHover = Color(Palette.surfaceHover)
    /// Denetim çerçevesi.
    static let controlBorder = Color(Palette.border)

    // Metin
    static let textPrimary = Color(Palette.textPrimary)
    /// İkincil metin; her yüzeyde ≥4,5:1 (PaletteContrastTests).
    static let secondaryText = Color(Palette.textSecondary)

    // Düğmeler
    static let primaryFill = Color(Palette.primaryFill)
    static let primaryLabel = Color(Palette.primaryText)
    static let secondaryFill = Color(Palette.secondaryFill)
    static let destructiveFill = Color(Palette.destructiveFill)
    static let destructiveLabel = Color(Palette.destructiveText)
    static let focusRing = Color(Palette.focusRing)
    /// Klavye odağı: şeffaf denetimin zemini; dolu düğmelerde odak dolgusu (çizgi yok).
    static let focusTone = Color(Palette.focusTone)
    static let primaryFillFocused = Color(Palette.primaryFillFocused)
    static let secondaryFillFocused = Color(Palette.secondaryFillFocused)
    static let destructiveFillFocused = Color(Palette.destructiveFillFocused)

    // Durum simgeleri
    static let toneGood = Color(Palette.good)
    static let toneWarning = Color(Palette.warning)
    static let toneDanger = Color(Palette.danger)
    static let toneProgress = Color(Palette.progress)

    /// Kart ve grup zemini (eski ad).
    static let groupFill = surface
    /// İnce çerçeve ve ayraç.
    static let hairline = Color(Palette.hairline)

    /// Eski ad: durum simgesi rengi. Sistem rengi yerine belirteçteki karşılığı döner.
    static func statusIcon(_ base: NSColor) -> Color {
        switch base {
        case .systemGreen: return .toneGood
        case .systemOrange, .systemYellow: return .toneWarning
        case .systemRed: return .toneDanger
        case .systemBlue: return .toneProgress
        default: return .secondaryText
        }
    }

    /// Eski ad: belirgin düğme zemini.
    static let prominentFill = primaryFill
}

/// Durum kartının dolu zemin renkleri (SwiftUI karşılığı).
struct CardColors {
    let fill: Color
    let text: Color
    let secondary: Color
    /// Klavye odağı: kart üstündeki şeffaf denetimin zemini ve odaktaki ana düğmenin dolgu/yazısı.
    let focusTone: Color
    let focusButtonFill: Color
    let focusButtonLabel: Color

    init(_ palette: StatusFill) {
        fill = Color(palette.fill)
        text = Color(palette.text)
        secondary = Color(palette.secondary)
        focusTone = Color(palette.focusTone)
        focusButtonFill = Color(palette.focusButtonFill)
        focusButtonLabel = Color(palette.focusButtonText)
    }

    static let good = CardColors(Palette.cardGood)
    static let progress = CardColors(Palette.cardProgress)
    static let neutral = CardColors(Palette.cardNeutral)
    static let danger = CardColors(Palette.cardDanger)
    static let warning = CardColors(Palette.cardWarning)
}

// MARK: Yazı

/// Yazı ölçeği: SF, en küçük 11 pt. Rakamlar sayaçlarda sabit genişlikte.
extension Font {
    /// Pencerelerin büyük başlığı.
    static let windowTitle = Font.system(size: 22, weight: .bold)
    /// Durum kartının başlığı (uzaktan okunur).
    static let statusTitle = Font.system(size: 23, weight: .bold)
    /// Kart altı ve boş durum başlığı.
    static let headline15 = Font.system(size: 15, weight: .semibold)
    /// Grup başlığı.
    static let sectionTitle = Font.system(size: 12, weight: .semibold)
    /// Satır başlığı.
    static let rowTitle = Font.system(size: 13, weight: .medium)
    static let body13 = Font.system(size: 13)
    static let caption12 = Font.system(size: 12)
    static let caption11 = Font.system(size: 11, weight: .medium)
    /// Süre ve sayaç değerleri.
    static let statValue = Font.system(size: 16, weight: .semibold).monospacedDigit()
}

// MARK: Hareket

/// Durum değişimi ≤250 ms ease-out; basma 120 ms. Hareketi Azalt açıksa animasyon yok.
enum Motion {
    static let stateChange = Animation.easeOut(duration: 0.22)
    static let press = Animation.easeOut(duration: 0.12)
}

extension Animation {
    static let quick = Motion.press
}

extension View {
    func quickAnimation<V: Equatable>(_ reduceMotion: Bool, value: V) -> some View {
        animation(reduceMotion ? nil : .quick, value: value)
    }

    /// Durum geçişi (zemin rengi, simge). Hareketi Azalt açıkken anında değişir.
    func stateAnimation<V: Equatable>(_ reduceMotion: Bool, value: V) -> some View {
        animation(reduceMotion ? nil : Motion.stateChange, value: value)
    }
}

enum AppInfo {
    static var version: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.1.0"
    }
}
