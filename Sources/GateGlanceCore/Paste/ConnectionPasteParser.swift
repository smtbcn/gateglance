// Yapıştırılan bağlantı bilgisini (ssh komutu, ~/.ssh/config bloğu, etiketli satırlar, özel anahtar, openfortivpn
// ayarı) alanlara ayırır. Saf işlevdir: ağa, diske, panoya ve kayda dokunmaz; metni hiçbir yere yazmaz.
// Süre girdiyle doğru orantılıdır: düzenli ifade ve geri izleme yoktur, her tarama ileri doğru tek geçiştir.

// MARK: - Sonuç tipleri

/// Metinden okunan tek değer. `isCertain == false`: arayüz değeri doldurur, kullanıcıya kontrol ettirir.
/// Değer açıklama, döküm ve yansımada görünmez (şifre taşıyabilir). Codable değildir.
public struct PastedValue<T: Equatable & Sendable>: Equatable, Sendable {
    public var value: T
    public var isCertain: Bool

    public init(value: T, isCertain: Bool) {
        self.value = value
        self.isCertain = isCertain
    }
}

extension PastedValue: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    public var description: String { isCertain ? "‹gizli›" : "‹gizli, emin değil›" }
    public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: ["isCertain": isCertain], displayStyle: .struct) }
}

/// SSH sunucusu için okunanlar. Şifre, özel anahtar ve anahtar parolası açıklamada görünmez. Codable değildir.
public struct PastedServer: Equatable, Sendable {
    /// Yalnız metinde ad varsa: ssh ayar dosyasındaki `Host` satırı ya da "Ad:"/"Name:".
    public var alias: PastedValue<String>?
    public var host: PastedValue<String>?
    /// nil: metinde port yok (arayüz 22 kullanır).
    public var port: PastedValue<Int>?
    public var username: PastedValue<String>?
    public var password: PastedValue<String>?
    /// OpenSSH ya da PEM bloğu, LF satır sonlarıyla ve sonda satır sonuyla.
    public var privateKey: String?
    public var keyPassphrase: PastedValue<String>?
    /// `-i` ya da `IdentityFile` değeri. Yalnız yol; dosya okunmaz.
    public var identityFile: String?
    /// "SHA256:..." biçiminde sunucu anahtarı parmak izleri.
    public var fingerprints: [String]
    /// Metinde PuTTY (.ppk) anahtarı var; içeriği alınmaz.
    public var isPuTTYKey: Bool

    public init(
        alias: PastedValue<String>? = nil,
        host: PastedValue<String>? = nil,
        port: PastedValue<Int>? = nil,
        username: PastedValue<String>? = nil,
        password: PastedValue<String>? = nil,
        privateKey: String? = nil,
        keyPassphrase: PastedValue<String>? = nil,
        identityFile: String? = nil,
        fingerprints: [String] = [],
        isPuTTYKey: Bool = false
    ) {
        self.alias = alias
        self.host = host
        self.port = port
        self.username = username
        self.password = password
        self.privateKey = privateKey
        self.keyPassphrase = keyPassphrase
        self.identityFile = identityFile
        self.fingerprints = fingerprints
        self.isPuTTYKey = isPuTTYKey
    }

    /// Metinde tanınan hiçbir şey yok.
    public var isEmpty: Bool { self == PastedServer() }
}

extension PastedServer: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    public var description: String {
        var parts: [String] = []
        if let alias { parts.append("alias: \(alias.value)") }
        if let host { parts.append("host: \(host.value)") }
        if let port { parts.append("port: \(port.value)") }
        if let username { parts.append("username: \(username.value)") }
        if password != nil { parts.append("password: ‹gizli›") }
        if privateKey != nil { parts.append("privateKey: ‹gizli›") }
        if keyPassphrase != nil { parts.append("keyPassphrase: ‹gizli›") }
        if let identityFile { parts.append("identityFile: \(identityFile)") }
        if !fingerprints.isEmpty { parts.append("fingerprints: \(fingerprints)") }
        if isPuTTYKey { parts.append("isPuTTYKey: true") }
        return "PastedServer(\(parts.joined(separator: ", ")))"
    }

    public var debugDescription: String { description }

    public var customMirror: Mirror {
        Mirror(self, children: [
            "alias": alias?.value as Any,
            "host": host?.value as Any,
            "port": port?.value as Any,
            "username": username?.value as Any,
            "password": password == nil ? "nil" : "‹gizli›",
            "privateKey": privateKey == nil ? "nil" : "‹gizli›",
            "keyPassphrase": keyPassphrase == nil ? "nil" : "‹gizli›",
            "identityFile": identityFile as Any,
            "fingerprints": fingerprints,
            "isPuTTYKey": isPuTTYKey,
        ], displayStyle: .struct)
    }
}

/// VPN profili için okunanlar. Şifre açıklamada görünmez. Codable değildir.
public struct PastedVPN: Equatable, Sendable {
    public var name: PastedValue<String>?
    public var host: PastedValue<String>?
    public var username: PastedValue<String>?
    public var password: PastedValue<String>?
    public var port: PastedValue<Int>?
    public var realm: PastedValue<String>?
    /// 64 haneli, küçük harfli, iki noktasız SHA-256 sertifika özetleri.
    public var trustedCertificates: [String]

    public init(
        name: PastedValue<String>? = nil,
        host: PastedValue<String>? = nil,
        username: PastedValue<String>? = nil,
        password: PastedValue<String>? = nil,
        port: PastedValue<Int>? = nil,
        realm: PastedValue<String>? = nil,
        trustedCertificates: [String] = []
    ) {
        self.name = name
        self.host = host
        self.username = username
        self.password = password
        self.port = port
        self.realm = realm
        self.trustedCertificates = trustedCertificates
    }

    /// Metinde tanınan hiçbir şey yok.
    public var isEmpty: Bool { self == PastedVPN() }
}

extension PastedVPN: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    public var description: String {
        var parts: [String] = []
        if let name { parts.append("name: \(name.value)") }
        if let host { parts.append("host: \(host.value)") }
        if let port { parts.append("port: \(port.value)") }
        if let username { parts.append("username: \(username.value)") }
        if password != nil { parts.append("password: ‹gizli›") }
        if let realm { parts.append("realm: \(realm.value)") }
        if !trustedCertificates.isEmpty { parts.append("trustedCertificates: \(trustedCertificates)") }
        return "PastedVPN(\(parts.joined(separator: ", ")))"
    }

    public var debugDescription: String { description }

    public var customMirror: Mirror {
        Mirror(self, children: [
            "name": name?.value as Any,
            "host": host?.value as Any,
            "port": port?.value as Any,
            "username": username?.value as Any,
            "password": password == nil ? "nil" : "‹gizli›",
            "realm": realm?.value as Any,
            "trustedCertificates": trustedCertificates,
        ], displayStyle: .struct)
    }
}

// MARK: - Giriş noktası

public enum ConnectionPasteParser {
    /// Bu boydan (UTF-8 bayt) uzun metin hiç işlenmez, boş sonuç döner.
    public static let maxInputBytes = 64 * 1024

    public static func server(from text: String) -> PastedServer {
        guard let document = PasteDocument(text) else { return PastedServer() }
        var run = ServerRun(document: document)
        return run.parse()
    }

    public static func vpn(from text: String) -> PastedVPN {
        guard let document = PasteDocument(text) else { return PastedVPN() }
        var run = VPNRun(document: document)
        return run.parse()
    }
}

// MARK: - Metin yardımcıları

private typealias Scalars = [Unicode.Scalar]
private typealias ScalarSlice = ArraySlice<Unicode.Scalar>

private extension Unicode.Scalar {
    var isSpaceOrTab: Bool { self == " " || self == "\t" }
    var isASCIIDigit: Bool { self >= "0" && self <= "9" }
    var isASCIILetter: Bool { (self >= "a" && self <= "z") || (self >= "A" && self <= "Z") }
    var isLetterOrDigit: Bool { isASCIIDigit || properties.isAlphabetic || properties.numericType == .decimal }
    var isCombiningMark: Bool { value >= 0x300 && value <= 0x36F }
    var isBase64: Bool { isASCIILetter || isASCIIDigit || self == "+" || self == "/" || self == "=" }
    var isEmphasis: Bool { self == "*" || self == "_" || self == "`" }
}

private enum Text {
    static func string<C: Collection>(_ scalars: C) -> String where C.Element == Unicode.Scalar {
        var view = String.UnicodeScalarView()
        view.append(contentsOf: scalars)
        return String(view)
    }

    static func scalars(_ text: String) -> Scalars { Array(text.unicodeScalars) }

    /// Satır sonlarını LF'ye çevirir; NBSP ve benzeri boşlukları boşluğa, sıfır genişlikli, yön ve denetim
    /// karakterlerini siler. Sekme ayraç olarak kalır.
    static func normalize(_ text: String) -> Scalars {
        var out = Scalars()
        out.reserveCapacity(text.utf8.count)
        var afterCR = false
        for scalar in text.unicodeScalars {
            let value = scalar.value
            if afterCR {
                afterCR = false
                if value == 0x0A { continue }
            }
            switch value {
            case 0x0D:
                out.append("\n")
                afterCR = true
            case 0x0A, 0x0B, 0x0C, 0x85, 0x2028, 0x2029:
                out.append("\n")
            case 0x09:
                out.append("\t")
            case 0xA0, 0x1680, 0x2000...0x200A, 0x202F, 0x205F, 0x3000:
                out.append(" ")
            case 0xAD, 0x180E, 0x200B...0x200F, 0x202A...0x202E, 0x2060...0x2064, 0x2066...0x2069, 0xFEFF:
                continue
            case 0x00...0x1F, 0x7F...0x9F:
                continue
            default:
                out.append(scalar)
            }
        }
        return out
    }

    static func lines(_ scalars: Scalars) -> [Scalars] {
        scalars.split(separator: "\n", omittingEmptySubsequences: false).map { Array($0) }
    }

    static func trim(_ slice: ScalarSlice) -> ScalarSlice {
        var result = slice
        while let first = result.first, first.isSpaceOrTab { result = result.dropFirst() }
        while let last = result.last, last.isSpaceOrTab { result = result.dropLast() }
        return result
    }

    static func tokens(_ slice: ScalarSlice) -> [ScalarSlice] {
        slice.split(whereSeparator: { $0.isSpaceOrTab })
    }

    /// Etiket karşılaştırması için harf katlama: Türkçe İ/ı/ş/ğ/ü/ö/ç ve şapkalı harfler ASCII'ye iner, ASCII büyük
    /// harf küçülür, akıllı kesme işareti düz olur. Tek skaler tek skalere döner; dizinler değişmez.
    static func fold(_ scalar: Unicode.Scalar) -> Unicode.Scalar {
        switch scalar.value {
        case 0x41...0x5A: return Unicode.Scalar(scalar.value + 0x20) ?? scalar
        case 0x130, 0x131: return "i"
        case 0xC7, 0xE7: return "c"
        case 0x11E, 0x11F: return "g"
        case 0xD6, 0xF6: return "o"
        case 0x15E, 0x15F: return "s"
        case 0xDC, 0xFC, 0xDB, 0xFB: return "u"
        case 0xC2, 0xE2: return "a"
        case 0xCE, 0xEE: return "i"
        case 0x2018, 0x2019, 0x2BC: return "'"
        default: return scalar
        }
    }

    static func folded<C: Collection>(_ scalars: C) -> Scalars where C.Element == Unicode.Scalar {
        scalars.map(fold)
    }

    static func isJoiner(_ scalar: Unicode.Scalar) -> Bool { scalar == " " || scalar == "_" || scalar == "-" }

    /// `position`'daki harf/rakam dizisi (birleşik işaretler atlanır), en çok 24 skaler.
    static func word(_ folded: Scalars, at position: Int) -> (String, Int)? {
        var index = position
        var word = String.UnicodeScalarView()
        while index < folded.count, folded[index].isLetterOrDigit || folded[index].isCombiningMark {
            if !folded[index].isCombiningMark { word.append(folded[index]) }
            index += 1
            if index - position > 24 { return nil }
        }
        return word.isEmpty ? nil : (String(word), index)
    }

    static func hasPrefix(_ scalars: Scalars, _ prefix: Scalars, at position: Int) -> Bool {
        guard position >= 0, position + prefix.count <= scalars.count else { return false }
        for offset in 0..<prefix.count where scalars[position + offset] != prefix[offset] { return false }
        return true
    }

    static func skipMarks(_ scalars: Scalars, _ position: Int) -> Int {
        var index = position
        while index < scalars.count, scalars[index].isCombiningMark { index += 1 }
        return index
    }

    /// Katlanmış metinde `word` sözcük olarak geçiyor mu (önü ve arkası harf ya da rakam değil).
    static func containsWord(_ folded: Scalars, _ word: Scalars) -> Bool {
        guard folded.count >= word.count else { return false }
        var index = 0
        while index + word.count <= folded.count {
            if folded[index] == word[0], hasPrefix(folded, word, at: index) {
                let beforeOK = index == 0 || !folded[index - 1].isLetterOrDigit
                let after = index + word.count
                let afterOK = after == folded.count || !folded[after].isLetterOrDigit
                if beforeOK && afterOK { return true }
            }
            index += 1
        }
        return false
    }

    /// "Not:", "Proxy:" gibi satır başı etiketi (bilinmeyen etiket). Böyle satırlarda serbest adres araması yapılmaz.
    static func hasUnknownLabelPrefix(_ line: Scalars) -> Bool {
        var index = 0
        while index < line.count, line[index].isEmphasis { index += 1 }
        guard index < line.count, line[index].properties.isAlphabetic else { return false }
        let start = index
        while index < line.count, index - start < 48 {
            let scalar = line[index]
            if scalar == ":" || scalar == "：" {
                let next = index + 1
                return next == line.count || line[next].isSpaceOrTab || line[next].isEmphasis
            }
            let allowed = scalar.isLetterOrDigit || scalar.isSpaceOrTab || scalar.isCombiningMark
                || "-_'’.()/*`".unicodeScalars.contains(scalar)
            guard allowed else { return false }
            index += 1
        }
        return false
    }
}

// MARK: - Belge: normalleştirme, anahtar blokları, PuTTY

private struct PasteDocument {
    var lines: [Scalars]
    var privateKey: String?
    var hasPuTTYKey: Bool

    init?(_ text: String) {
        guard text.utf8.count <= ConnectionPasteParser.maxInputBytes else { return nil }
        let normalized = Text.normalize(text)
        let blocks = PEMBlocks.cut(normalized)
        privateKey = blocks.key
        var lines = Text.lines(blocks.text)
        hasPuTTYKey = PuTTYKey.blank(&lines)
        self.lines = lines
    }
}

/// "-----BEGIN X-----" ... "-----END X-----" blokları. Blok (iç satırlarıyla) metinden çıkarılır, içindeki hiçbir satır
/// etiket diye okunmaz. Özel anahtar türündeyse satır sonları düzeltilerek geri kurulur.
private enum PEMBlocks {
    struct Marker {
        let isBegin: Bool
        let kind: String
        let start: Int
        let end: Int
    }

    static let begin = Text.scalars("-----BEGIN ")
    static let finish = Text.scalars("-----END ")
    static let dashes = Text.scalars("-----")
    static let keyKinds = Set(SSHServerValidator.privateKeyKinds)
    static let opensshKind = "OPENSSH " + "PRIVATE KEY"

    static func cut(_ text: Scalars) -> (text: Scalars, key: String?) {
        let markers = findMarkers(text)
        guard !markers.isEmpty else { return (text, nil) }

        // Her türün END işaretleri sırayla; BEGIN'ler ilerledikçe imleç yalnız ileri gider.
        var endsByKind: [String: [Int]] = [:]
        for (index, marker) in markers.enumerated() where !marker.isBegin {
            endsByKind[marker.kind, default: []].append(index)
        }
        var cursors: [String: Int] = [:]
        var blanks: [Range<Int>] = []
        var key: String?
        var consumed = 0
        for marker in markers where marker.start >= consumed {
            guard marker.isBegin else {
                blanks.append(marker.start..<marker.end)
                consumed = marker.end
                continue
            }
            let ends = endsByKind[marker.kind] ?? []
            var cursor = cursors[marker.kind] ?? 0
            while cursor < ends.count, markers[ends[cursor]].start < marker.end { cursor += 1 }
            cursors[marker.kind] = cursor
            if cursor < ends.count {
                let close = markers[ends[cursor]]
                blanks.append(marker.start..<close.end)
                if key == nil, keyKinds.contains(marker.kind) {
                    key = rebuild(kind: marker.kind, body: text[marker.end..<close.start])
                }
                consumed = close.end
            } else {
                let stop = unterminatedEnd(text, from: marker.end)
                blanks.append(marker.start..<stop)
                consumed = stop
            }
        }

        var out = Scalars()
        out.reserveCapacity(text.count)
        var position = 0
        for range in blanks {
            out.append(contentsOf: text[position..<range.lowerBound])
            out.append("\n")
            position = range.upperBound
        }
        out.append(contentsOf: text[position...])
        return (out, key)
    }

    static func findMarkers(_ text: Scalars) -> [Marker] {
        var result: [Marker] = []
        var index = 0
        while index < text.count {
            if text[index] == "-", let marker = marker(text, at: index) {
                result.append(marker)
                index = marker.end
            } else {
                index += 1
            }
        }
        return result
    }

    static func marker(_ text: Scalars, at index: Int) -> Marker? {
        let isBegin: Bool
        let kindStart: Int
        if Text.hasPrefix(text, begin, at: index) {
            isBegin = true
            kindStart = index + begin.count
        } else if Text.hasPrefix(text, finish, at: index) {
            isBegin = false
            kindStart = index + finish.count
        } else {
            return nil
        }
        var cursor = kindStart
        while cursor < text.count, cursor - kindStart < 64 {
            let scalar = text[cursor]
            guard (scalar >= "A" && scalar <= "Z") || scalar.isASCIIDigit || scalar == " " else { break }
            cursor += 1
        }
        guard cursor > kindStart, text[cursor - 1] != " ", Text.hasPrefix(text, dashes, at: cursor) else { return nil }
        return Marker(isBegin: isBegin, kind: Text.string(text[kindStart..<cursor]), start: index, end: cursor + dashes.count)
    }

    /// Kapanmayan BEGIN: işaretin satır sonuna kadarı ve ardından gelen gövdeye benzer satırlar silinir.
    static func unterminatedEnd(_ text: Scalars, from start: Int) -> Int {
        var position = start
        while position < text.count, text[position] != "\n" { position += 1 }
        while position < text.count {
            var next = position + 1
            while next < text.count, text[next] != "\n" { next += 1 }
            let line = Text.trim(text[(position + 1)..<next])
            guard !line.isEmpty, line.allSatisfy(\.isBase64) || isHeader(line) else { break }
            position = next
        }
        return position
    }

    /// Şifreli PEM başlığı (RFC 1421): yalnız Proc-Type ve DEK-Info, yazdırılabilir ASCII.
    static func isHeader(_ line: ScalarSlice) -> Bool {
        let text = Text.scalars("Proc-Type:")
        let info = Text.scalars("DEK-Info:")
        let array = Array(line)
        guard Text.hasPrefix(array, text, at: 0) || Text.hasPrefix(array, info, at: 0) else { return false }
        return line.allSatisfy { $0.value >= 0x20 && $0.value < 0x7F }
    }

    /// Gövdeyi geri kurar: `\n` kaçışları satır sonu olur, girinti, e-posta alıntısı ve fazla boş satır atılır,
    /// boşlukla yapışmış satırlar ayrılır. Şifreli PEM başlıklarından sonra tek boş satır bırakılır.
    static func rebuild(kind: String, body: ScalarSlice) -> String? {
        var text = Scalars()
        text.reserveCapacity(body.count)
        var index = body.startIndex
        while index < body.endIndex {
            let scalar = body[index]
            if scalar == "\\", index + 1 < body.endIndex, body[index + 1] == "n" || body[index + 1] == "r" {
                text.append("\n")
                index += 2
                continue
            }
            text.append(scalar)
            index += 1
        }
        var headers: [String] = []
        var data: [String] = []
        let allowsHeaders = kind != opensshKind
        for raw in text.split(separator: "\n") {
            var line = raw[...]
            while let first = line.first, first == ">" || first == "\\" || first.isSpaceOrTab { line = line.dropFirst() }
            while let last = line.last, last == "\\" || last.isSpaceOrTab { line = line.dropLast() }
            if line.isEmpty { continue }
            if allowsHeaders, data.isEmpty, isHeader(line) {
                headers.append(Text.string(line))
                continue
            }
            for chunk in Text.tokens(line) {
                guard chunk.allSatisfy(\.isBase64) else { return nil }
                data.append(Text.string(chunk))
            }
        }
        guard !data.isEmpty else { return nil }
        var result = "-----" + "BEGIN \(kind)-----\n"
        if !headers.isEmpty { result += headers.joined(separator: "\n") + "\n\n" }
        result += data.joined(separator: "\n") + "\n-----" + "END \(kind)-----\n"
        return result
    }
}

/// PuTTY .ppk içeriği: varlığı bildirilir, satırları etiket diye okunmasın diye silinir.
private enum PuTTYKey {
    static let header = Text.scalars("PuTTY-User-Key-File-")
    static let fields = [
        "Encryption:", "Comment:", "Public-Lines:", "Private-Lines:", "Private-MAC:", "Private-Hash:",
        "Key-Derivation:", "Argon2-Memory:", "Argon2-Passes:", "Argon2-Parallelism:", "Argon2-Salt:",
    ].map(Text.scalars)

    static func blank(_ lines: inout [Scalars]) -> Bool {
        var found = false
        var index = 0
        while index < lines.count {
            guard Text.hasPrefix(Array(Text.trim(lines[index][...])), header, at: 0) else {
                index += 1
                continue
            }
            found = true
            lines[index] = []
            index += 1
            while index < lines.count {
                let line = Array(Text.trim(lines[index][...]))
                let belongs = !line.isEmpty
                    && (fields.contains { Text.hasPrefix(line, $0, at: 0) } || line.allSatisfy(\.isBase64))
                guard belongs else { break }
                lines[index] = []
                index += 1
            }
        }
        return found
    }
}

// MARK: - Satır temizleme

private enum LineCleaner {
    static let bullets: Set<Unicode.Scalar> = ["-", "*", "+", "•", "·", "▪", "‣", "◦", "–", "—", "→", "►", "▸", "✓", "✔", "☐", "☑", "○", "●"]

    /// Madde imi, numara, alıntı işareti ve tablo çizgilerini atar. nil: satır yok sayılır (boş, başlık ya da yorum,
    /// kod çiti, tablo ayracı).
    static func clean(_ raw: Scalars) -> Scalars? {
        var line = Text.trim(raw[...])
        if line.isEmpty { return nil }
        if line.starts(with: ["`", "`", "`"]) || line.starts(with: ["~", "~", "~"]) { return nil }
        for _ in 0..<4 {
            guard let first = line.first else { break }
            if first == ">" {
                line = Text.trim(line.dropFirst())
                continue
            }
            if bullets.contains(first), line.count > 1, line[line.startIndex + 1].isSpaceOrTab {
                line = Text.trim(line.dropFirst())
                continue
            }
            var cursor = line.startIndex
            while cursor < line.endIndex, cursor - line.startIndex < 3, line[cursor].isASCIIDigit { cursor += 1 }
            if cursor > line.startIndex, cursor + 1 < line.endIndex, line[cursor] == "." || line[cursor] == ")",
               line[cursor + 1].isSpaceOrTab {
                line = Text.trim(line[(cursor + 1)...])
                continue
            }
            break
        }
        guard let first = line.first, first != "#" else { return nil }
        if first == "|" { return tableRow(line) }
        return Array(line)
    }

    /// "| Etiket | Değer |" satırı "Etiket<sekme>Değer" olur.
    static func tableRow(_ line: ScalarSlice) -> Scalars? {
        let cells = line.split(separator: "|", omittingEmptySubsequences: false).map(Text.trim).filter { !$0.isEmpty }
        guard let first = cells.first else { return nil }
        if cells.allSatisfy({ $0.allSatisfy { $0 == "-" || $0 == ":" || $0 == " " } }) { return nil }
        guard cells.count >= 2 else { return Array(first) }
        return Array(first) + ["\t"] + Array(cells[1])
    }
}

// MARK: - Etiketler

private enum Field: Sendable {
    case alias, host, port, username, password, passphrase, fingerprint, identityFile, realm, trustedCert, foreign
}

/// Katlanmış etiket öbekleri için önek ağacı. Sözcük aralarında boşluk, alt çizgi ve tire olabilir ya da hiç olmayabilir
/// ("kullanıcı adı", "kullanici_adi", "kullaniciadi"). Birleşik işaretler (ayrışık İ, Ş) atlanır.
private struct LabelTrie: Sendable {
    struct Node: Sendable {
        var next: [Unicode.Scalar: Int] = [:]
        var field: Field?
        var joinable = false
    }

    private(set) var nodes = [Node()]

    init(_ entries: [(String, Field)]) {
        for (phrase, field) in entries { insert(phrase, field) }
    }

    private mutating func insert(_ phrase: String, _ field: Field) {
        var node = 0
        for (index, word) in phrase.split(separator: " ").enumerated() {
            if index > 0 { nodes[node].joinable = true }
            for scalar in word.unicodeScalars {
                if let next = nodes[node].next[scalar] {
                    node = next
                } else {
                    nodes.append(Node())
                    nodes[node].next[scalar] = nodes.count - 1
                    node = nodes.count - 1
                }
            }
        }
        if nodes[node].field == nil { nodes[node].field = field }
    }

    func matches(_ folded: Scalars, from start: Int) -> [(Field, Int)] {
        var result: [(Field, Int)] = []
        var node = 0
        var index = start
        while index < folded.count {
            let scalar = folded[index]
            if scalar.isCombiningMark, index > start {
                index += 1
                continue
            }
            if Text.isJoiner(scalar) {
                guard nodes[node].joinable else { break }
                var run = 0
                while index < folded.count, Text.isJoiner(folded[index]), run < 3 {
                    index += 1
                    run += 1
                }
                if index < folded.count, Text.isJoiner(folded[index]) { break }
                continue
            }
            guard let next = nodes[node].next[scalar] else { break }
            node = next
            index += 1
            if let field = nodes[node].field { result.append((field, Text.skipMarks(folded, index))) }
        }
        return result
    }
}

private struct LabelCandidate {
    let field: Field
    let end: Int
    let qualifiers: Int
}

private struct LabelHit {
    let field: Field
    /// "Kullanıcı/Şifre:" gibi birleşik etiket: değer "kullanıcı/şifre" çiftidir.
    let isUserPasswordPair: Bool
    let valueStart: Int
    let explicit: Bool
}

/// Bir kipin etiket dili: çekirdek öbekler ve önlerine gelebilen niteleyici sözcükler ("SSH", "Root", "VPN").
/// Yabancı niteleyici ("MySQL", diğer kipin adı) etiketi `.foreign` yapar: satır o alana yazılmaz.
private struct LabelGrammar: Sendable {
    let cores: LabelTrie
    let qualifiers: [String: Bool]

    static let suffixes = ["si", "su", "i", "u", "niz", "nuz", "iniz", "unuz", "miz", "muz", "imiz", "umuz"].map(Text.scalars)

    func candidates(_ folded: Scalars, at start: Int) -> [LabelCandidate] {
        var result: [LabelCandidate] = []
        var position = start
        var count = 0
        var foreign = false
        while true {
            for (field, end) in cores.matches(folded, from: position) {
                for stop in Self.suffixEnds(folded, end) where Self.isBoundary(folded, stop) {
                    result.append(LabelCandidate(field: foreign ? .foreign : field, end: stop, qualifiers: count))
                }
            }
            guard count < 3, let (word, wordEnd) = Text.word(folded, at: position), let isForeign = qualifiers[word] else { break }
            var next = wordEnd
            var run = 0
            while next < folded.count, Text.isJoiner(folded[next]), run < 3 {
                next += 1
                run += 1
            }
            guard run > 0 else { break }
            count += 1
            foreign = foreign || isForeign
            position = next
        }
        return result
    }

    /// Türkçe iyelik ekleri: "Şifresi", "IP'si", "Kullanıcı adınız", "Portu".
    static func suffixEnds(_ folded: Scalars, _ end: Int) -> [Int] {
        var ends = [end]
        var position = end
        if position < folded.count, folded[position] == "'" { position += 1 }
        for suffix in suffixes where Text.hasPrefix(folded, suffix, at: position) {
            ends.append(Text.skipMarks(folded, position + suffix.count))
        }
        return ends
    }

    static func isBoundary(_ folded: Scalars, _ position: Int) -> Bool {
        position >= folded.count || !folded[position].isLetterOrDigit
    }

    /// `start`'taki etiketler, tercih sırasıyla: açık ayraçlılar (":", "=", sekme, " - "), sonra boşlukla ayrılanlar;
    /// her grupta uzun olan ve az niteleyicili olan önce.
    func hits(line: Scalars, folded: Scalars, at start: Int) -> [LabelHit] {
        var position = start
        var opening = 0
        while position < line.count, line[position].isEmphasis, opening < 3 {
            position += 1
            opening += 1
        }
        var raw = candidates(folded, at: position)
        guard !raw.isEmpty else { return [] }
        raw.sort { $0.end != $1.end ? $0.end > $1.end : $0.qualifiers < $1.qualifiers }
        var explicit: [LabelHit] = []
        var spaced: [LabelHit] = []
        for candidate in raw {
            var end = candidate.end
            var pair = false
            if let second = combined(line, folded, after: end) {
                if candidate.field == .username && second.field == .password {
                    pair = true
                    end = second.end
                } else if candidate.field != .foreign && second.field != .foreign {
                    end = second.end
                }
            }
            guard let separator = separator(line, after: end) else { continue }
            let hit = LabelHit(field: candidate.field, isUserPasswordPair: pair, valueStart: separator.start, explicit: separator.explicit)
            if separator.explicit {
                explicit.append(hit)
            } else if !pair {
                spaced.append(hit)
            }
        }
        return explicit + spaced
    }

    /// "Kullanıcı / Şifre", "IP/Host", "kullanıcı adı ve şifre": bağlaçtan sonraki ikinci etiket.
    private func combined(_ line: Scalars, _ folded: Scalars, after end: Int) -> LabelCandidate? {
        var position = end
        while position < line.count, line[position].isEmphasis { position += 1 }
        while position < line.count, line[position] == " " { position += 1 }
        guard position < line.count else { return nil }
        var next: Int
        if line[position] == "/" || line[position] == "&" {
            next = position + 1
        } else if let (word, wordEnd) = Text.word(folded, at: position), word == "ve" || word == "and",
                  wordEnd < folded.count, folded[wordEnd] == " " {
            next = wordEnd
        } else {
            return nil
        }
        while next < line.count, line[next] == " " { next += 1 }
        while next < line.count, line[next].isEmphasis { next += 1 }
        return candidates(folded, at: next).max { $0.end < $1.end }
    }

    private func separator(_ line: Scalars, after end: Int) -> (start: Int, explicit: Bool)? {
        var index = end
        var closers = 0
        while index < line.count, line[index].isEmphasis, closers < 3 {
            index += 1
            closers += 1
        }
        var sawSpace = false
        var sawTab = false
        func skipBlanks() {
            while index < line.count, line[index].isSpaceOrTab {
                if line[index] == "\t" { sawTab = true }
                sawSpace = true
                index += 1
            }
        }
        skipBlanks()
        // "Port (SSH): 22", "Şifre (root): x"
        if index < line.count, line[index] == "(" {
            var close = index + 1
            while close < line.count, close - index < 32, line[close] != ")", line[close] != "(" { close += 1 }
            if close < line.count, line[close] == ")" {
                index = close + 1
                skipBlanks()
            }
        }
        if index < line.count {
            let scalar = line[index]
            if scalar == ":" || scalar == "=" || scalar == "：" || scalar == "＝" {
                // "ssh://..." etiket değil adres şemasıdır.
                if scalar == ":", index + 2 < line.count, line[index + 1] == "/", line[index + 2] == "/" { return nil }
                index += 1
                if scalar == "=", index < line.count, line[index] == ">" { index += 1 }
                var after = index
                var closing = 0
                while after < line.count, line[after].isEmphasis, closing < 3 {
                    after += 1
                    closing += 1
                }
                if closing > 0, after == line.count || line[after].isSpaceOrTab { index = after }
                return (index, true)
            }
            let dashes: Set<Unicode.Scalar> = ["-", "–", "—", "→"]
            if sawSpace, dashes.contains(scalar) {
                var next = index + 1
                if scalar == "-", next < line.count, line[next] == ">" { next += 1 }
                if next == line.count || line[next].isSpaceOrTab { return (next, true) }
            }
        }
        if sawTab { return (index, true) }
        if sawSpace, index < line.count { return (index, false) }
        return nil
    }
}

private enum Grammars {
    static let hostPhrases = [
        "ip", "ip adres", "ip address", "ip v4", "ip v6", "adres", "address", "sunucu", "sunucu adres", "server",
        "server address", "host", "host name", "host adres", "host address", "uzak sunucu", "remote host", "remote server",
        "baglanti", "connection", "endpoint", "fqdn",
    ]
    static let portPhrases = ["port", "port no", "port numara", "port number", "baglanti nokta"]
    static let userPhrases = [
        "kullanici", "kullanici ad", "kullanici ismi", "user", "user name", "user id", "login", "login name", "login id",
        "hesap", "hesap ad", "account", "account name",
    ]
    static let passwordPhrases = ["sifre", "parola", "password", "pass", "pwd", "pw", "passwd"]
    static let namePhrases = [
        "ad", "isim", "ismi", "name", "alias", "kisa ad", "takma ad", "sunucu ad", "server name", "baglanti ad",
        "connection name", "host alias", "profil ad", "profile name", "nickname",
    ]

    static let commonQualifiers = [
        "root", "admin", "yonetici", "sunucu", "server", "giris", "login", "kullanici", "user", "uzak", "remote", "gecici",
        "ilk", "varsayilan", "default", "yeni", "new", "host", "ana", "main", "primary", "public", "genel", "dis", "linux", "ssl",
    ]
    static let foreignQualifiers = [
        "mysql", "postgres", "postgresql", "ftp", "panel", "cpanel", "plesk", "wifi", "db", "veritabani", "database",
        "mail", "eposta", "email", "smtp", "web", "rdp", "proxy", "dns", "router", "modem", "ipmi", "ilo", "idrac", "windows",
    ]

    static func qualifiers(own: [String], foreign: [String]) -> [String: Bool] {
        var result: [String: Bool] = [:]
        for word in foreignQualifiers + foreign { result[word] = true }
        for word in commonQualifiers + own { result[word] = false }
        return result
    }

    static func table(_ groups: [([String], Field)]) -> [(String, Field)] {
        var result: [(String, Field)] = []
        for (phrases, field) in groups {
            for phrase in phrases { result.append((phrase, field)) }
        }
        return result
    }

    static let passphrasePhrases = [
        "passphrase", "pass phrase", "anahtar parola", "anahtar sifre", "key passphrase", "key password",
        "private key password", "private key passphrase", "ozel anahtar parola", "ozel anahtar sifre",
    ]
    static let fingerprintPhrases = ["parmak iz", "fingerprint", "key fingerprint", "anahtar parmak iz", "sha 256"]
    static let identityPhrases = ["identity file", "key file", "anahtar dosya", "ozel anahtar dosya", "private key file"]
    static let gatewayPhrases = ["gateway", "ag gecid", "uzak ag gecid", "remote gateway", "vpn", "portal", "url"]
    static let certificatePhrases = [
        "trusted cert", "trusted certificate", "sertifika", "sertifika parmak iz", "sertifika ozet", "sertifika hash",
        "guvenilir sertifika", "certificate", "certificate fingerprint", "cert", "cert fingerprint", "cert hash",
        "fingerprint", "parmak iz", "sha 256", "digest", "ozet",
    ]
    static let fortiWords = ["vpn", "forti", "fortigate", "fortinet", "sslvpn", "fortivpn"]

    static let server = LabelGrammar(
        cores: LabelTrie(table([
            (hostPhrases + ["ssh"], .host),
            (portPhrases, .port),
            (userPhrases, .username),
            (passwordPhrases, .password),
            (passphrasePhrases, .passphrase),
            (fingerprintPhrases, .fingerprint),
            (identityPhrases, .identityFile),
            (namePhrases, .alias),
        ])),
        qualifiers: qualifiers(own: ["ssh", "sftp"], foreign: fortiWords)
    )

    static let vpn = LabelGrammar(
        cores: LabelTrie(table([
            (hostPhrases + gatewayPhrases, .host),
            (portPhrases, .port),
            (userPhrases, .username),
            (passwordPhrases, .password),
            (["realm"], .realm),
            (certificatePhrases, .trustedCert),
            (namePhrases, .alias),
        ])),
        qualifiers: qualifiers(own: fortiWords, foreign: ["ssh", "sftp"])
    )
}

// MARK: - Değer temizleme

private enum Values {
    static let quotePairs: [(Unicode.Scalar, Unicode.Scalar)] = [
        ("\"", "\""), ("'", "'"), ("“", "”"), ("„", "“"), ("‘", "’"), ("«", "»"), ("‹", "›"),
    ]
    static let placeholders: Set<String> = [
        "yok", "none", "n/a", "-", "--", "—", "–", "(yok)", "(none)", "(bos)", "bos", "null", "nil", "empty", "?", "...", "…", "tbd",
    ]

    /// Boşluklar ve sondaki ",;|" atılır. Şifrede kullanılmaz.
    static func trimRegion(_ slice: ScalarSlice) -> ScalarSlice {
        var result = Text.trim(slice)
        while let last = result.last, last == "," || last == ";" || last == "|" { result = Text.trim(result.dropLast()) }
        return result
    }

    /// Dıştaki tek eşleşen tırnak, ters tırnak dizisi ya da kalın işaretini atar.
    static func stripOuterPair(_ slice: ScalarSlice) -> (ScalarSlice, Bool) {
        guard slice.count >= 2, let first = slice.first, let last = slice.last else { return (slice, false) }
        if first == "`" {
            // Yalnız ters tırnaktan oluşan değer boş kod parçasıdır.
            if slice.allSatisfy({ $0 == "`" }) { return (slice[slice.endIndex...], true) }
            var leading = 0
            while leading < slice.count, slice[slice.startIndex + leading] == "`" { leading += 1 }
            var trailing = 0
            while trailing < slice.count, slice[slice.endIndex - 1 - trailing] == "`" { trailing += 1 }
            let run = min(leading, trailing)
            if run > 0, slice.count > 2 * run { return (slice.dropFirst(run).dropLast(run), true) }
            return (slice, false)
        }
        for (open, close) in quotePairs where first == open && last == close { return (slice.dropFirst().dropLast(), true) }
        for marker in ["**", "__"].map(Text.scalars) where slice.count > 4 && slice.starts(with: marker) && slice.reversed().starts(with: marker) {
            return (slice.dropFirst(2).dropLast(2), true)
        }
        return (slice, false)
    }

    /// Adres, kullanıcı, port gibi tek sözcüklük değerin çevresindeki tırnak, parantez, kalın işareti ve sondaki
    /// noktalama; "192.0.2.10'a" gibi ekler.
    static func cleanToken(_ token: ScalarSlice) -> ScalarSlice {
        var result = token
        let colons = token.reduce(0) { $1 == ":" ? $0 + 1 : $0 }
        for _ in 0..<4 {
            let before = result.count
            while let last = result.last, ".,;!?".unicodeScalars.contains(last) || (last == ":" && colons < 2) {
                result = result.dropLast()
            }
            let (inner, stripped) = stripOuterPair(result)
            if stripped { result = inner }
            if result.count > 2, let first = result.first, let last = result.last, first == last, first == "*" || first == "_" {
                result = result.dropFirst().dropLast()
            }
            for (open, close) in [("(", ")"), ("<", ">"), ("{", "}")] as [(Unicode.Scalar, Unicode.Scalar)] {
                if result.first == open, result.last == close, result.count >= 2 {
                    result = result.dropFirst().dropLast()
                } else if result.first == open, !result.contains(close) {
                    result = result.dropFirst()
                } else if result.last == close, !result.contains(open) {
                    result = result.dropLast()
                }
            }
            if result.first == "[", !result.contains("]") { result = result.dropFirst() }
            if result.last == "]", !result.contains("[") { result = result.dropLast() }
            if let first = result.first, "\"'“‘«".unicodeScalars.contains(first) { result = result.dropFirst() }
            if let last = result.last, "\"'”’»".unicodeScalars.contains(last) { result = result.dropLast() }
            if result.count == before { break }
        }
        if let apostrophe = result.firstIndex(where: { $0 == "'" || $0 == "’" }), apostrophe > result.startIndex {
            result = result[..<apostrophe]
        }
        return result
    }

    /// "<şifreniz>", "********", "yok", "N/A" gibi yer tutucular değer sayılmaz.
    static func isPlaceholder(_ slice: ScalarSlice) -> Bool {
        guard let first = slice.first, let last = slice.last else { return true }
        if (first == "<" && last == ">") || (first == "{" && last == "}") { return true }
        if first == "[", last == "]", !slice.contains(":") { return true }
        if slice.count >= 3, slice.allSatisfy({ "*•●·∙xX".unicodeScalars.contains($0) }) { return true }
        guard slice.count <= 8 else { return false }
        return placeholders.contains(Text.string(Text.folded(slice)))
    }

    /// İlk sözcükten sonrası açıklama mı: "(SSH)", "# not", "- yedek".
    static func isAnnotation(_ rest: ScalarSlice) -> Bool {
        guard let first = Text.trim(rest).first else { return true }
        return "([#-–—/<{".unicodeScalars.contains(first)
    }

    /// İlk sözcükten sonra başka bir değer listesi mi geliyor: "deploy, admin", "root / admin", "root veya admin".
    /// Böyleyse ilk değer emin değil diye alınır; değilse (düz cümle) hiç alınmaz.
    static func isListContinuation(_ first: ScalarSlice, _ rest: ScalarSlice) -> Bool {
        if let last = first.last, last == "," || last == ";" { return true }
        let trimmed = Text.trim(rest)
        guard let head = trimmed.first else { return false }
        if head == "," || head == ";" || head == "/" || head == "|" { return true }
        let folded = Text.folded(trimmed.prefix(6))
        return [Text.scalars("veya "), Text.scalars("ya da"), Text.scalars("or ")].contains { folded.starts(with: $0) }
    }

    /// Baştaki 1-5 rakam; ardından ya bir şey gelmez ya da "/tcp" gibi bir birim.
    static func port(_ token: ScalarSlice) -> Int? {
        var digits = 0
        var value = 0
        for scalar in token {
            guard scalar.isASCIIDigit else { break }
            digits += 1
            guard digits <= 5 else { return nil }
            value = value * 10 + Int(scalar.value - 48)
        }
        guard digits > 0, (1...65535).contains(value) else { return nil }
        if digits < token.count, token[token.startIndex + digits] != "/" { return nil }
        return value
    }

    static func splitFirst(_ region: ScalarSlice) -> (first: ScalarSlice, rest: ScalarSlice, count: Int)? {
        let tokens = Text.tokens(region)
        guard let first = tokens.first else { return nil }
        return (first, region[first.endIndex...], tokens.count)
    }
}

private enum Check {
    static func sshUser(_ value: String) -> Bool { SSHServerValidator.usernameIssue(value) == nil }

    static func vpnUser(_ value: String) -> Bool {
        if case .success = ProfileValidator.validateUsername(value) { return true }
        return false
    }

    static func alias(_ value: String) -> Bool { SSHServerValidator.aliasIssue(value) == nil }

    static func vpnName(_ value: String) -> Bool {
        if case .success = ProfileValidator.validateName(value) { return true }
        return false
    }

    static func realm(_ value: String) -> Bool {
        if case .success(let realm) = ProfileValidator.validateRealm(value) { return realm != nil }
        return false
    }

    /// Boşlukla ayrılmış biçimde kullanıcı adı olamayacak sıradan sözcükler ("Kullanıcı bilgileri").
    static let spacedStopWords: Set<String> = [
        "bilgileri", "bilgisi", "bilgiler", "bilgi", "adi", "adiniz", "ismi", "details", "info", "information", "name",
        "settings", "ayarlari", "ayarlar", "listesi", "list", "olarak", "ile", "icin", "ve", "veya", "and", "or", "the", "is",
        "are", "girisi", "hesabi", "account", "tanimli", "yok", "none", "degisti", "gerekli", "required",
    ]
}

// MARK: - Adresler

private struct Destination {
    var user: String?
    var host: String
    var port: Int?
    /// Adres bir IPv4 ya da IPv6 sayısı.
    var isIP: Bool
    /// Noktasız ad ("web1", "localhost"): yerel ad ya da kısa ad olabilir.
    var isSingleLabel: Bool
}

private enum Address {
    /// "[kullanıcı@]adres[:port]", "[IPv6]:port", çıplak IPv6. Kullanıcı son "@"tan bölünür (ssh gibi).
    static func destination(_ raw: String, ipv6: Bool) -> Destination? {
        guard !raw.isEmpty, raw.utf8.count <= 400 else { return nil }
        var rest = Substring(raw)
        var user: String?
        if let at = rest.lastIndex(of: "@") {
            guard at != rest.startIndex else { return nil }
            user = String(rest[..<at])
            rest = rest[rest.index(after: at)...]
        }
        var hostPart = rest
        var portText: Substring?
        if hostPart.first == "[" {
            guard ipv6, let close = hostPart.firstIndex(of: "]") else { return nil }
            let after = hostPart[hostPart.index(after: close)...]
            if let first = after.first {
                guard first == ":" else { return nil }
                portText = after.dropFirst()
            }
            hostPart = hostPart[hostPart.index(after: hostPart.startIndex)..<close]
            guard hostPart.contains(":") else { return nil }
        } else if hostPart.filter({ $0 == ":" }).count == 1, let colon = hostPart.firstIndex(of: ":") {
            portText = hostPart[hostPart.index(after: colon)...]
            hostPart = hostPart[..<colon]
        }
        let host = String(hostPart).lowercased()
        guard host.unicodeScalars.allSatisfy(\.isASCII) else { return nil }
        if host.contains(":") {
            guard ipv6, SSHServerValidator.hostIssue(host) == nil else { return nil }
        } else if ipv6 {
            guard SSHServerValidator.hostIssue(host) == nil else { return nil }
        } else {
            guard case .success = ProfileValidator.validateHost(host) else { return nil }
        }
        var port: Int?
        if let portText {
            guard portText.allSatisfy(\.isASCII), let value = Values.port(Array(portText.unicodeScalars)[...]),
                  String(value) == portText.drop(while: { $0 == "0" }) else { return nil }
            port = value
        }
        if let user, user.isEmpty { return nil }
        let isIP = host.contains(":") || host.unicodeScalars.allSatisfy { $0.isASCIIDigit || $0 == "." }
        return Destination(user: user, host: host, port: port, isIP: isIP, isSingleLabel: !host.contains(".") && !host.contains(":"))
    }

    struct URL {
        let scheme: String
        let destination: Destination
        let realm: String?
    }

    /// "şema://[kullanıcı[;parametre]@]adres[:port][/yol][?sorgu]". Yalnız ssh, http ve https.
    static func url(_ raw: String, ipv6: Bool) -> URL? {
        guard raw.utf8.count <= 2048, let separator = raw.firstRange(of: "://") else { return nil }
        let scheme = raw[..<separator.lowerBound].lowercased()
        guard scheme == "ssh" || scheme == "https" || scheme == "http" else { return nil }
        let rest = raw[separator.upperBound...]
        let authorityEnd = rest.firstIndex { $0 == "/" || $0 == "?" || $0 == "#" } ?? rest.endIndex
        var authority = String(rest[..<authorityEnd])
        if let at = authority.lastIndex(of: "@"), let semicolon = authority[..<at].firstIndex(of: ";") {
            authority.removeSubrange(semicolon..<at)
        }
        guard var destination = destination(authority, ipv6: ipv6) else { return nil }
        if scheme != "ssh" { destination.user = nil }
        var realm: String?
        if let question = rest.firstIndex(of: "?") {
            let query = rest[rest.index(after: question)...].prefix { $0 != "#" }
            for pair in query.split(separator: "&") {
                let parts = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
                if parts.count == 2, parts[0].lowercased() == "realm", !parts[1].isEmpty, !parts[1].contains("%") {
                    realm = String(parts[1])
                    break
                }
            }
        }
        return URL(scheme: scheme, destination: destination, realm: realm)
    }
}

// MARK: - Aday birleştirme

/// Bir alan için görülen değerler. Seçilen: ilk emin değer, yoksa ilk değer. Farklı değer görüldüyse emin değil.
private struct Candidates<T: Equatable & Sendable> {
    private var first: T?
    private var firstStrong: T?
    private var differs = false

    mutating func add(_ value: T, strong: Bool) {
        if let first {
            if first != value { differs = true }
        } else {
            first = value
        }
        if strong, firstStrong == nil { firstStrong = value }
    }

    var result: PastedValue<T>? {
        guard let first else { return nil }
        if let firstStrong { return PastedValue(value: firstStrong, isCertain: !differs) }
        return PastedValue(value: first, isCertain: false)
    }
}

private enum Form {
    /// "Etiket: değer", "Etiket = değer", "Etiket<sekme>değer".
    case explicit
    /// "Etiket değer": tek sözcük ve sıkı denetim.
    case spaced
    /// "Etiket:" satırından sonraki satır: her zaman emin değil.
    case nextLine
}

// MARK: - Kabuk sözcükleri

private struct ShellToken {
    let text: String
    let isOperator: Bool
}

private enum Shell {
    static let quotes: [Unicode.Scalar: Unicode.Scalar] = ["'": "'", "\"": "\"", "“": "”", "‘": "’"]

    /// Basit kabuk ayrıştırması: tek/çift tırnak, ters bölü kaçışı, `;|&<>` işleçleri, sözcük başında `#` yorumu.
    /// Ters tırnak sözcük ayırır. Kapanmayan tırnak düz karakterdir. Her karaktere en çok iki kez bakılır.
    static func tokens(_ line: Scalars) -> [ShellToken] {
        var result: [ShellToken] = []
        var current = String.UnicodeScalarView()
        var inToken = false
        var unclosed: Set<Unicode.Scalar> = []
        var index = 0
        func flush() {
            if inToken { result.append(ShellToken(text: String(current), isOperator: false)) }
            current = String.UnicodeScalarView()
            inToken = false
        }
        while index < line.count {
            let scalar = line[index]
            if scalar.isSpaceOrTab || scalar == "`" {
                flush()
                index += 1
                continue
            }
            if !inToken, scalar == "#" { break }
            if ";|&<>".unicodeScalars.contains(scalar) {
                flush()
                result.append(ShellToken(text: String(scalar), isOperator: true))
                index += 1
                continue
            }
            if scalar == "\\" {
                if index + 1 < line.count { current.append(line[index + 1]) }
                inToken = true
                index += 2
                continue
            }
            if let close = quotes[scalar], !unclosed.contains(scalar) {
                var search = index + 1
                var found: Int?
                while search < line.count {
                    if scalar == "\"", line[search] == "\\" {
                        search += 2
                        continue
                    }
                    if line[search] == close {
                        found = search
                        break
                    }
                    search += 1
                }
                guard let found else {
                    unclosed.insert(scalar)
                    current.append(scalar)
                    inToken = true
                    index += 1
                    continue
                }
                var inner = index + 1
                while inner < found {
                    if scalar == "\"", line[inner] == "\\", inner + 1 < found, "\"\\$`".unicodeScalars.contains(line[inner + 1]) {
                        current.append(line[inner + 1])
                        inner += 2
                    } else {
                        current.append(line[inner])
                        inner += 1
                    }
                }
                inToken = true
                index = found + 1
                continue
            }
            current.append(scalar)
            inToken = true
            index += 1
        }
        flush()
        return result
    }

    static func isCommand(_ token: String, _ name: String) -> Bool {
        token == name || token.hasSuffix("/" + name)
    }

    /// Komut sözcüğünden önce gelebilenler: istem ("$", "user@host:~$"), sudo, env, "Komut:" gibi etiket.
    static func isPrefix(_ token: String) -> Bool {
        if ["$", "%", "#", "❯", "➜", "λ", "»", "sudo", "env", "command", "exec", "time", "nohup", "-E"].contains(token) { return true }
        if let last = token.unicodeScalars.last, "$#%>:".unicodeScalars.contains(last) { return true }
        if let first = token.unicodeScalars.first, first == "[" || first == "(" { return true }
        if let equals = token.firstIndex(of: "="), equals != token.startIndex,
           token[..<equals].unicodeScalars.allSatisfy({ $0.isASCIILetter || $0.isASCIIDigit || $0 == "_" }) { return true }
        return false
    }

    /// Satırda `names` komutlarından birinin dizini; önünde yalnız izin verilen sözcükler olabilir.
    static func commandIndex(_ tokens: [ShellToken], names: [String]) -> Int? {
        var prefixes = 0
        for (index, token) in tokens.enumerated() {
            if token.isOperator {
                prefixes = 0
                continue
            }
            if names.contains(where: { isCommand(token.text, $0) }) { return index }
            guard isPrefix(token.text), prefixes < 4 else { return nil }
            prefixes += 1
        }
        return nil
    }
}

// MARK: - ssh komutu

private struct SSHCommand {
    var destination: Destination
    var hostIsStrong: Bool
    var users: [(String, Bool)] = []
    var ports: [(Int, Bool)] = []
    var identityFile: String?
    var password: String?

    static let argumentOptions = Set("BbcDEeFIiJLlmOoPpQRSWw".unicodeScalars)
    static let flagOptions = Set("46AaCfGgKkMNnqsTtVvXxYy".unicodeScalars)

    static func parse(_ tokens: [ShellToken]) -> SSHCommand? {
        guard var index = Shell.commandIndex(tokens, names: ["ssh", "sshpass"]) else { return nil }
        var password: String?
        if Shell.isCommand(tokens[index].text, "sshpass") {
            index += 1
            while index < tokens.count, !tokens[index].isOperator {
                let text = tokens[index].text
                guard text.hasPrefix("-"), text.count > 1 else { break }
                let flag = text.dropFirst().first
                let attached = String(text.dropFirst(2))
                if flag == "p" || flag == "f" || flag == "d" || flag == "P" {
                    var value: String? = attached.isEmpty ? nil : attached
                    if value == nil, index + 1 < tokens.count, !tokens[index + 1].isOperator {
                        index += 1
                        value = tokens[index].text
                    }
                    if flag == "p" { password = value }
                }
                index += 1
            }
            guard index < tokens.count, Shell.isCommand(tokens[index].text, "ssh") else { return nil }
        }

        var users: [(String, Bool)] = []
        var ports: [(Int, Bool)] = []
        var identityFile: String?
        var destination: Destination?
        var hostIsStrong = false
        var sawOption = false
        var hasRemoteCommand = false

        func take(_ text: String) -> Bool {
            guard let parsed = target(text) else { return false }
            destination = parsed.destination
            hostIsStrong = !parsed.destination.isSingleLabel
            if let user = parsed.destination.user { users.append((user, Check.sshUser(user))) }
            if let port = parsed.destination.port { ports.append((port, parsed.portIsStrong)) }
            return true
        }

        func option(_ flag: Unicode.Scalar, _ argument: String) {
            switch flag {
            case "p":
                if let port = Values.port(Text.scalars(argument)[...]), String(port) == argument { ports.append((port, true)) }
            case "l":
                if !argument.isEmpty { users.append((argument, Check.sshUser(argument))) }
            case "i":
                if identityFile == nil, !argument.isEmpty { identityFile = argument }
            case "o":
                let scalars = Text.scalars(argument)
                guard let split = scalars.firstIndex(where: { $0 == "=" || $0.isSpaceOrTab }) else { return }
                let key = Text.string(Text.folded(scalars[..<split]))
                var value = scalars[(split + 1)...]
                while let first = value.first, first == "=" || first.isSpaceOrTab { value = value.dropFirst() }
                let text = Text.string(Text.trim(value))
                switch key {
                case "port":
                    if let port = Values.port(Text.scalars(text)[...]), String(port) == text { ports.append((port, true)) }
                case "user":
                    if !text.isEmpty { users.append((text, Check.sshUser(text))) }
                case "identityfile":
                    if identityFile == nil, !text.isEmpty { identityFile = text }
                default:
                    break
                }
            default:
                break
            }
        }

        index += 1
        while index < tokens.count {
            let token = tokens[index]
            if token.isOperator { break }
            let text = token.text
            if text == "--" {
                index += 1
                if destination == nil, index < tokens.count, !tokens[index].isOperator {
                    guard take(tokens[index].text) else { return nil }
                    index += 1
                }
                hasRemoteCommand = index < tokens.count && !tokens[index].isOperator
                break
            }
            if text.hasPrefix("-"), text.unicodeScalars.count > 1 {
                sawOption = true
                let flags = Array(text.unicodeScalars.dropFirst())
                var position = 0
                while position < flags.count {
                    let flag = flags[position]
                    if argumentOptions.contains(flag) {
                        if position + 1 < flags.count {
                            option(flag, Text.string(flags[(position + 1)...]))
                        } else if index + 1 < tokens.count, !tokens[index + 1].isOperator {
                            index += 1
                            option(flag, tokens[index].text)
                        }
                        break
                    }
                    guard flagOptions.contains(flag) else { break }
                    position += 1
                }
                index += 1
                continue
            }
            if destination == nil {
                guard take(text) else { return nil }
                index += 1
                continue
            }
            hasRemoteCommand = true
            break
        }
        guard let destination else { return nil }
        // "ssh ile bağlanın": noktasız tek sözcük, kullanıcısız, seçeneksiz ve ardından başka sözcük.
        if destination.isSingleLabel, destination.user == nil, !sawOption, hasRemoteCommand { return nil }
        return SSHCommand(
            destination: destination, hostIsStrong: hostIsStrong, users: users, ports: ports,
            identityFile: identityFile, password: password
        )
    }

    /// Hedef sözcüğü. "kullanıcı@adres:port" ssh sözdizimi değildir; port alınır ama emin değildir.
    static func target(_ text: String) -> (destination: Destination, portIsStrong: Bool)? {
        if text.lowercased().hasPrefix("ssh://") {
            guard let url = Address.url(text, ipv6: true) else { return nil }
            return (url.destination, true)
        }
        guard let destination = Address.destination(text, ipv6: true) else { return nil }
        return (destination, false)
    }
}

// MARK: - openfortivpn komutu

private struct FortiCommand {
    var destination: Destination?
    var username: String?
    var password: String?
    var realm: String?
    var certificates: [String] = []

    static let longWithArgument: Set<String> = [
        "config", "otp", "otp-prompt", "otp-delay", "username", "password", "pinentry", "realm", "ifname", "trusted-cert",
        "user-cert", "user-key", "ca-file", "cipher-list", "min-tls", "pppd-log", "pppd-plugin", "pppd-ipparam",
        "pppd-ifname", "pppd-call", "ppp-system",
    ]

    static func parse(_ tokens: [ShellToken]) -> FortiCommand? {
        guard var index = Shell.commandIndex(tokens, names: ["openfortivpn"]) else { return nil }
        var command = FortiCommand()
        var found = false

        func apply(_ name: String, _ value: String) {
            guard !value.isEmpty else { return }
            switch name {
            case "u", "username": command.username = command.username ?? value
            case "p", "password": command.password = command.password ?? value
            case "realm": command.realm = command.realm ?? value
            case "trusted-cert":
                if let digest = ProfileValidator.normalizeFingerprint(value) { command.certificates.append(digest) }
            default: return
            }
            found = true
        }

        index += 1
        while index < tokens.count, !tokens[index].isOperator {
            let text = tokens[index].text
            if text.hasPrefix("--") {
                let body = text.dropFirst(2)
                if let equals = body.firstIndex(of: "=") {
                    apply(String(body[..<equals]), String(body[body.index(after: equals)...]))
                } else if longWithArgument.contains(String(body)), index + 1 < tokens.count, !tokens[index + 1].isOperator {
                    index += 1
                    apply(String(body), tokens[index].text)
                }
            } else if text.hasPrefix("-"), text.count > 1 {
                let flag = String(text.dropFirst().prefix(1))
                let attached = String(text.dropFirst(2))
                if ["u", "p", "c", "o"].contains(flag) {
                    var value = attached
                    if value.isEmpty, index + 1 < tokens.count, !tokens[index + 1].isOperator {
                        index += 1
                        value = tokens[index].text
                    }
                    apply(flag, value)
                }
            } else if command.destination == nil, let destination = Address.destination(text, ipv6: false), destination.user == nil {
                command.destination = destination
                found = true
            }
            index += 1
        }
        return found ? command : nil
    }
}

// MARK: - ~/.ssh/config

private enum SSHConfig {
    static let keywords: Set<String> = [
        "host", "match", "hostname", "user", "port", "identityfile", "identitiesonly", "proxyjump", "proxycommand",
        "forwardagent", "serveraliveinterval", "serveralivecountmax", "stricthostkeychecking", "userknownhostsfile",
        "localforward", "remoteforward", "dynamicforward", "compression", "loglevel", "addkeystoagent", "usekeychain",
        "preferredauthentications", "pubkeyauthentication", "passwordauthentication", "controlmaster", "controlpath",
        "controlpersist", "connecttimeout", "requesttty", "sendenv", "setenv", "certificatefile", "hostkeyalgorithms",
        "kexalgorithms", "ciphers", "macs", "tcpkeepalive", "batchmode", "hostkeyalias", "include", "canonicalizehostname",
    ]

    /// "Anahtar değer" ya da "Anahtar=değer" (iki noktayla değil). Değerin dış çift tırnağı atılır.
    static func line(_ line: Scalars, _ folded: Scalars) -> (key: String, value: ScalarSlice)? {
        guard let (word, end) = Text.word(folded, at: 0), keywords.contains(word) else { return nil }
        var index = end
        var sawSeparator = false
        while index < line.count, line[index].isSpaceOrTab || line[index] == "=" {
            index += 1
            sawSeparator = true
        }
        guard sawSeparator, index < line.count, line[index] != ":" else { return nil }
        var value = Text.trim(line[index...])
        if value.count >= 2, value.first == "\"", value.last == "\"" { value = value.dropFirst().dropLast() }
        return (word, value)
    }

    /// "Host desen..." ya da "Match ..." başlığı.
    static func header(_ line: Scalars, _ folded: Scalars) -> (isMatch: Bool, patterns: [String])? {
        guard let entry = Self.line(line, folded), entry.key == "host" || entry.key == "match" else { return nil }
        let patterns = Text.tokens(entry.value).map { token -> String in
            let (inner, _) = Values.stripOuterPair(token)
            return Text.string(inner)
        }
        return patterns.isEmpty ? nil : (entry.key == "match", patterns)
    }

    /// Başlıktan sonraki ilk dolu satır girintili ya da ayar satırıysa bu bir ayar bloğudur.
    static func blockFollows(_ lines: [Scalars], after index: Int) -> Bool {
        var next = index + 1
        while next < lines.count {
            let trimmed = Text.trim(lines[next][...])
            if trimmed.isEmpty || trimmed.first == "#" {
                next += 1
                continue
            }
            if lines[next].first?.isSpaceOrTab == true { return true }
            let array = Array(trimmed)
            guard let entry = line(array, Text.folded(array)) else { return false }
            return entry.key != "host" && entry.key != "match"
        }
        return false
    }
}

// MARK: - Satır işleyicisi (iki kip için ortak)

private protocol LineRun {
    var lines: [Scalars] { get }
    var consumed: [Bool] { get set }
    var grammar: LabelGrammar { get }
    mutating func assign(_ field: Field, _ region: ScalarSlice, _ form: Form) -> Bool
    mutating func assignPair(_ region: ScalarSlice)
    mutating func scanExtras(_ part: ScalarSlice)
}

extension LineRun {
    /// Satır başında etiket tanındıysa true (değer geçersiz olsa da satır başka biçimde okunmaz).
    mutating func processLabels(_ line: Scalars, _ folded: Scalars, at index: Int) -> Bool {
        let hits = grammar.hits(line: line, folded: folded, at: 0)
        guard !hits.isEmpty else { return false }
        if let first = hits.first(where: \.explicit) {
            handleExplicit(first, line, folded, at: index)
            return true
        }
        for hit in hits where hit.field != .foreign {
            if assign(hit.field, Values.trimRegion(line[hit.valueStart...]), .spaced) {
                scanExtras(line[...])
                return true
            }
        }
        return false
    }

    /// Bir satırdaki ardışık "etiket: değer" çiftleri. Şifre satırın kalanını alır; diğer değerler bir sonraki
    /// etikette biter.
    private mutating func handleExplicit(_ first: LabelHit, _ line: Scalars, _ folded: Scalars, at index: Int) {
        var hit = first
        var secretStart: Int?
        var labelStart = 0
        while true {
            let isSecret = hit.field == .password || hit.field == .passphrase || hit.isUserPasswordPair || hit.field == .foreign
            var start = hit.valueStart
            while start < line.count, line[start].isSpaceOrTab { start += 1 }
            let end = isSecret ? line.count : regionEnd(line, folded, from: start)
            if isSecret, secretStart == nil { secretStart = labelStart }
            let region = isSecret ? Text.trim(line[start..<end]) : Values.trimRegion(line[start..<end])
            if region.isEmpty {
                if hit.field != .foreign, !hit.isUserPasswordPair, let value = nextLineValue(after: index) {
                    _ = assign(hit.field, value[...], .nextLine)
                }
            } else if hit.isUserPasswordPair {
                assignPair(region)
            } else if hit.field != .foreign {
                _ = assign(hit.field, region, .explicit)
            }
            guard end < line.count, let next = grammar.hits(line: line, folded: folded, at: end).first(where: \.explicit) else { break }
            labelStart = end
            hit = next
        }
        scanExtras(line[..<(secretStart ?? line.count)])
    }

    /// Değer bölgesinin sonu: boşluk ya da ",;|" ardından gelen ilk "etiket:" (bilinen ya da bilinmeyen).
    private func regionEnd(_ line: Scalars, _ folded: Scalars, from start: Int) -> Int {
        var index = start + 1
        while index < line.count {
            let previous = line[index - 1]
            if previous.isSpaceOrTab || previous == "," || previous == ";" || previous == "|", !line[index].isSpaceOrTab,
               isCut(line, folded, at: index) {
                return index
            }
            index += 1
        }
        return line.count
    }

    private func isCut(_ line: Scalars, _ folded: Scalars, at index: Int) -> Bool {
        guard line[index].isLetterOrDigit || line[index].isEmphasis else { return false }
        var cursor = index
        while cursor < line.count, line[cursor].isEmphasis { cursor += 1 }
        if cursor < line.count, line[cursor].properties.isAlphabetic {
            let start = cursor
            while cursor < line.count, cursor - start < 32,
                  line[cursor].isLetterOrDigit || line[cursor] == "-" || line[cursor] == "_" || line[cursor].isCombiningMark {
                cursor += 1
            }
            while cursor < line.count, line[cursor].isEmphasis { cursor += 1 }
            if cursor < line.count, line[cursor] == ":", cursor + 1 == line.count || line[cursor + 1].isSpaceOrTab { return true }
        }
        return grammar.hits(line: line, folded: folded, at: index).contains { $0.explicit }
    }

    /// "Şifre:" boş kaldıysa bir sonraki dolu satır, kendisi etiket, komut ya da başlık değilse değerdir.
    private mutating func nextLineValue(after index: Int) -> Scalars? {
        var next = index + 1
        while next < lines.count, Text.trim(lines[next][...]).isEmpty { next += 1 }
        guard next < lines.count, !consumed[next], let line = LineCleaner.clean(lines[next]) else { return nil }
        let folded = Text.folded(line)
        guard grammar.hits(line: line, folded: folded, at: 0).isEmpty, !Text.hasUnknownLabelPrefix(line),
              !Text.containsWord(folded, Text.scalars("ssh")), !Text.containsWord(folded, Text.scalars("openfortivpn")) else { return nil }
        consumed[next] = true
        return line
    }
}

/// Etiketsiz "kullanıcı / şifre" satırı: tek sözcük, eğik çizgi, tek sözcük.
private enum Pairs {
    static func unlabeled(_ line: Scalars) -> (String, String)? {
        let tokens = Text.tokens(line[...])
        guard tokens.count == 3, tokens[1].count == 1, tokens[1].first == "/" else { return nil }
        let user = Text.string(tokens[0])
        guard Check.sshUser(user), !user.unicodeScalars.allSatisfy(\.isASCIIDigit), !Values.isPlaceholder(tokens[2]) else { return nil }
        // "TCP / UDP", "Evet / Hayır": büyük harfli kısaltma ya da sıradan seçenek sözcükleri.
        let letters = tokens[0].filter(\.isASCIILetter)
        guard letters.isEmpty || letters.contains(where: { $0 >= "a" && $0 <= "z" }) else { return nil }
        let words = [tokens[0], tokens[2]].map { Text.string(Text.folded($0)) }
        guard !words.contains(where: optionWords.contains) else { return nil }
        return (user, Text.string(tokens[2]))
    }

    static let optionWords: Set<String> = [
        "evet", "hayir", "yes", "no", "var", "yok", "acik", "kapali", "on", "off", "true", "false", "aktif", "pasif",
        "enabled", "disabled", "tcp", "udp", "http", "https", "ssh", "sftp", "ftp", "ipv4", "ipv6", "giris", "cikis",
        "okuma", "yazma", "read", "write", "in", "out",
    ]

    /// "Kullanıcı/Şifre: admin/abc" değeri. Kullanıcı adında "/" ve ":" olamaz: önce "/", sonra ":", sonra boşluk.
    static func split(_ region: ScalarSlice) -> (user: String, password: ScalarSlice, exact: Bool)? {
        let cut: ScalarSlice.Index?
        var exact = false
        if let slash = region.firstIndex(of: "/") {
            cut = slash
            exact = true
        } else if let colon = region.firstIndex(of: ":") {
            cut = colon
        } else {
            cut = region.firstIndex(where: { $0.isSpaceOrTab })
        }
        guard let cut else { return nil }
        let user = Text.string(Values.cleanToken(Text.trim(region[..<cut])))
        let password = Text.trim(region[(cut + 1)...])
        guard !user.isEmpty, !password.isEmpty else { return nil }
        return (user, password, exact)
    }
}

/// "SHA256:" ile 43 base64 karakter (256 bit; son karakterin alt iki biti sıfır).
private enum Fingerprints {
    static let prefix = Text.scalars("sha256:")
    static let finals = Set("AEIMQUYcgkosw048".unicodeScalars)

    static func ssh(in part: ScalarSlice) -> [String] {
        let scalars = Array(part)
        var result: [String] = []
        var index = 0
        while index + prefix.count + 43 <= scalars.count {
            guard Text.fold(scalars[index]) == "s", index == 0 || !scalars[index - 1].isLetterOrDigit,
                  Text.hasPrefix(Text.folded(scalars[index..<(index + prefix.count)]), prefix, at: 0) else {
                index += 1
                continue
            }
            let start = index + prefix.count
            var end = start
            while end < scalars.count, end - start < 45, scalars[end].isBase64, scalars[end] != "=" { end += 1 }
            if end - start == 43, finals.contains(scalars[end - 1]) {
                var after = end
                if after < scalars.count, scalars[after] == "=" { after += 1 }
                if after == scalars.count || !scalars[after].isBase64 {
                    result.append("SHA256:" + Text.string(scalars[start..<end]))
                }
            }
            index = max(index + 1, end)
        }
        return result
    }

    /// Önek olmadan yazılmış parmak izi ("Parmak izi: abc...").
    static func bare(_ token: ScalarSlice) -> String? {
        var body = token
        if body.last == "=" { body = body.dropLast() }
        guard body.count == 43, body.allSatisfy({ $0.isBase64 && $0 != "=" }), let last = body.last, finals.contains(last) else { return nil }
        return "SHA256:" + Text.string(body)
    }
}

// MARK: - Sunucu kipi

private struct ServerRun: LineRun {
    let lines: [Scalars]
    var consumed: [Bool]
    let grammar = Grammars.server
    let document: PasteDocument

    var alias = Candidates<String>()
    var host = Candidates<String>()
    var port = Candidates<Int>()
    var username = Candidates<String>()
    var password = Candidates<String>()
    var passphrase = Candidates<String>()
    var identityFile: String?
    var fingerprints: [String] = []
    var pendingPairs: [(String, String)] = []

    init(document: PasteDocument) {
        self.document = document
        lines = document.lines
        consumed = Array(repeating: false, count: document.lines.count)
    }

    mutating func parse() -> PastedServer {
        var index = 0
        while index < lines.count { index = step(index) }
        // Etiketsiz "root / şifre" yalnız metinde bir sunucu adresi varsa anlamlıdır.
        if host.result != nil {
            for (user, secret) in pendingPairs {
                username.add(user, strong: false)
                password.add(secret, strong: false)
            }
        }
        return PastedServer(
            alias: alias.result, host: host.result, port: port.result, username: username.result,
            password: password.result, privateKey: document.privateKey, keyPassphrase: passphrase.result,
            identityFile: identityFile, fingerprints: fingerprints, isPuTTYKey: document.hasPuTTYKey
        )
    }

    private mutating func step(_ index: Int) -> Int {
        if consumed[index] { return index + 1 }
        guard let line = LineCleaner.clean(lines[index]) else { return index + 1 }
        let folded = Text.folded(line)
        if let header = SSHConfig.header(line, folded), SSHConfig.blockFollows(lines, after: index) {
            return configBlock(from: index, patterns: header.isMatch ? [] : header.patterns)
        }
        if let last = command(line, folded, at: index) { return last + 1 }
        if processLabels(line, folded, at: index) { return index + 1 }
        scanExtras(line[...])
        if let pair = Pairs.unlabeled(line) {
            pendingPairs.append(pair)
            return index + 1
        }
        if !Text.hasUnknownLabelPrefix(line) { freeForm(line) }
        return index + 1
    }

    // MARK: ssh komutu

    private mutating func command(_ line: Scalars, _ folded: Scalars, at index: Int) -> Int? {
        guard Text.containsWord(folded, Text.scalars("ssh")) || Text.containsWord(folded, Text.scalars("sshpass")) else { return nil }
        // "Şifre: ssh..." bir komut değil değerdir.
        if let hit = grammar.hits(line: line, folded: folded, at: 0).first(where: \.explicit), hit.field != .host { return nil }
        var text = line
        var last = index
        while text.last == "\\", last + 1 < lines.count, last - index < 20 {
            text.removeLast()
            text.append(" ")
            last += 1
            text.append(contentsOf: Text.trim(lines[last][...]))
        }
        guard let parsed = SSHCommand.parse(Shell.tokens(text)) else { return nil }
        for covered in index...last { consumed[covered] = true }
        host.add(parsed.destination.host, strong: parsed.hostIsStrong)
        for (user, strong) in parsed.users { username.add(user, strong: strong) }
        for (value, strong) in parsed.ports { port.add(value, strong: strong) }
        if identityFile == nil { identityFile = parsed.identityFile }
        if let secret = parsed.password, !secret.isEmpty { password.add(secret, strong: true) }
        return last
    }

    // MARK: ssh ayar bloğu

    private mutating func configBlock(from start: Int, patterns: [String]) -> Int {
        let name = patterns.first { !$0.hasPrefix("!") && !$0.unicodeScalars.contains { $0 == "*" || $0 == "?" } }
        var hostNames: [Destination] = []
        var users: [String] = []
        var ports: [Int] = []
        var identity: String?
        var index = start + 1
        while index < lines.count {
            let raw = lines[index]
            let trimmed = Text.trim(raw[...])
            if consumed[index] || trimmed.isEmpty || trimmed.first == "#" {
                index += 1
                continue
            }
            let line = Array(trimmed)
            let folded = Text.folded(line)
            if SSHConfig.header(line, folded) != nil { break }
            let entry = SSHConfig.line(line, folded)
            // Girintili ama bilinmeyen anahtar ("ForwardX11 yes") bloğa aittir; girintili etiket ("Şifre: x") değildir,
            // blok biter ve satır olağan yoldan okunur.
            if entry == nil {
                guard raw.first?.isSpaceOrTab == true, grammar.hits(line: line, folded: folded, at: 0).isEmpty else { break }
            }
            if let entry, name != nil {
                let value = Text.string(entry.value)
                switch entry.key {
                case "hostname":
                    if let destination = Address.destination(value, ipv6: true), destination.user == nil, destination.port == nil {
                        hostNames.append(destination)
                    }
                case "user":
                    if !value.isEmpty { users.append(value) }
                case "port":
                    if let number = Values.port(entry.value), String(number) == value { ports.append(number) }
                case "identityfile":
                    if identity == nil, !value.isEmpty { identity = value }
                default:
                    break
                }
            }
            index += 1
        }
        guard let name else { return index }
        if let hostName = hostNames.first {
            alias.add(name, strong: Check.alias(name))
            host.add(hostName.host, strong: !hostName.isSingleLabel)
        } else if let destination = Address.destination(name, ipv6: true), destination.user == nil, destination.port == nil {
            if destination.isSingleLabel {
                alias.add(name, strong: Check.alias(name))
                host.add(destination.host, strong: false)
            } else {
                host.add(destination.host, strong: true)
            }
        } else {
            alias.add(name, strong: Check.alias(name))
        }
        for user in users { username.add(user, strong: Check.sshUser(user)) }
        for value in ports { port.add(value, strong: true) }
        if identityFile == nil { identityFile = identity }
        return index
    }

    // MARK: Etiket değerleri

    mutating func assign(_ field: Field, _ region: ScalarSlice, _ form: Form) -> Bool {
        guard !region.isEmpty, !Values.isPlaceholder(region) else { return false }
        switch field {
        case .host: return assignHost(region, form)
        case .port: return assignPort(region, form)
        case .username: return assignUser(region, form)
        case .password: return Secrets.assign(&password, region, form)
        case .passphrase: return Secrets.assign(&passphrase, region, form)
        case .alias: return assignAlias(region, form)
        case .fingerprint: return assignFingerprint(region, form)
        case .identityFile: return assignIdentityFile(region, form)
        case .realm, .trustedCert, .foreign: return false
        }
    }

    private mutating func assignHost(_ region: ScalarSlice, _ form: Form) -> Bool {
        guard let (first, rest, count) = Values.splitFirst(region), form != .spaced || count == 1 else { return false }
        let token = Text.string(Values.cleanToken(first))
        let destination: Destination
        if token.lowercased().hasPrefix("ssh://") {
            guard let url = Address.url(token, ipv6: true) else { return false }
            destination = url.destination
        } else {
            guard let parsed = Address.destination(token, ipv6: true) else { return false }
            destination = parsed
        }
        if destination.isSingleLabel, count > 1 || form == .spaced { return false }
        let strong = form != .nextLine && !destination.isSingleLabel && (count == 1 || Values.isAnnotation(rest))
        host.add(destination.host, strong: strong)
        if let value = destination.port { port.add(value, strong: strong) }
        if let user = destination.user { username.add(user, strong: strong && Check.sshUser(user)) }
        return true
    }

    private mutating func assignPort(_ region: ScalarSlice, _ form: Form) -> Bool {
        guard let (first, rest, count) = Values.splitFirst(region), form != .spaced || count == 1,
              let value = Values.port(Values.cleanToken(first)) else { return false }
        port.add(value, strong: form != .nextLine && (count == 1 || Values.isAnnotation(rest)))
        return true
    }

    private mutating func assignUser(_ region: ScalarSlice, _ form: Form) -> Bool {
        guard let (first, rest, count) = Values.splitFirst(region), form != .spaced || count == 1 else { return false }
        let token = Values.cleanToken(first)
        let user = Text.string(token)
        guard !user.isEmpty, token.count <= 128, !Values.isPlaceholder(token) else { return false }
        let valid = Check.sshUser(user)
        if form == .spaced {
            guard valid, !Check.spacedStopWords.contains(Text.string(Text.folded(token))) else { return false }
        }
        let alone = count == 1 || Values.isAnnotation(rest)
        guard alone || Values.isListContinuation(first, rest) else { return false }
        username.add(user, strong: form == .explicit && valid && alone)
        return true
    }

    private mutating func assignAlias(_ region: ScalarSlice, _ form: Form) -> Bool {
        var value = region
        let (inner, stripped) = Values.stripOuterPair(value)
        if stripped { value = Text.trim(inner) }
        guard !value.isEmpty, value.count <= 64, !Values.isPlaceholder(value) else { return false }
        if form == .spaced, Text.tokens(value).count != 1 { return false }
        let text = Text.string(value)
        alias.add(text, strong: form == .explicit && Check.alias(text))
        return true
    }

    private mutating func assignFingerprint(_ region: ScalarSlice, _ form: Form) -> Bool {
        var found = Fingerprints.ssh(in: region)
        if found.isEmpty, let (first, _, _) = Values.splitFirst(region), let bare = Fingerprints.bare(Values.cleanToken(first)) {
            found = [bare]
        }
        for fingerprint in found { addFingerprint(fingerprint) }
        return !found.isEmpty
    }

    private mutating func assignIdentityFile(_ region: ScalarSlice, _ form: Form) -> Bool {
        guard identityFile == nil else { return true }
        var value: ScalarSlice
        if let first = region.first, first == "\"" || first == "'", let close = region.dropFirst().firstIndex(of: first) {
            value = region[(region.startIndex + 1)..<close]
        } else if let (first, _, _) = Values.splitFirst(region) {
            value = first
            while let last = value.last, last == "," || last == ";" { value = value.dropLast() }
        } else {
            return false
        }
        guard !value.isEmpty else { return false }
        identityFile = Text.string(value)
        return true
    }

    mutating func assignPair(_ region: ScalarSlice) {
        guard let pair = Pairs.split(region) else { return }
        username.add(pair.user, strong: pair.exact && Check.sshUser(pair.user))
        _ = Secrets.assign(&password, pair.password, pair.exact ? .explicit : .nextLine)
    }

    mutating func scanExtras(_ part: ScalarSlice) {
        for fingerprint in Fingerprints.ssh(in: part) { addFingerprint(fingerprint) }
    }

    private mutating func addFingerprint(_ value: String) {
        if !fingerprints.contains(value), fingerprints.count < 16 { fingerprints.append(value) }
    }

    // MARK: Etiketsiz satır

    /// Etiketsiz satırda adres: tek sözcüklük satırda "kullanıcı@adres:port", "adres:port", "[IPv6]:port", ssh://;
    /// cümle içinde yalnız portlu ya da IP'li biçim (emin değil).
    private mutating func freeForm(_ line: Scalars) {
        let tokens = Text.tokens(line[...])
        if tokens.count == 1 {
            let token = Text.string(Values.cleanToken(tokens[0]))
            guard let (destination, isURL) = flexible(token) else { return }
            let strong: Bool
            if destination.isSingleLabel {
                guard destination.port != nil || destination.user != nil else { return }
                strong = false
            } else if destination.port != nil || isURL {
                strong = true
            } else if destination.user != nil {
                strong = destination.isIP
            } else {
                guard destination.isIP else { return }
                strong = false
            }
            apply(destination, strong: strong)
            return
        }
        for raw in tokens {
            let token = Text.string(Values.cleanToken(raw))
            guard token.contains("@") || token.contains(":"), let (destination, isURL) = flexible(token),
                  !destination.isSingleLabel, destination.port != nil || isURL || (destination.user != nil && destination.isIP) else { continue }
            apply(destination, strong: false)
            return
        }
    }

    private func flexible(_ token: String) -> (Destination, Bool)? {
        if token.lowercased().hasPrefix("ssh://") {
            guard let url = Address.url(token, ipv6: true) else { return nil }
            return (url.destination, true)
        }
        guard let destination = Address.destination(token, ipv6: true) else { return nil }
        return (destination, false)
    }

    private mutating func apply(_ destination: Destination, strong: Bool) {
        host.add(destination.host, strong: strong)
        if let value = destination.port { port.add(value, strong: strong) }
        if let user = destination.user { username.add(user, strong: strong && Check.sshUser(user)) }
    }
}

private enum Secrets {
    /// Şifre ve anahtar parolası: değer olduğu gibi alınır; yalnız dıştaki eşleşen tırnak atılır, atıldıysa emin değil.
    /// Boşlukla ayrılmış biçimde tek sözcük olmalı ve harf dışı bir karakter içermeli ("Şifre değiştirildi" değer değil).
    static func assign(_ candidates: inout Candidates<String>, _ region: ScalarSlice, _ form: Form) -> Bool {
        var value = Text.trim(region)
        let (inner, stripped) = Values.stripOuterPair(value)
        if stripped { value = Text.trim(inner) }
        guard !value.isEmpty, !Values.isPlaceholder(value) else { return false }
        if form == .spaced {
            guard Text.tokens(region).count == 1, value.contains(where: { !$0.properties.isAlphabetic && !$0.isCombiningMark }) else { return false }
        }
        let text = Text.string(value)
        candidates.add(text, strong: form == .explicit && !stripped && !containsLabel(text))
        return true
    }

    /// Aynı satırda şifreden sonra başka alan gelmiş olabilir ("Şifre: abc Port: 22"): değer bozulmaz, emin değil sayılır.
    private static func containsLabel(_ text: String) -> Bool {
        text.firstMatch(
            of: #/(^|[\s,;|])(port|ip|host|hostname|server|sunucu|adres|user|username|login|kullanıcı|kullanıcı adı)\s*[:=]/#
                .ignoresCase()
        ) != nil
    }
}

// MARK: - VPN kipi

private struct VPNRun: LineRun {
    let lines: [Scalars]
    var consumed: [Bool]
    let grammar = Grammars.vpn

    var name = Candidates<String>()
    var host = Candidates<String>()
    var port = Candidates<Int>()
    var username = Candidates<String>()
    var password = Candidates<String>()
    var realm = Candidates<String>()
    var certificates: [String] = []
    var pendingPairs: [(String, String)] = []

    init(document: PasteDocument) {
        lines = document.lines
        consumed = Array(repeating: false, count: document.lines.count)
    }

    mutating func parse() -> PastedVPN {
        var index = 0
        while index < lines.count { index = step(index) }
        if host.result != nil {
            for (user, secret) in pendingPairs {
                username.add(user, strong: false)
                password.add(secret, strong: false)
            }
        }
        return PastedVPN(
            name: name.result, host: host.result, username: username.result, password: password.result,
            port: port.result, realm: realm.result, trustedCertificates: certificates
        )
    }

    private mutating func step(_ index: Int) -> Int {
        if consumed[index] { return index + 1 }
        guard let line = LineCleaner.clean(lines[index]) else { return index + 1 }
        let folded = Text.folded(line)
        if command(line, folded, at: index) { return index + 1 }
        if processLabels(line, folded, at: index) { return index + 1 }
        scanExtras(line[...])
        if let pair = Pairs.unlabeled(line) {
            pendingPairs.append(pair)
            return index + 1
        }
        if !Text.hasUnknownLabelPrefix(line) { freeForm(line) }
        return index + 1
    }

    private mutating func command(_ line: Scalars, _ folded: Scalars, at index: Int) -> Bool {
        guard Text.containsWord(folded, Text.scalars("openfortivpn")),
              grammar.hits(line: line, folded: folded, at: 0).first(where: \.explicit) == nil,
              let parsed = FortiCommand.parse(Shell.tokens(line)) else { return false }
        consumed[index] = true
        if let destination = parsed.destination {
            host.add(destination.host, strong: true)
            if let value = destination.port { port.add(value, strong: true) }
        }
        if let user = parsed.username { username.add(user, strong: Check.vpnUser(user)) }
        if let secret = parsed.password { password.add(secret, strong: true) }
        if let value = parsed.realm { realm.add(value, strong: Check.realm(value)) }
        for digest in parsed.certificates { addCertificate(digest) }
        return true
    }

    mutating func assign(_ field: Field, _ region: ScalarSlice, _ form: Form) -> Bool {
        guard !region.isEmpty, !Values.isPlaceholder(region) else { return false }
        switch field {
        case .host: return assignHost(region, form)
        case .port: return assignPort(region, form)
        case .username: return assignUser(region, form)
        case .password: return Secrets.assign(&password, region, form)
        case .alias: return assignName(region, form)
        case .realm: return assignRealm(region, form)
        case .trustedCert: return assignCertificates(region)
        case .passphrase, .fingerprint, .identityFile, .foreign: return false
        }
    }

    private mutating func assignHost(_ region: ScalarSlice, _ form: Form) -> Bool {
        guard let (first, rest, count) = Values.splitFirst(region), form != .spaced || count == 1 else { return false }
        let token = Text.string(Values.cleanToken(first))
        guard let (destination, urlRealm) = gateway(token) else { return false }
        if destination.isSingleLabel, count > 1 || form == .spaced { return false }
        let strong = form != .nextLine && !destination.isSingleLabel && (count == 1 || Values.isAnnotation(rest))
        apply(destination, realm: urlRealm, strong: strong)
        return true
    }

    private mutating func assignPort(_ region: ScalarSlice, _ form: Form) -> Bool {
        guard let (first, rest, count) = Values.splitFirst(region), form != .spaced || count == 1,
              let value = Values.port(Values.cleanToken(first)) else { return false }
        port.add(value, strong: form != .nextLine && (count == 1 || Values.isAnnotation(rest)))
        return true
    }

    private mutating func assignUser(_ region: ScalarSlice, _ form: Form) -> Bool {
        guard let (first, rest, count) = Values.splitFirst(region), form != .spaced || count == 1 else { return false }
        let token = Values.cleanToken(first)
        let user = Text.string(token)
        guard !user.isEmpty, token.count <= 128, !Values.isPlaceholder(token) else { return false }
        let valid = Check.vpnUser(user)
        if form == .spaced {
            guard valid, !Check.spacedStopWords.contains(Text.string(Text.folded(token))) else { return false }
        }
        let alone = count == 1 || Values.isAnnotation(rest)
        guard alone || Values.isListContinuation(first, rest) else { return false }
        username.add(user, strong: form == .explicit && valid && alone)
        return true
    }

    private mutating func assignName(_ region: ScalarSlice, _ form: Form) -> Bool {
        var value = region
        let (inner, stripped) = Values.stripOuterPair(value)
        if stripped { value = Text.trim(inner) }
        guard !value.isEmpty, value.count <= 64, !Values.isPlaceholder(value) else { return false }
        if form == .spaced, Text.tokens(value).count != 1 { return false }
        let text = Text.string(value)
        name.add(text, strong: form == .explicit && Check.vpnName(text))
        return true
    }

    private mutating func assignRealm(_ region: ScalarSlice, _ form: Form) -> Bool {
        guard let (first, rest, count) = Values.splitFirst(region), form != .spaced || count == 1 else { return false }
        let value = Text.string(Values.cleanToken(first))
        guard !value.isEmpty else { return false }
        realm.add(value, strong: form != .nextLine && Check.realm(value) && (count == 1 || Values.isAnnotation(rest)))
        return true
    }

    /// Tek özet (iki noktalı ya da boşluklu olabilir) ya da virgül/boşlukla ayrılmış birkaç özet.
    private mutating func assignCertificates(_ region: ScalarSlice) -> Bool {
        var body = Values.stripOuterPair(region).0
        let folded = Text.folded(body.prefix(8))
        for prefix in ["sha256:", "sha-256:"].map(Text.scalars) where folded.starts(with: prefix) {
            body = Text.trim(body.dropFirst(prefix.count))
        }
        if body.count <= 200, let digest = ProfileValidator.normalizeFingerprint(Text.string(body)) {
            addCertificate(digest)
            return true
        }
        var found = false
        for token in body.split(whereSeparator: { $0 == "," || $0 == ";" || $0.isSpaceOrTab }) {
            let cleaned = Values.cleanToken(token)
            if cleaned.count <= 200, let digest = ProfileValidator.normalizeFingerprint(Text.string(cleaned)) {
                addCertificate(digest)
                found = true
            }
        }
        return found
    }

    mutating func assignPair(_ region: ScalarSlice) {
        guard let pair = Pairs.split(region) else { return }
        username.add(pair.user, strong: pair.exact && Check.vpnUser(pair.user))
        _ = Secrets.assign(&password, pair.password, pair.exact ? .explicit : .nextLine)
    }

    /// Metindeki bağımsız 64 onaltılık (ya da iki noktalı 95 karakter) dizi; satırın tamamı boşluklu özetse o da.
    mutating func scanExtras(_ part: ScalarSlice) {
        let trimmed = Text.trim(part)
        if trimmed.count >= 64, trimmed.count <= 200, let digest = ProfileValidator.normalizeFingerprint(Text.string(trimmed)) {
            addCertificate(digest)
            return
        }
        var start: Int?
        let scalars = Array(part)
        for index in 0...scalars.count {
            let inToken = index < scalars.count && (scalars[index].isASCIILetter || scalars[index].isASCIIDigit || scalars[index] == ":")
            if inToken {
                if start == nil { start = index }
                continue
            }
            if let begin = start, index - begin == 64 || index - begin == 95,
               let digest = ProfileValidator.normalizeFingerprint(Text.string(scalars[begin..<index])) {
                addCertificate(digest)
            }
            start = nil
        }
    }

    private mutating func addCertificate(_ digest: String) {
        if !certificates.contains(digest), certificates.count < 16 { certificates.append(digest) }
    }

    /// Tek sözcüklük satırda https adresi ya da "adres:port" emin; çıplak adres emin değil. Cümle içinde yalnız https.
    private mutating func freeForm(_ line: Scalars) {
        let tokens = Text.tokens(line[...])
        if tokens.count == 1 {
            let token = Text.string(Values.cleanToken(tokens[0]))
            guard let (destination, urlRealm) = gateway(token), destination.user == nil, !destination.isSingleLabel else { return }
            let isURL = token.contains("://")
            apply(destination, realm: urlRealm, strong: isURL || destination.port != nil)
            return
        }
        for raw in tokens {
            let token = Text.string(Values.cleanToken(raw))
            guard token.contains("://"), let (destination, urlRealm) = gateway(token), !destination.isSingleLabel else { continue }
            apply(destination, realm: urlRealm, strong: false)
            return
        }
    }

    /// VPN adresi: https/http adresi (yol ve sorgu atılır, ?realm= okunur) ya da "adres[:port]". IPv6 desteklenmez.
    private func gateway(_ token: String) -> (Destination, String?)? {
        if token.contains("://") {
            guard let url = Address.url(token, ipv6: false), url.scheme != "ssh" else { return nil }
            return (url.destination, url.realm)
        }
        guard let destination = Address.destination(token, ipv6: false), destination.user == nil else { return nil }
        return (destination, nil)
    }

    private mutating func apply(_ destination: Destination, realm urlRealm: String?, strong: Bool) {
        host.add(destination.host, strong: strong)
        if let value = destination.port { port.add(value, strong: strong) }
        if let value = urlRealm { realm.add(value, strong: strong && Check.realm(value)) }
    }
}
