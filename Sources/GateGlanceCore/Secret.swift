import Foundation

/// Şifre taşıyan tip. Değeri yazdırma, dump, yansıma ve metin birleştirmede görünmez.
/// Codable değildir: diske ya da UserDefaults'a yazılamaz.
/// Baytlar kendi tamponunda durur ve nesne yok edilirken `memset_s` ile sıfırlanır.
public final class Secret: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable, @unchecked Sendable {
    private let storage: UnsafeMutablePointer<UInt8>
    private let capacity: Int
    public let byteCount: Int

    public init(_ value: String) {
        let count = value.utf8.count
        capacity = max(count, 1)
        storage = .allocate(capacity: capacity)
        storage.initialize(repeating: 0, count: capacity)
        var index = 0
        for byte in value.utf8 {
            storage[index] = byte
            index += 1
        }
        byteCount = count
    }

    public init(bytes: UnsafeRawBufferPointer) {
        capacity = max(bytes.count, 1)
        storage = .allocate(capacity: capacity)
        storage.initialize(repeating: 0, count: capacity)
        if let base = bytes.baseAddress, bytes.count > 0 {
            UnsafeMutableRawPointer(storage).copyMemory(from: base, byteCount: bytes.count)
        }
        byteCount = bytes.count
    }

    public init(data: Data) {
        capacity = max(data.count, 1)
        storage = .allocate(capacity: capacity)
        storage.initialize(repeating: 0, count: capacity)
        let target = UnsafeMutableRawPointer(storage)
        data.withUnsafeBytes { raw in
            if let base = raw.baseAddress, raw.count > 0 { target.copyMemory(from: base, byteCount: raw.count) }
        }
        byteCount = data.count
    }

    deinit {
        memset_s(storage, capacity, 0, capacity)
        storage.deallocate()
    }

    public var isEmpty: Bool { byteCount == 0 }

    /// Baytlara tampondan, kopyasız erişir. Tüketim noktalarında (boruya yazma, mühürleme) kullanılır.
    public func withUnsafeBytes<R>(_ body: (UnsafeRawBufferPointer) throws -> R) rethrows -> R {
        try body(UnsafeRawBufferPointer(start: storage, count: byteCount))
    }

    /// Değeri açıkça ister. Yalnız arayüz ve testlerde; tüketim yolunda `withUnsafeBytes` kullanılır.
    public func revealed() -> String {
        String(decoding: UnsafeBufferPointer(start: storage, count: byteCount), as: UTF8.self)
    }

    /// XPC'ye verilecek kopya. Tampon, son başvuru bırakılınca `memset_s` ile sıfırlanıp serbest bırakılır.
    /// `Data` değil `NSData`: küçük `Data` değerleri baytları kendi içine kopyalar ve o kopya sıfırlanamaz.
    public func wipingCopy() -> NSData {
        let size = max(byteCount, 1)
        let buffer = UnsafeMutableRawPointer.allocate(byteCount: size, alignment: 1)
        buffer.initializeMemory(as: UInt8.self, repeating: 0, count: size)
        buffer.copyMemory(from: storage, byteCount: byteCount)
        return NSData(bytesNoCopy: buffer, length: byteCount) { pointer, _ in
            memset_s(pointer, size, 0, size)
            pointer.deallocate()
        }
    }

    /// XPC'den gelen baytları kendi tamponuna kopyalar.
    public convenience init(nsData: NSData) {
        self.init(bytes: UnsafeRawBufferPointer(start: nsData.bytes, count: nsData.length))
    }

    func contains(byte: UInt8) -> Bool {
        UnsafeBufferPointer(start: storage, count: byteCount).contains(byte)
    }

    public var description: String { "‹gizli›" }
    public var debugDescription: String { "‹gizli›" }
    public var customMirror: Mirror { Mirror(self, children: [], displayStyle: .class) }
}
