import XCTest
@testable import GateGlanceCore

final class CardNoticeTests: XCTestCase {
    func testOnlyHelperUnavailableOffersRetry() {
        XCTAssertTrue(CardNotice.service(.helperUnavailable).isHelperUnavailable)
        let others: [CardNotice] = [
            .service(.notFound), .service(.vaultUnavailable), .service(.externalActive),
            .text("Bağlanılamadı."), .text(VPNServiceError.helperUnavailable.message),
        ]
        for notice in others { XCTAssertFalse(notice.isHelperUnavailable, "\(notice)") }
    }

    func testMessageComesFromTheError() {
        XCTAssertEqual(CardNotice.service(.externalActive).message, VPNServiceError.externalActive.message)
        XCTAssertEqual(CardNotice.text("Düz uyarı.").message, "Düz uyarı.")
    }
}
