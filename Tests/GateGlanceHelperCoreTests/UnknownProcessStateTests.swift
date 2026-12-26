import Darwin
import Foundation
import XCTest
@testable import GateGlanceCore
@testable import GateGlanceHelperCore

/// Tarayıcının süzgeci: liste ya da tek süreç okunamazsa "dışarıda VPN yok" denmez.
final class ScannerUnknownStateTests: XCTestCase {
    private func failingList() throws -> [Int32] {
        try SystemExternalScanner.collectPIDs(initialCapacity: 64) { _, _ in -1 }
    }

    func testFailedListThrowsInsteadOfReportingNoVPN() {
        let scanner = SystemExternalScanner(listPIDs: { try self.failingList() }, nameOf: { _ in "openfortivpn" })
        XCTAssertThrowsError(try scanner.externalPIDs())
    }

    /// Listelenip okunmadan ölen süreç VPN değildir; yalnız adı openfortivpn olan sayılır.
    func testProcessThatDiedDuringScanIsSkipped() throws {
        let scanner = SystemExternalScanner(listPIDs: { [0, 10, 11, 12] }, nameOf: { pid in
            switch pid {
            case 10: return nil
            case 11: return "openfortivpn"
            default: return "zsh"
            }
        })
        XCTAssertEqual(try scanner.externalPIDs(), [11])
    }

    /// Var olan ama ne olduğu okunamayan süreç openfortivpn olabilir: tarama başarısız sayılır.
    func testUnreadableProcessMakesTheScanFail() {
        let scanner = SystemExternalScanner(listPIDs: { [10, 11] }, nameOf: { pid in
            if pid == 11 { throw ProcessInspectionError.unreadable }
            return "zsh"
        })
        XCTAssertThrowsError(try scanner.externalPIDs())
    }
}

/// Gerçek süreçlerle (yalnız testin kendi başlattıkları; okuma serbest, sinyal yalnız kendi çocuğuna).
final class RealProcessUnknownStateTests: XCTestCase {
    var root: TestRoot!
    var started: [Process] = []

    override func setUpWithError() throws { root = try TestRoot() }

    override func tearDown() {
        for process in started { TestProcesses.stop(process) }
        XCTAssertEqual(root?.cleanup() ?? [], [])
    }

    /// İkilisi diskten silinmiş (ör. paket güncellemesi) openfortivpn: yol okunamaz ama süreç adıyla yine bulunur.
    func testDeletedBinaryIsStillFoundByProcessName() async throws {
        let directory = root.directory.appendingPathComponent("foreign", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let copy = directory.appendingPathComponent("openfortivpn")
        try FileManager.default.copyItem(at: Fixtures.shared.clientBuild5, to: copy)
        let process = Process()
        process.executableURL = copy
        let output = Pipe()
        process.standardOutput = output
        let ready = ReadyFlag()
        output.fileHandleForReading.readabilityHandler = { handle in
            if String(decoding: handle.availableData, as: UTF8.self).contains("hazır") { ready.set() }
        }
        try process.run()
        started.append(process)
        let pid = process.processIdentifier
        // Açılış bitmeden ikili silinirse süreç ölebilir: fikstürün "hazır" satırı beklenir.
        let running = await eventually { ready.isSet }
        output.fileHandleForReading.readabilityHandler = nil
        XCTAssertTrue(running, "fikstür hazır olmalı")
        XCTAssertNotNil(SystemProcessInspector.path(of: pid))

        try FileManager.default.removeItem(at: copy)
        let pathless = await eventually { SystemProcessInspector.path(of: pid) == nil }
        XCTAssertTrue(pathless, "ön koşul: silinmiş ikilinin yolu okunamamalı")
        XCTAssertTrue(process.isRunning, "ön koşul: süreç yaşıyor")

        let found = try SystemExternalScanner().externalPIDs().contains(pid)
        XCTAssertTrue(found, "yolu okunamayan openfortivpn dışarıdan açık VPN sayılmalı")
        XCTAssertEqual(try SystemExternalScanner.executableName(of: pid), "openfortivpn")
    }

    /// Ölmüş (toplanmış) süreç: hata değil, "yok".
    func testGoneProcessIsNilNotError() throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/true")
        try process.run()
        process.waitUntilExit()
        let pid = process.processIdentifier
        XCTAssertNil(try SystemProcessInspector().identity(of: pid))
        XCTAssertNil(try SystemExternalScanner.executableName(of: pid))
    }

    /// İzin yüzünden okunamayan süreç (root olmayan test, launchd'nin ayrıntısı): "yok" değil, hata.
    func testUnreadableProcessThrowsInsteadOfNil() throws {
        try XCTSkipIf(geteuid() == 0, "root her süreci okuyabilir")
        XCTAssertThrowsError(try SystemProcessInspector().identity(of: 1)) {
            XCTAssertEqual($0 as? ProcessInspectionError, .unreadable)
        }
    }
}

private final class ReadyFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    func set() { lock.lock(); value = true; lock.unlock() }
    var isSet: Bool { lock.lock(); defer { lock.unlock() }; return value }
}
