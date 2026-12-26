import Foundation
import Security

/// Kod imzası şartı metinleri. Şart `NSXPCConnection.setCodeSigningRequirement`'a verilmeden önce
/// `SecRequirementCreateWithString` ile doğrulanır; geçersiz metin istisna fırlattırır.
public enum SigningRequirement {
    public static func isValid(_ text: String) -> Bool {
        var requirement: SecRequirement?
        return !text.isEmpty && text.utf8.count <= 4096
            && SecRequirementCreateWithString(text as CFString, [], &requirement) == errSecSuccess && requirement != nil
    }

    /// Dize içinde kullanılacak değerden tırnak, ters bölü ve denetim karakterlerini dışlar; bulunursa nil.
    static func quoted(_ value: String) -> String? {
        guard !value.isEmpty, value.unicodeScalars.allSatisfy({ $0.isASCII && $0.value >= 0x20 && $0 != "\"" && $0 != "\\" }) else {
            return nil
        }
        return "\"\(value)\""
    }

    /// Şart tek bir derlemeye sabitlenmiş mi: metin, `requirement(identifier:teamID:cdhash:)`'ın cdhash'li olarak
    /// ürettiği biçimle birebir aynı olmalı (`identifier "…" [and anchor apple generic and certificate leaf[subject.OU] =
    /// "…"] and cdhash H"<40 küçük onaltılık>"`). cdhash'i "veya" ile, parantezle ya da ek koşulla bırakan, büyük harfli
    /// ya da kimliksiz şart sabitlenmiş sayılmaz.
    public static func isPinned(_ text: String) -> Bool {
        let cdhashPrefix = " and cdhash H\""
        guard isValid(text), text.hasPrefix("identifier \""), text.hasSuffix("\""),
              let marker = text.range(of: cdhashPrefix, options: .backwards) else { return false }
        let cdhash = String(text[marker.upperBound..<text.index(before: text.endIndex)])
        let head = String(text[..<marker.lowerBound])
        let teamPrefix = " and anchor apple generic and certificate leaf[subject.OU] = \""
        var identifierPart = head
        var teamID: String?
        if let team = head.range(of: teamPrefix, options: .backwards), head.hasSuffix("\"") {
            teamID = String(head[team.upperBound..<head.index(before: head.endIndex)])
            identifierPart = String(head[..<team.lowerBound])
        }
        guard identifierPart.hasPrefix("identifier \""), identifierPart.hasSuffix("\""), identifierPart.count > "identifier \"\"".count else {
            return false
        }
        let identifier = String(identifierPart.dropFirst("identifier \"".count).dropLast())
        guard cdhash == cdhash.lowercased() else { return false }
        return requirement(identifier: identifier, teamID: teamID, cdhash: cdhash) == text
    }

    /// `identifier "<kimlik>"` ve varsa ekip, varsa cdhash. Ekip kimliği 10 karakterlik harf-rakamdır.
    public static func requirement(identifier: String, teamID: String?, cdhash: String?) -> String? {
        guard let id = quoted(identifier) else { return nil }
        var parts = ["identifier \(id)"]
        if let teamID {
            guard teamID.count == 10, teamID.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }) else { return nil }
            parts.append("anchor apple generic")
            parts.append("certificate leaf[subject.OU] = \"\(teamID)\"")
        }
        if let cdhash {
            guard cdhash.count == 40, cdhash.allSatisfy({ $0.isHexDigit && $0.isASCII }) else { return nil }
            parts.append("cdhash H\"\(cdhash.lowercased())\"")
        }
        return parts.joined(separator: " and ")
    }
}
