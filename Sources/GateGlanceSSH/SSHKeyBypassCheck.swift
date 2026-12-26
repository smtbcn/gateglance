import Darwin
import Foundation

/// "Anahtarla atlanabilir" denetimi: verilen ssh_config'te bu sunucunun adresine (ya da o adrese giden bir takma ada)
/// ve kullanıcısına `IdentityFile` veren, dosyası da duran bir blok var mı.
///
/// Salt okumadır ve hiçbir komut çalıştırmaz: `ssh -G` kullanılmaz, çünkü `Match exec` komutlarını çalıştırır. Bunun
/// yerine küçük bir ayrıştırıcı blokları değerlendirir; değerlendirilemeyen koşullar (`Match exec`, `localnetwork`...)
/// "uyabilir" sayılır (uyarı tarafında yanılmak daha güvenli). ssh'ın varsayılan olarak denediği `<ev>/.ssh/id_*`
/// özel anahtar dosyalarının varlığı da sayılır (yalnız `stat`; içerik okunmaz, `.pub` sayılmaz). Ajandaki anahtarlar
/// sayılmaz. Sonuç yalnız bool'dur; yol ya da değer döndürülmez, günlüğe yazılmaz.
public enum SSHKeyBypassCheck {
    public static func hasUsableKey(
        configPath: String, host: String, port: Int, username: String, homeDirectory: String,
        localUser: String = NSUserName()
    ) -> Bool {
        let context = Context(host: host.lowercased(), port: port, username: username, home: homeDirectory, localUser: localUser)
        var blocks: [Block] = []
        var visited = 0
        parse(file: configPath, context: context, depth: 0, visited: &visited, into: &blocks)

        // Bu adrese HostName veren blokların düz (joker içermeyen) adları da aday ad sayılır.
        var candidates: Set<String> = [context.host]
        for block in blocks {
            guard case .host(let patterns) = block.condition,
                  block.values("hostname").contains(where: { $0.lowercased() == context.host }) else { continue }
            for pattern in patterns where !pattern.hasPrefix("!") && !pattern.contains("*") && !pattern.contains("?") {
                candidates.insert(pattern.lowercased())
            }
        }

        for block in blocks {
            let identities = block.values("identityfile").filter { $0.lowercased() != "none" }
            guard !identities.isEmpty, block.mayApply(candidates: candidates, context: context) else { continue }
            if let user = block.values("user").first, user != username { continue }
            for identity in identities where identityExists(identity, context: context) { return true }
        }
        return defaultIdentityExists(home: homeDirectory)
    }

    /// ssh'ın `IdentityFile` verilmediğinde denediği özel anahtar dosya adları.
    static let defaultIdentityNames = ["id_rsa", "id_dsa", "id_ecdsa", "id_ecdsa_sk", "id_ed25519", "id_ed25519_sk", "id_xmss"]

    private static func defaultIdentityExists(home: String) -> Bool {
        defaultIdentityNames.contains { name in
            var info = stat()
            return stat(home + "/.ssh/" + name, &info) == 0 && (info.st_mode & S_IFMT) == S_IFREG
        }
    }

    struct Context {
        var host: String
        var port: Int
        var username: String
        var home: String
        var localUser: String
    }

    enum Condition {
        case global
        case host([String])
        case match([String])
    }

    struct Block {
        var condition: Condition
        var directives: [(key: String, values: [String])] = []

        func values(_ key: String) -> [String] {
            directives.filter { $0.key == key }.compactMap { $0.values.first }
        }

        func mayApply(candidates: Set<String>, context: Context) -> Bool {
            switch condition {
            case .global:
                return true
            case .host(let patterns):
                return candidates.contains { SSHKeyBypassCheck.matchesList(patterns, $0) }
            case .match(let arguments):
                return SSHKeyBypassCheck.evaluateMatch(arguments, candidates: candidates, context: context)
            }
        }
    }

    // MARK: Ayrıştırma

    private static func parse(file: String, context: Context, depth: Int, visited: inout Int, into blocks: inout [Block]) {
        guard depth <= 8, visited < 64, let data = try? PrivateFiles.readFile(file, maxBytes: 1 << 20, followSymlinks: true) else { return }
        visited += 1
        if blocks.isEmpty { blocks.append(Block(condition: .global)) }
        let text = String(decoding: data, as: UTF8.self)
        for rawLine in text.split(omittingEmptySubsequences: true, whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty, !line.hasPrefix("#") else { continue }
            let (keyword, arguments) = split(line)
            guard !keyword.isEmpty else { continue }
            switch keyword {
            case "host":
                blocks.append(Block(condition: .host(arguments)))
            case "match":
                blocks.append(Block(condition: .match(arguments)))
            case "include":
                for pattern in arguments {
                    for path in expandInclude(pattern, context: context) {
                        // Dahil edilen dosyadaki Host/Match blokları kendi kapsamındadır; sonrası çağıran bloğa döner.
                        let outer = blocks.last?.condition ?? .global
                        parse(file: path, context: context, depth: depth + 1, visited: &visited, into: &blocks)
                        blocks.append(Block(condition: outer))
                    }
                }
            default:
                blocks[blocks.count - 1].directives.append((keyword, arguments))
            }
        }
    }

    /// Anahtar sözcük (küçük harf) ve argümanlar; `=` ayırıcısı ve çift tırnak desteklenir.
    static func split(_ line: String) -> (String, [String]) {
        var keyword = ""
        var index = line.startIndex
        while index < line.endIndex, !line[index].isWhitespace, line[index] != "=" {
            keyword.append(line[index])
            index = line.index(after: index)
        }
        var rest = String(line[index...]).trimmingCharacters(in: .whitespaces)
        if rest.hasPrefix("=") { rest = String(rest.dropFirst()).trimmingCharacters(in: .whitespaces) }
        var arguments: [String] = []
        var current = ""
        var quoted = false
        var hasToken = false
        for character in rest {
            if character == "\"" {
                quoted.toggle()
                hasToken = true
            } else if character.isWhitespace, !quoted {
                if hasToken { arguments.append(current) }
                current = ""
                hasToken = false
            } else {
                current.append(character)
                hasToken = true
            }
        }
        if hasToken { arguments.append(current) }
        return (keyword.lowercased(), arguments)
    }

    private static func expandInclude(_ pattern: String, context: Context) -> [String] {
        var path = expandTokens(pattern, context: context) ?? pattern
        if !path.hasPrefix("/") { path = context.home + "/.ssh/" + path }
        var result = glob_t()
        defer { globfree(&result) }
        guard glob(path, 0, nil, &result) == 0 else { return [] }
        return (0..<Int(result.gl_pathc)).compactMap { index in result.gl_pathv[index].map { String(cString: $0) } }
    }

    // MARK: Değerlendirme

    /// ssh desen listesi: virgülle ayrılmış, `!` olumsuzlar. Olumsuz desen eşleşirse liste eşleşmez.
    static func matchesList(_ patterns: [String], _ name: String) -> Bool {
        var matched = false
        for entry in patterns.flatMap({ $0.split(separator: ",").map(String.init) }) {
            if entry.hasPrefix("!") {
                if wildcard(String(entry.dropFirst()).lowercased(), name) { return false }
            } else if wildcard(entry.lowercased(), name) {
                matched = true
            }
        }
        return matched
    }

    static func wildcard(_ pattern: String, _ text: String) -> Bool {
        fnmatch(pattern, text, 0) == 0
    }

    /// Bilinen ölçütler değerlendirilir; diğerleri (exec, localnetwork, canonical, final, tagged...) uyabilir sayılır.
    private static func evaluateMatch(_ arguments: [String], candidates: Set<String>, context: Context) -> Bool {
        var index = 0
        while index < arguments.count {
            var criterion = arguments[index].lowercased()
            let negated = criterion.hasPrefix("!")
            if negated { criterion.removeFirst() }
            if criterion == "all" || criterion == "canonical" || criterion == "final" {
                index += 1
                continue
            }
            guard index + 1 < arguments.count else { return true }
            let value = [arguments[index + 1]]
            index += 2
            let result: Bool?
            switch criterion {
            case "host", "originalhost": result = candidates.contains { matchesList(value, $0) }
            case "user": result = matchesList(value, context.username.lowercased())
            case "localuser": result = matchesList(value, context.localUser.lowercased())
            default: result = nil  // exec ve diğerleri çalıştırılmaz
            }
            if let result, result == negated { return false }
        }
        return true
    }

    private static func identityExists(_ value: String, context: Context) -> Bool {
        guard var path = expandTokens(value, context: context) else { return true }  // açılamayan belirteç: uyabilir
        if !path.hasPrefix("/") { path = context.home + "/" + path }
        var info = stat()
        return stat(path, &info) == 0 && (info.st_mode & S_IFMT) == S_IFREG
    }

    /// `~`, `%d`, `%u`, `%h`, `%n`, `%r`, `%p`, `%%`. Başka belirteç varsa nil.
    private static func expandTokens(_ value: String, context: Context) -> String? {
        var text = value
        if text == "~" { text = context.home } else if text.hasPrefix("~/") { text = context.home + text.dropFirst() }
        var result = ""
        var iterator = text.makeIterator()
        while let character = iterator.next() {
            guard character == "%" else {
                result.append(character)
                continue
            }
            switch iterator.next() {
            case "%": result.append("%")
            case "d": result += context.home
            case "u": result += context.localUser
            case "h", "n": result += context.host
            case "r": result += context.username
            case "p": result += String(context.port)
            default: return nil
            }
        }
        return result
    }
}
