import Foundation

/// sRGB renk (0...1 kanal). Görünüm katmanı (Theme.swift) bunları dinamik sistem rengine çevirir; değerler burada
/// durur ki WCAG kontrastı AppKit olmadan test edilebilsin.
public struct PaletteColor: Equatable, Sendable, CustomStringConvertible {
    public let red: Double
    public let green: Double
    public let blue: Double

    public init(hex: UInt32) {
        red = Double((hex >> 16) & 0xFF) / 255
        green = Double((hex >> 8) & 0xFF) / 255
        blue = Double(hex & 0xFF) / 255
    }

    public init(red: Double, green: Double, blue: Double) {
        self.red = red
        self.green = green
        self.blue = blue
    }

    /// Bu rengi `alpha` saydamlıkla `background` üstüne koyunca görünen renk.
    public func over(_ background: PaletteColor, alpha: Double) -> PaletteColor {
        PaletteColor(
            red: red * alpha + background.red * (1 - alpha),
            green: green * alpha + background.green * (1 - alpha),
            blue: blue * alpha + background.blue * (1 - alpha)
        )
    }

    /// WCAG 2.x göreli parlaklık.
    public var relativeLuminance: Double {
        func channel(_ value: Double) -> Double {
            value <= 0.03928 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * channel(red) + 0.7152 * channel(green) + 0.0722 * channel(blue)
    }

    /// WCAG kontrast oranı (1...21).
    public func contrast(with other: PaletteColor) -> Double {
        let a = relativeLuminance, b = other.relativeLuminance
        return (max(a, b) + 0.05) / (min(a, b) + 0.05)
    }

    public var description: String {
        String(format: "#%02X%02X%02X", Int((red * 255).rounded()), Int((green * 255).rounded()), Int((blue * 255).rounded()))
    }
}

public enum PaletteAppearance: String, CaseIterable, Sendable {
    case light, dark
}

/// Açık ve koyu temadaki karşılıkları.
public struct ThemedColor: Equatable, Sendable {
    public let light: PaletteColor
    public let dark: PaletteColor

    public init(light: UInt32, dark: UInt32) {
        self.light = PaletteColor(hex: light)
        self.dark = PaletteColor(hex: dark)
    }

    public init(_ both: UInt32) {
        self.init(light: both, dark: both)
    }

    public init(light: PaletteColor, dark: PaletteColor) {
        self.light = light
        self.dark = dark
    }

    public subscript(_ appearance: PaletteAppearance) -> PaletteColor {
        appearance == .light ? light : dark
    }
}

/// Durum kartının dolu zemini ve üstündeki yazı renkleri.
public struct StatusFill: Equatable, Sendable {
    public let fill: ThemedColor
    /// Başlık ve değerler.
    public let text: ThemedColor
    /// Profil adı ve küçük etiketler.
    public let secondary: ThemedColor
}

extension StatusFill {
    /// Kart üstünde klavye odağındaki şeffaf denetimin (anahtar alanı, "Düzenle", ikincil düğme) zemini. Kart rengini
    /// yazıdan uzaklaştırır: beyaz yazılı kartta koyulaşır, koyu yazılı (kehribar) kartta açılır; yazı kontrastı artar.
    public var focusTone: ThemedColor {
        ThemedColor(light: shifted(fill, .light, alpha: 0.36, lightTextAlpha: 0.45), dark: shifted(fill, .dark, alpha: 0.36, lightTextAlpha: 0.45))
    }

    /// Kart üstündeki ana düğme (yazı renginde dolgu) odaktayken: dolguya %12 kart rengi karışır.
    public var focusButtonFill: ThemedColor {
        ThemedColor(light: fill.light.over(text.light, alpha: 0.12), dark: fill.dark.over(text.dark, alpha: 0.12))
    }

    /// Odaktaki ana düğmenin yazısı: kart rengi, tonlanan dolguya karşı kontrastı korumak için yazıdan uzaklaşır.
    public var focusButtonText: ThemedColor {
        ThemedColor(light: shifted(fill, .light, alpha: 0.3, lightTextAlpha: 0.5), dark: shifted(fill, .dark, alpha: 0.3, lightTextAlpha: 0.5))
    }

    /// Yazı açık renkse siyahla koyulaştırır, koyuysa beyazla açar.
    private func shifted(_ color: ThemedColor, _ appearance: PaletteAppearance, alpha: Double, lightTextAlpha: Double) -> PaletteColor {
        let base = color[appearance]
        if text[appearance].relativeLuminance > 0.5 {
            return PaletteColor(hex: 0x000000).over(base, alpha: alpha)
        }
        return PaletteColor(hex: 0xFFFFFF).over(base, alpha: lightTextAlpha)
    }
}

/// Uygulamanın renk belirteçleri. Kaynak: koyu lacivert yüzeyler + "bağlı yeşili". Gradyan, parıltı, cam yok.
/// Her metin/zemin çifti `contrastRequirements` içinde listelenir ve testte iki temada ölçülür.
public enum Palette {
    // MARK: Yüzeyler

    /// Panel ve pencere zemini.
    public static let canvas = ThemedColor(light: 0xF1F5F9, dark: 0x0F172A)
    /// Grup ve kart yüzeyi.
    public static let surface = ThemedColor(light: 0xFFFFFF, dark: 0x192134)
    /// Üzerine gelinen ya da basılan satır.
    public static let surfaceHover = ThemedColor(light: 0xEEF2F7, dark: 0x222C42)
    /// İnce ayraç.
    public static let hairline = ThemedColor(light: 0xE2E8F0, dark: 0x2A3550)
    /// Denetim çerçevesi (ikincil düğme, seçim kartı).
    public static let border = ThemedColor(light: 0xCBD5E1, dark: 0x3B4866)

    // MARK: Metin

    public static let textPrimary = ThemedColor(light: 0x0F172A, dark: 0xF1F5F9)
    public static let textSecondary = ThemedColor(light: 0x475569, dark: 0x9FADC2)

    // MARK: Düğmeler

    /// Ana düğme: açık temada derin yeşil + beyaz, koyu temada parlak yeşil + koyu yazı.
    public static let primaryFill = ThemedColor(light: 0x15803D, dark: 0x22C55E)
    public static let primaryText = ThemedColor(light: 0xFFFFFF, dark: 0x052E16)
    public static let secondaryFill = ThemedColor(light: 0xE2E8F0, dark: 0x2A3550)
    public static let secondaryText = textPrimary
    public static let destructiveFill = ThemedColor(light: 0xB91C1C, dark: 0xDC2626)
    public static let destructiveText = ThemedColor(0xFFFFFF)
    /// Eski ad: odak artık çizgiyle çizilmez (bkz. `focusTone`). Yeni kod kullanmaz.
    public static let focusRing = ThemedColor(light: 0x2563EB, dark: 0x60A5FA)

    // MARK: Klavye odağı (çizgi yok, zemin tonu)

    /// Klavyeyle gezinirken odaktaki şeffaf denetimin (satır, yazılı düğme, simge, anahtar alanı) zemini. Hafif mavi:
    /// içindeki birincil ve ikincil metin AA'yı korur. Yüzeyden parlaklık ayrımı ~1,3-1,7:1; 3:1 ayrım ile ikincil
    /// metnin 4,5:1'i aynı tonda sağlanamıyor. Ayrımı griden maviye geçen renk tonu taşır.
    public static let focusTone = ThemedColor(light: 0xBFDBFE, dark: 0x1E3A8A)
    /// Odaktaki dolu düğmelerin dolgusu: yazıdan uzaklaşan ton, yazı kontrastı artar.
    public static let primaryFillFocused = ThemedColor(light: 0x14532D, dark: 0x86EFAC)
    public static let secondaryFillFocused = ThemedColor(light: 0x93C5FD, dark: 0x1D4ED8)
    public static let destructiveFillFocused = ThemedColor(light: 0x7F1D1D, dark: 0x7F1D1D)

    // MARK: Durum simgeleri (nötr yüzey üstünde, ≥3:1)

    public static let good = ThemedColor(light: 0x15803D, dark: 0x22C55E)
    public static let warning = ThemedColor(light: 0xB45309, dark: 0xF59E0B)
    public static let danger = ThemedColor(light: 0xDC2626, dark: 0xF87171)
    public static let progress = ThemedColor(light: 0x2563EB, dark: 0x60A5FA)

    // MARK: Anahtar (nötr yüzey üstünde)

    public static let switchOffTrack = ThemedColor(light: 0x64748B, dark: 0x74859D)
    public static let switchOnTrack = ThemedColor(light: 0x15803D, dark: 0x22C55E)

    // MARK: Durum kartı zeminleri (dolu renk)

    /// Bağlı: derin yeşil; koyu temada biraz daha parlak.
    public static let cardGood = StatusFill(
        fill: ThemedColor(light: 0x166534, dark: 0x15803D),
        text: ThemedColor(0xFFFFFF),
        secondary: ThemedColor(light: 0xDCFCE7, dark: 0xF0FDF4)
    )
    /// Bağlanıyor / kapanıyor: derin mavi.
    public static let cardProgress = StatusFill(
        fill: ThemedColor(light: 0x1D4ED8, dark: 0x2563EB),
        text: ThemedColor(0xFFFFFF),
        secondary: ThemedColor(light: 0xDBEAFE, dark: 0xEFF6FF)
    )
    /// Kapalı: lacivert-gri koyu yüzey (koyu temada panelden açık ton).
    public static let cardNeutral = StatusFill(
        fill: ThemedColor(light: 0x334155, dark: 0x36445C),
        text: ThemedColor(0xFFFFFF),
        secondary: ThemedColor(0xCBD5E1)
    )
    /// Hata, kopma: derin kırmızı.
    public static let cardDanger = StatusFill(
        fill: ThemedColor(light: 0xB91C1C, dark: 0xC81E1E),
        text: ThemedColor(0xFFFFFF),
        secondary: ThemedColor(0xFEE2E2)
    )
    /// Dışarıdan açık, yanıt yok, kapanmadı: kehribar; yazı koyu.
    public static let cardWarning = StatusFill(
        fill: ThemedColor(light: 0xF59E0B, dark: 0xFBBF24),
        text: ThemedColor(0x1C1305),
        secondary: ThemedColor(0x4A3606)
    )

    public static let cardFills: [(name: String, fill: StatusFill)] = [
        ("bağlı", cardGood), ("bağlanıyor", cardProgress), ("kapalı", cardNeutral), ("hata", cardDanger), ("uyarı", cardWarning),
    ]

    // MARK: Kontrast gereksinimleri

    /// Metin ya da simge rengi, zemini ve gereken en düşük oran (normal metin 4,5; büyük metin ve simge 3).
    public struct ContrastRequirement: Sendable {
        public let name: String
        public let foreground: ThemedColor
        public let background: ThemedColor
        public let minimum: Double
        /// Ön plan bu saydamlıkla çizilir (1: opak).
        public let alpha: Double

        public init(_ name: String, _ foreground: ThemedColor, on background: ThemedColor, minimum: Double, alpha: Double = 1) {
            self.name = name
            self.foreground = foreground
            self.background = background
            self.minimum = minimum
            self.alpha = alpha
        }

        public func ratio(_ appearance: PaletteAppearance) -> Double {
            let bg = background[appearance]
            return foreground[appearance].over(bg, alpha: alpha).contrast(with: bg)
        }
    }

    public static var contrastRequirements: [ContrastRequirement] {
        var list: [ContrastRequirement] = []
        for background in [("zemin", canvas), ("yüzey", surface), ("satır üstü", surfaceHover)] {
            list.append(.init("birincil metin / \(background.0)", textPrimary, on: background.1, minimum: 4.5))
            list.append(.init("ikincil metin / \(background.0)", textSecondary, on: background.1, minimum: 4.5))
            for icon in [("yeşil", good), ("turuncu", warning), ("kırmızı", danger), ("mavi", progress)] {
                list.append(.init("\(icon.0) simge / \(background.0)", icon.1, on: background.1, minimum: 3))
            }
            list.append(.init("anahtar kapalı izi / \(background.0)", switchOffTrack, on: background.1, minimum: 3))
            list.append(.init("anahtar açık izi / \(background.0)", switchOnTrack, on: background.1, minimum: 3))
        }
        list.append(.init("ana düğme yazısı", primaryText, on: primaryFill, minimum: 4.5))
        list.append(.init("ikincil düğme yazısı", secondaryText, on: secondaryFill, minimum: 4.5))
        list.append(.init("yıkıcı düğme yazısı", destructiveText, on: destructiveFill, minimum: 4.5))
        // Klavye odağı: odaktaki denetimin içindeki yazı okunur kalır.
        for text in [("birincil", textPrimary), ("ikincil", textSecondary)] {
            list.append(.init("\(text.0) metin / odak tonu", text.1, on: focusTone, minimum: 4.5))
        }
        list.append(.init("odaktaki ana düğme yazısı", primaryText, on: primaryFillFocused, minimum: 4.5))
        list.append(.init("odaktaki ikincil düğme yazısı", secondaryText, on: secondaryFillFocused, minimum: 4.5))
        list.append(.init("odaktaki yıkıcı düğme yazısı", destructiveText, on: destructiveFillFocused, minimum: 4.5))
        list.append(.init("ana düğme / yüzey", primaryFill, on: surface, minimum: 3))
        list.append(.init("yıkıcı düğme / yüzey", destructiveFill, on: surface, minimum: 3))
        for card in cardFills {
            list.append(.init("\(card.name) kartı başlık", card.fill.text, on: card.fill.fill, minimum: 4.5))
            list.append(.init("\(card.name) kartı ikincil", card.fill.secondary, on: card.fill.fill, minimum: 4.5))
            // Kart üstündeki düğme: yazı rengi zeminli dolgu, kart renginde yazı.
            list.append(.init("\(card.name) kartı düğme yazısı", card.fill.fill, on: card.fill.text, minimum: 4.5))
            // Kapalı anahtarın çerçevesi kart rengi üstünde.
            list.append(.init("\(card.name) kartı anahtar çerçevesi", card.fill.text, on: card.fill.fill, minimum: 3, alpha: 0.75))
            // Kart üstünde klavye odağı.
            list.append(.init("\(card.name) kartı odak tonunda yazı", card.fill.text, on: card.fill.focusTone, minimum: 4.5))
            list.append(.init("\(card.name) kartı odaktaki düğme yazısı", card.fill.focusButtonText, on: card.fill.focusButtonFill, minimum: 4.5))
            // Kart, panel zemininden ayrışmalı. Kart bir denetim değil büyük bir yüzeydir; ayrımı yazı da taşır.
            list.append(.init("\(card.name) kartı / zemin", card.fill.fill, on: canvas, minimum: 1.6))
        }
        return list
    }
}
