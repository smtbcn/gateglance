import XCTest
@testable import GateGlanceCore

final class CardPresentationTests: XCTestCase {
    private let first = ProfileEntry(profile: VPNProfile(name: "Bir", host: "a.example.com", username: "u"), hasPassword: true)
    private let second = ProfileEntry(profile: VPNProfile(name: "İki", host: "b.example.com", username: "u"), hasPassword: true)
    private let third = ProfileEntry(profile: VPNProfile(name: "Üç", host: "c.example.com", username: "u"), hasPassword: false)

    // MARK: Kart profili

    func testActiveProfileWins() {
        let chosen = CardPresentation.subject(entries: [first, second, third], active: third.id, lastUsed: second.id)
        XCTAssertEqual(chosen?.id, third.id)
    }

    func testLastUsedWhenNoActive() {
        let chosen = CardPresentation.subject(entries: [first, second, third], active: nil, lastUsed: second.id)
        XCTAssertEqual(chosen?.id, second.id)
    }

    func testFirstWhenNothingElse() {
        XCTAssertEqual(CardPresentation.subject(entries: [first, second], active: nil, lastUsed: nil)?.id, first.id)
    }

    func testStaleLastUsedFallsBackToFirst() {
        let chosen = CardPresentation.subject(entries: [first, second], active: nil, lastUsed: UUID())
        XCTAssertEqual(chosen?.id, first.id)
    }

    func testStaleActiveFallsBackToLastUsed() {
        let chosen = CardPresentation.subject(entries: [first, second], active: UUID(), lastUsed: second.id)
        XCTAssertEqual(chosen?.id, second.id)
    }

    func testEmptyListHasNoSubject() {
        XCTAssertNil(CardPresentation.subject(entries: [], active: nil, lastUsed: nil))
    }

    // MARK: Metin

    private func text(_ state: TunnelState, closeStuck: Bool = false, noResponse: Bool = false, hasPassword: Bool = true) -> CardText {
        CardPresentation.text(
            status: TunnelStatus(state: state, profileID: first.id, closeStuck: closeStuck),
            noResponse: noResponse, hasProfiles: true, hasPassword: hasPassword
        )
    }

    func testBasicTitles() {
        XCTAssertEqual(text(.off).title, "Bağlı değil")
        XCTAssertEqual(text(.connecting).title, "Bağlanıyor…")
        XCTAssertEqual(text(.on(since: Date())).title, "Bağlı")
        XCTAssertEqual(text(.disconnecting).title, "Kapanıyor…")
        XCTAssertEqual(text(.dropped).title, "Koptu")
        XCTAssertNil(text(.off).detail)
        XCTAssertNil(text(.on(since: Date())).detail)
    }

    /// Kendi tüneli açıkken dışarıda başka VPN açıldı: başlık aynı kalır, altında uyarı cümlesi çıkar.
    func testExternalVPNAlongsideOwnTunnelWarnsWithoutChangingTitle() {
        var status = TunnelStatus(state: .on(since: Date()), profileID: first.id)
        status.externalAlongside = true
        let result = CardPresentation.text(status: status, noResponse: false, hasProfiles: true, hasPassword: true)
        XCTAssertEqual(result.title, "Bağlı")
        XCTAssertTrue(result.detail?.contains("GateGlance dışında") == true, "\(String(describing: result.detail))")
        let silent = CardPresentation.text(status: status, noResponse: true, hasProfiles: true, hasPassword: true)
        XCTAssertEqual(silent.title, "Bağlı, yanıt yok")
        XCTAssertTrue(silent.detail?.contains("GateGlance dışında") == true)
    }

    func testPasswordMissing() {
        let result = text(.off, hasPassword: false)
        XCTAssertEqual(result.title, "Şifre kayıtlı değil")
        XCTAssertNotNil(result.detail)
    }

    func testNoResponseAndStuck() {
        XCTAssertEqual(text(.on(since: Date()), noResponse: true).title, "Bağlı, yanıt yok")
        XCTAssertEqual(text(.disconnecting, closeStuck: true).title, "Kapanmıyor")
    }

    func testEmptyList() {
        let result = CardPresentation.text(status: .off, noResponse: false, hasProfiles: false, hasPassword: false)
        XCTAssertEqual(result.title, "VPN profili yok")
    }

    func testWrongPasswordTitleStatesTheStatus() {
        let result = text(.failed(.wrongPassword))
        XCTAssertEqual(result.title, "Şifre kabul edilmedi")
        XCTAssertEqual(result.detail, "Hesap kilitlenmesin diye kendiliğinden yeniden denenmedi.")
    }

    func testEveryFailureHasTitleAndSingleSentenceDetail() {
        let failures: [TunnelFailure] = [
            .wrongPassword, .certificateChanged(old: ["a"], new: "b"), .certificateChanged(old: [], new: "b"),
            .certificateChanged(old: ["a"], new: nil), .certificateChanged(old: [], new: nil),
            .otpRequired, .unreachable, .alreadyRunning, .helperMissing, .other("Ayrıntı."),
        ]
        for failure in failures {
            let result = failure.cardText
            XCTAssertFalse(result.title.isEmpty, "\(failure)")
            XCTAssertFalse(result.title.hasSuffix("."), "başlık cümle değil: \(failure)")
            let detail = result.detail ?? ""
            XCTAssertFalse(detail.isEmpty, "\(failure)")
            // Tek cümle: sonda nokta dışında nokta yok.
            XCTAssertEqual(detail.dropLast().filter { $0 == "." }.count, 0, "\(failure): \(detail)")
        }
    }

    func testCertificateWithoutStoredFingerprintIsNotCalledChange() {
        XCTAssertEqual(TunnelFailure.certificateChanged(old: [], new: "x").cardText.title, "Sertifika doğrulanamadı")
        XCTAssertEqual(TunnelFailure.certificateChanged(old: ["y"], new: "x").cardText.title, "Sertifika değişti")
    }
}
