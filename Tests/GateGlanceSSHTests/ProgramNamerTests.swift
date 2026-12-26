import XCTest
@testable import GateGlanceSSH

/// Program adı seçimi saf bir işlevdir: ssh'tan yukarıya doğru süreç yolları gelir, ad ya da nil döner.
final class ProgramNamerTests: XCTestCase {
    private let ssh = "/usr/bin/ssh"

    private func name(_ upward: [String]) -> String? { ProgramNamer.name(forPaths: [ssh] + upward) }

    func testTerminalAppIsNamedWithoutExtension() {
        XCTAssertEqual(name(["/bin/zsh", "/usr/bin/login", "/System/Applications/Utilities/Terminal.app/Contents/MacOS/Terminal"]), "Terminal")
    }

    func testClaudeDesktopApp() {
        XCTAssertEqual(name(["/bin/zsh", "/Applications/Claude.app/Contents/Helpers/disclaimer"]), "Claude")
        XCTAssertEqual(name(["/Applications/claude.app/Contents/MacOS/Claude"]), "Claude", "büyük küçük harf farkı")
    }

    func testVersionedClaudeCodePathIsClaude() {
        XCTAssertEqual(name(["/bin/zsh", "/Users/biri/.local/share/claude/versions/2.1.0", "/Applications/iTerm.app/Contents/MacOS/iTerm2"]),
                       "Claude", "yapay zeka aracı, daha yukarıdaki terminal uygulamasından önce gelir")
    }

    func testOtherKnownTools() {
        XCTAssertEqual(name(["/opt/homebrew/bin/codex"]), "Codex")
        XCTAssertEqual(name(["/Users/biri/.npm/bin/gemini"]), "Gemini")
        XCTAssertEqual(name(["/Users/biri/.local/bin/cursor-agent"]), "Cursor")
        XCTAssertEqual(name(["/x/codex-aarch64-apple-darwin"]), "Codex", "mimari ekli dosya adı")
    }

    func testNearestToolWinsGoingUp() {
        XCTAssertEqual(name(["/x/codex", "/x/claude"]), "Codex")
    }

    func testOutermostAppInNestedBundle() {
        XCTAssertEqual(name(["/Applications/Editör.app/Contents/Frameworks/Yardımcı.app/Contents/MacOS/Yardımcı"]), "Editör")
    }

    func testFirstAppGoingUpWhenSeveral() {
        XCTAssertEqual(name(["/Applications/A.app/Contents/MacOS/a", "/Applications/B.app/Contents/MacOS/b"]), "A")
    }

    func testTmuxLaunchdAndShellsGiveNoName() {
        XCTAssertNil(name(["/bin/zsh", "/opt/homebrew/bin/tmux", "/sbin/launchd"]))
        XCTAssertNil(ProgramNamer.name(forPaths: []))
    }

    func testToolNameMustBeAWholePathComponent() {
        XCTAssertNil(name(["/Users/biri/claudette/bin/x"]), "kısmi eşleşme sayılmaz")
        XCTAssertNil(name(["/Users/biri/geminis/x"]))
    }

    func testLongAndControlCharacterNamesAreSanitized() {
        let long = String(repeating: "Ş", count: 80)
        XCTAssertEqual(name(["/Applications/\(long).app/Contents/MacOS/x"])?.count, ProgramNamer.maxNameLength)
        XCTAssertEqual(name(["/Applications/Ab\u{07}c\u{1B}[31m.app/Contents/MacOS/x"]), "Abc[31m", "denetim karakterleri atılır")
        XCTAssertEqual(ProgramNamer.sanitize("A\nB\tC\u{202E}D"), "ABCD", "satır sonu, sekme ve yön karakteri atılır")
        XCTAssertNil(ProgramNamer.sanitize(" \u{07} "))
        XCTAssertNil(name(["/Applications/\u{07}.app/Contents/MacOS/x"]), "yalnız denetim karakteri olan ad nil")
    }
}
