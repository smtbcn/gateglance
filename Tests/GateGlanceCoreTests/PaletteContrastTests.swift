import XCTest
@testable import GateGlanceCore

/// Renk belirteçlerinin WCAG AA kontrastı, açık ve koyu temada ayrı ayrı hesaplanır.
final class PaletteContrastTests: XCTestCase {
    // MARK: Hesap doğruluğu (bilinen değerler)

    func testContrastFormulaMatchesKnownValues() {
        let white = PaletteColor(hex: 0xFFFFFF), black = PaletteColor(hex: 0x000000)
        XCTAssertEqual(white.contrast(with: black), 21, accuracy: 0.001)
        XCTAssertEqual(white.contrast(with: white), 1, accuracy: 0.001)
        // Simetrik.
        XCTAssertEqual(black.contrast(with: white), white.contrast(with: black), accuracy: 0.0001)
        // #767676 beyaz üstünde AA sınırının hemen üstündedir (≈4,54).
        XCTAssertEqual(PaletteColor(hex: 0x767676).contrast(with: white), 4.54, accuracy: 0.01)
        // #777777 sınırın altında kalır (≈4,48).
        XCTAssertLessThan(PaletteColor(hex: 0x777777).contrast(with: white), 4.5)
    }

    func testAlphaCompositing() {
        let white = PaletteColor(hex: 0xFFFFFF), black = PaletteColor(hex: 0x000000)
        let half = white.over(black, alpha: 0.5)
        XCTAssertEqual(half.red, 0.5, accuracy: 0.0001)
        XCTAssertEqual(white.over(black, alpha: 1), white)
        XCTAssertEqual(white.over(black, alpha: 0), black)
        // Saydam ön plan kontrastı düşürür.
        XCTAssertLessThan(white.over(black, alpha: 0.5).contrast(with: black), white.contrast(with: black))
    }

    func testHexDescriptionRoundTrips() {
        XCTAssertEqual(PaletteColor(hex: 0x15803D).description, "#15803D")
    }

    // MARK: Belirteçler

    func testEveryPairMeetsMinimumInBothThemes() {
        let requirements = Palette.contrastRequirements
        XCTAssertGreaterThan(requirements.count, 40)
        for requirement in requirements {
            for appearance in PaletteAppearance.allCases {
                let ratio = requirement.ratio(appearance)
                XCTAssertGreaterThanOrEqual(
                    ratio, requirement.minimum,
                    "\(requirement.name) (\(appearance.rawValue)): \(String(format: "%.2f", ratio)) < \(requirement.minimum)"
                )
            }
        }
    }

    /// Durum kartında başlık ve profil adı normal metin eşiğini (4,5) iki temada da geçmeli.
    func testStatusCardTextIsReadableOnEveryFill() {
        for card in Palette.cardFills {
            for appearance in PaletteAppearance.allCases {
                let fill = card.fill.fill[appearance]
                XCTAssertGreaterThanOrEqual(card.fill.text[appearance].contrast(with: fill), 4.5, "\(card.name) başlık \(appearance)")
                XCTAssertGreaterThanOrEqual(card.fill.secondary[appearance].contrast(with: fill), 4.5, "\(card.name) ikincil \(appearance)")
            }
        }
    }

    /// Bağlı kartı koyu temada açık temadakinden parlak olmalı (koyu panelde sönük durmasın), yine de beyaz yazıyla AA.
    func testConnectedCardIsBrighterInDarkTheme() {
        let fill = Palette.cardGood.fill
        XCTAssertGreaterThan(fill.dark.relativeLuminance, fill.light.relativeLuminance)
        XCTAssertGreaterThanOrEqual(PaletteColor(hex: 0xFFFFFF).contrast(with: fill.dark), 4.5)
    }

    /// Durumlar renkle de ayrışır: kart zeminleri birbirinden farklıdır.
    func testCardFillsAreDistinct() {
        for appearance in PaletteAppearance.allCases {
            let fills = Palette.cardFills.map { $0.fill.fill[appearance].description }
            XCTAssertEqual(Set(fills).count, fills.count, "\(appearance): \(fills)")
        }
    }

    /// Sistem ikincil rengi açık temada 4,5'in altında kalıyordu; yeni ikincil metin her yüzeyde geçer.
    func testSecondaryTextOnEverySurface() {
        for surface in [Palette.canvas, Palette.surface, Palette.surfaceHover] {
            for appearance in PaletteAppearance.allCases {
                XCTAssertGreaterThanOrEqual(Palette.textSecondary[appearance].contrast(with: surface[appearance]), 4.5)
            }
        }
    }
}
