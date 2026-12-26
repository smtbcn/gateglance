import XCTest
@testable import GateGlanceCore

final class LogParserTests: XCTestCase {
    private let digest = String(repeating: "ab12", count: 16)

    func testKnownLines() {
        XCTAssertEqual(LogParser.parse("INFO:  Connected to gateway."), .connectedToGateway)
        XCTAssertEqual(LogParser.parse("INFO:  Authenticated."), .authenticated)
        XCTAssertEqual(LogParser.parse("INFO:  Tunnel is up and running."), .tunnelUp)
        XCTAssertEqual(LogParser.parse("INFO:  Closed connection to gateway."), .closedConnection)
        XCTAssertEqual(
            LogParser.parse("ERROR:  Could not authenticate to gateway. Please check the password, client certificate, etc."),
            .authenticationFailed
        )
    }

    func testPrefixIsOptional() {
        XCTAssertEqual(LogParser.parse("Tunnel is up and running."), .tunnelUp)
        XCTAssertEqual(LogParser.parse("  INFO:  Tunnel is up and running.\n"), .tunnelUp)
    }

    func testCertificateFailureWithoutDigestOnSameLine() {
        let line = "ERROR:  Gateway certificate validation failed, and the certificate digest is not in the local whitelist. If you trust it, rerun with:"
        XCTAssertEqual(LogParser.parse(line), .certificateValidationFailed(digest: nil))
    }

    func testCertificateFailureWithDigestOnSameLine() {
        let line = "ERROR:  Gateway certificate validation failed, and the certificate digest is not in the local whitelist. Digest: \(digest.uppercased())"
        XCTAssertEqual(LogParser.parse(line), .certificateValidationFailed(digest: digest))
    }

    func testDigestOnFollowingLines() {
        XCTAssertEqual(LogParser.parse("ERROR:      --trusted-cert \(digest)"), .certificateDigest(digest))
        XCTAssertEqual(LogParser.parse("ERROR:      trusted-cert = \(digest)"), .certificateDigest(digest))
        XCTAssertEqual(LogParser.parse("ERROR:  \tsha256sum \(digest)"), .certificateDigest(digest))
        let colons = stride(from: 0, to: 64, by: 2).map { i -> String in
            let start = digest.index(digest.startIndex, offsetBy: i)
            return String(digest[start..<digest.index(start, offsetBy: 2)])
        }.joined(separator: ":")
        XCTAssertEqual(LogParser.parse("ERROR:  Certificate digest: \(colons)"), .certificateDigest(digest))
    }

    func testDigestMustBeStandalone() {
        XCTAssertNil(LogParser.parse("ERROR:  x\(digest)"))
        XCTAssertNil(LogParser.parse("ERROR:  \(digest)0"))
        XCTAssertNil(LogParser.parse("ERROR:  \(String(digest.dropLast()))"))
        XCTAssertNil(LogParser.parse("ERROR:  \(String(repeating: "g", count: 64))"))
    }

    func testOtpPrompt() {
        XCTAssertEqual(LogParser.parse("ERROR:  Two-factor authentication token needed."), .otpRequested)
    }

    func testUnknownAndEmptyLines() {
        XCTAssertNil(LogParser.parse(""))
        XCTAssertNil(LogParser.parse("INFO:  "))
        XCTAssertNil(LogParser.parse("INFO:  Resolving gateway address."))
        XCTAssertNil(LogParser.parse("DEBUG:  ppp_interface_is_up()"))
    }
}
