import Darwin
import Foundation
import XCTest
@testable import GateGlanceCore
@testable import GateGlanceSSH

/// Çökmüş önceki çalışmanın kalıntıları: yalnız kayıttaki kimliği birebir eşleşen kendi süreçlerimize sinyal gider.
final class SSHProcessCleanupTests: XCTestCase {
    private var sleepers: [ChildProcess] = []

    override func tearDown() async throws {
        for process in sleepers where !process.hasExited { await process.terminate(grace: 1) }
        sleepers = []
    }

    private func sleeper() throws -> ChildProcess {
        let process = try ChildProcess.spawn(path: "/bin/sleep", arguments: ["30"], environment: [:]).process
        sleepers.append(process)
        return process
    }

    private func writeRegistry(_ records: [ProcessRegistry.Record], to path: String, mode: mode_t = 0o600) throws {
        try PrivateFiles.writeAtomically(try JSONEncoder().encode(records), to: path, mode: mode)
        chmod(path, mode)
    }

    func testStartSignalsOnlyExactMatchesAndRemovesStaleFiles() async throws {
        let context = try SSHTestContext()
        addTeardownBlock { await context.cleanup() }
        let layout = context.configuration.layout
        for directory in [layout.base.path, layout.runDirectory, layout.masterDirectory, layout.knownHostsDirectory] {
            try PrivateFiles.ensureDirectory(directory)
        }
        let leftover = try sleeper()
        let reusedPid = try sleeper()
        let otherPath = try sleeper()
        let otherKind = try sleeper()
        var wrongStart = reusedPid.identity
        wrongStart.startMicroseconds += 1  // aynı pid, başka başlangıç: pid yeniden kullanılmış sayılır
        var wrongPath = otherPath.identity
        wrongPath.path = "/usr/bin/ssh"
        try writeRegistry([
            .init(identity: leftover.identity, kind: "ana", path: layout.controlPath(for: UUID())),
            .init(identity: wrongStart, kind: "ana", path: nil),
            .init(identity: wrongPath, kind: "ajan", path: nil),
            .init(identity: otherKind.identity, kind: "yabanci", path: nil),
        ], to: layout.registryPath)

        let staleRun = layout.runFile(alias: "eski")
        let staleMaster = layout.masterDirectory + "/eskisoket"
        let staleKnownHosts = layout.knownHostsDirectory + "/eski"
        let staleAgent = layout.agentDirectory(token: "0123abcd")
        try PrivateFiles.ensureDirectory(staleAgent)
        for path in [staleRun, staleMaster, staleKnownHosts, staleAgent + "/s"] {
            try PrivateFiles.writeAtomically(Data("eski\n".utf8), to: path)
        }

        try await context.manager.start()
        let killed = await eventually(timeout: 3) { leftover.hasExited }
        XCTAssertTrue(killed, "kimliği birebir eşleşen kalıntı sonlandırılır")
        XCTAssertFalse(reusedPid.hasExited, "başlangıç zamanı tutmayan pid'e dokunulmaz")
        XCTAssertFalse(otherPath.hasExited, "yolu tutmayan pid'e dokunulmaz")
        XCTAssertFalse(otherKind.hasExited, "bilinmeyen türdeki kayda dokunulmaz")
        for path in [staleRun, staleMaster, staleKnownHosts, staleAgent] {
            XCTAssertFalse(FileManager.default.fileExists(atPath: path), path)
        }
        let registry = try XCTUnwrap(PrivateFiles.readPrivateFile(layout.registryPath))
        XCTAssertEqual(String(decoding: registry, as: UTF8.self), "[]")
    }

    func testLooseRegistryFileSignalsNothing() async throws {
        let context = try SSHTestContext()
        addTeardownBlock { await context.cleanup() }
        let layout = context.configuration.layout
        try PrivateFiles.ensureDirectory(layout.base.path)
        let process = try sleeper()
        // Başkasının yazabileceği izinle bırakılmış kayıt okunmaz.
        try writeRegistry([.init(identity: process.identity, kind: "ana", path: nil)], to: layout.registryPath, mode: 0o644)
        try await context.manager.start()
        usleep(200_000)
        XCTAssertFalse(process.hasExited)
    }
}
