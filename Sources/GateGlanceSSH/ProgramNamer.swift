import Darwin
import Foundation

/// Bir `ssh` sürecini başlatan programın adı. Ad yalnız bilgi içindir: spoof edilebilir ve hiçbir erişim kararında,
/// engelde ya da izinde kullanılmaz. Tam yol saklanmaz ve yazılmaz; yalnız ad taşınır.
enum ProgramNamer {
    /// Tanınan yapay zeka araçları: yoldaki bir bileşen (klasör ya da dosya adı) anahtarla eşleşirse ad.
    /// Claude Code'un `.../claude/versions/<sürüm>` yolu da "claude" bileşeni taşıdığı için tanınır.
    private static let knownTools: [(key: String, name: String)] = [
        ("claude", "Claude"), ("codex", "Codex"), ("gemini", "Gemini"), ("cursor-agent", "Cursor"),
    ]
    static let maxNameLength = 40

    /// `paths`: `ssh`ın kendisinden başlayıp yukarıya doğru süreç yolları (ssh, ebeveyni, onun ebeveyni...).
    /// Yukarı çıkarken önce bilinen yapay zeka aracı, yoksa ilk `.app` paketi (en dıştaki), yoksa nil.
    static func name(forPaths paths: [String]) -> String? {
        for path in paths {
            if let tool = knownTool(in: path) { return tool }
        }
        for path in paths {
            if let app = outermostApp(in: path) { return sanitize(app) }
        }
        return nil
    }

    private static func knownTool(in path: String) -> String? {
        let components = path.split(separator: "/", omittingEmptySubsequences: true).map { $0.lowercased() }
        for (key, name) in knownTools where components.contains(key) { return name }
        // Dosya adı sürüm ya da mimari eki taşıyabilir (ör. "codex-aarch64-apple-darwin").
        if let last = components.last {
            for (key, name) in knownTools where last.hasPrefix(key + "-") && key != "cursor-agent" { return name }
        }
        return nil
    }

    /// Yoldaki en dıştaki `.app` bileşeninin adı (".app" atılır). "claude" her zaman "Claude" yazılır.
    private static func outermostApp(in path: String) -> String? {
        for component in path.split(separator: "/", omittingEmptySubsequences: true) {
            guard component.lowercased().hasSuffix(".app") else { continue }
            let name = String(component.dropLast(4))
            guard !name.isEmpty else { continue }
            return name.lowercased() == "claude" ? "Claude" : name
        }
        return nil
    }

    /// Denetim ve biçim karakterlerini atar, kırpar, en çok 40 karakter. Boşsa nil.
    static func sanitize(_ text: String) -> String? {
        let cleaned = String(String.UnicodeScalarView(text.unicodeScalars.filter { scalar in
            switch scalar.properties.generalCategory {
            case .control, .format, .lineSeparator, .paragraphSeparator, .surrogate, .privateUse, .unassigned: return false
            default: return true
            }
        })).trimmingCharacters(in: .whitespaces)
        guard !cleaned.isEmpty else { return nil }
        return String(cleaned.prefix(maxNameLength))
    }
}

/// Süreç ağacında gezinme (yalnız `proc_pidinfo` ve `proc_pidpath`; komut satırı okunmaz).
enum ProgramProbe {
    /// `ssh`ı bulmak için en çok kaç ebeveyn çıkılır (hazirla'yı `ssh -> sh -c -> gg-ssh` zinciri çağırır).
    static let sshSearchSteps = 4
    /// `ssh`tan yukarıya en çok kaç ebeveyn okunur.
    static let nameSearchSteps = 16

    static func parentPID(of pid: Int32) -> Int32? {
        guard pid > 1 else { return nil }
        var info = proc_bsdshortinfo()
        let size = Int32(MemoryLayout<proc_bsdshortinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDT_SHORTBSDINFO, 0, &info, size) == size, info.pbsi_ppid > 1 else { return nil }
        return Int32(info.pbsi_ppid)
    }

    static func executablePath(of pid: Int32) -> String? {
        var buffer = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        guard proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0 else { return nil }
        return String(cString: buffer)
    }

    /// `pid`den (dahil) en çok `sshSearchSteps` ebeveyn yukarıya çıkıp yolunun son bileşeni `ssh` olan ilk süreci bulur.
    /// Bulunamazsa nil: giriş olduğu gibi sürer. Birkaç engelsiz `proc_pidinfo` çağrısıdır.
    static func findSSH(startingAt pid: Int32) -> SSHProcessIdentity? {
        var current = pid
        for _ in 0...sshSearchSteps {
            if let path = executablePath(of: current), (path as NSString).lastPathComponent == "ssh",
               let identity = ProcessInfoReader.identity(of: current) {
                return identity
            }
            guard let parent = parentPID(of: current) else { return nil }
            current = parent
        }
        return nil
    }

    /// `ssh`tan yukarıya süreç yolları (ssh dahil). Ebeveyn zinciri kimlik değiştirirse (pid yeniden kullanımı) kesilir.
    static func chainPaths(from ssh: SSHProcessIdentity) -> [String] {
        guard let live = ProcessInfoReader.identity(of: ssh.pid), live.sameStart(as: ssh) else { return [] }
        var paths = [live.path]
        var seen: Set<Int32> = [ssh.pid]
        var current = ssh.pid
        for _ in 0..<nameSearchSteps {
            guard let parent = parentPID(of: current), !seen.contains(parent) else { break }
            seen.insert(parent)
            if let path = executablePath(of: parent) { paths.append(path) }
            current = parent
        }
        return paths
    }

    /// `ssh`ı başlatan programın adı; bulunamazsa nil.
    static func programName(for ssh: SSHProcessIdentity) -> String? {
        ProgramNamer.name(forPaths: chainPaths(from: ssh))
    }
}
