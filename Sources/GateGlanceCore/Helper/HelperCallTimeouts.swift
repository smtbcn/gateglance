import Foundation

/// Yardımcı çağrılarının en uzun bekleme süreleri. Yardımcı yanıt vermezse (takılmış, kilitlenmiş) çağıran süresiz
/// beklemez; süre dolunca çağrı `helperUnavailable` ile biter.
public struct HelperCallTimeouts: Equatable, Sendable {
    /// Sistem onayı beklemeyen çağrılar (liste, aç, kapat, durum...).
    public var ordinary: Duration
    /// Onayın dış biçimini taşıyan çağrılar: yardımcı onay penceresini açtırıp kullanıcının yanıtını bekleyebilir.
    public var approval: Duration

    public init(ordinary: Duration, approval: Duration) {
        self.ordinary = ordinary
        self.approval = approval
    }

    public static let standard = HelperCallTimeouts(ordinary: .seconds(10), approval: .seconds(300))
}

extension Duration {
    /// `DispatchTime` için nanosaniye (negatifse 0).
    var dispatchInterval: DispatchTimeInterval {
        let parts = components
        let nanoseconds = parts.seconds.multipliedReportingOverflow(by: 1_000_000_000)
        guard !nanoseconds.overflow else { return .never }
        let total = nanoseconds.partialValue.addingReportingOverflow(parts.attoseconds / 1_000_000_000)
        guard !total.overflow else { return .never }
        return .nanoseconds(Int(clamping: max(total.partialValue, 0)))
    }
}

/// Bir sürekliliği yalnız bir kez sürdürür: yanıt, bağlantı hatası ve zaman aşımından ilk gelen kazanır; sonrakiler
/// yok sayılır. Zaman aşımı yanıtla birlikte iptal edilir.
public final class TimedResume<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Value, Error>?
    private var timer: DispatchWorkItem?

    public init(_ continuation: CheckedContinuation<Value, Error>) { self.continuation = continuation }

    /// `timeout` sonra `error` ile biter (o ana dek yanıt gelmediyse).
    public func expire(after timeout: Duration, with error: Error) {
        let item = DispatchWorkItem { [weak self] in self?.resume(.failure(error)) }
        lock.lock()
        let alreadyDone = continuation == nil
        if !alreadyDone { timer = item }
        lock.unlock()
        guard !alreadyDone else { return }
        let interval = timeout.dispatchInterval
        if case .never = interval { return }
        DispatchQueue.global().asyncAfter(deadline: .now() + interval, execute: item)
    }

    public func resume(_ result: Result<Value, Error>) {
        lock.lock()
        let pending = continuation
        continuation = nil
        let pendingTimer = timer
        timer = nil
        lock.unlock()
        pendingTimer?.cancel()
        pending?.resume(with: result)
    }
}
