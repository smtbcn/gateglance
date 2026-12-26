import Foundation

/// Şifre taşıyan tip. Değeri yazdırma, dump, yansıma ve metin birleştirmede görünmez.
/// Codable değildir: diske ya da UserDefaults'a yazılamaz.
public struct Secret: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable, Sendable {
    private let bytes: [UInt8]

    public init(_ value: String) {
        bytes = Array(value.utf8)
    }

    public var isEmpty: Bool { bytes.isEmpty }
    public var byteCount: Int { bytes.count }

    /// Değeri açıkça ister. Yalnız doğrulama ve tüketim noktalarında çağrılır.
    public func revealed() -> String {
        String(decoding: bytes, as: UTF8.self)
    }

    func contains(byte: UInt8) -> Bool { bytes.contains(byte) }

    public var description: String { "‹gizli›" }
    public var debugDescription: String { "‹gizli›" }
    public var customMirror: Mirror { Mirror(self, children: [], displayStyle: .struct) }
}
