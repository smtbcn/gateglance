import Foundation
import GateGlanceCore
import Network

/// Canlılık denetimi: "adres:port" için TCP bağlantısı kurulabiliyor mu. Uygulama yapar, yardımcı (root) değil.
enum TCPProbe {
    static func check(address: String, timeout: Duration = .seconds(5)) async -> Bool {
        let parts = address.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 2, let port = UInt16(parts[1]), let endpointPort = NWEndpoint.Port(rawValue: port) else { return false }
        let connection = NWConnection(host: NWEndpoint.Host(String(parts[0])), port: endpointPort, using: .tcp)
        let result = Attempt()
        return await withCheckedContinuation { continuation in
            result.attach(continuation)
            connection.stateUpdateHandler = { state in
                switch state {
                case .ready: result.finish(true)
                case .failed, .cancelled: result.finish(false)
                default: break
                }
            }
            connection.start(queue: .global(qos: .utility))
            Task {
                try? await Task.sleep(for: timeout)
                result.finish(false)
            }
        }.also { connection.cancel() }
    }

    /// Sonucun yalnız bir kez bildirilmesini sağlar.
    private final class Attempt: @unchecked Sendable {
        private let lock = NSLock()
        private var continuation: CheckedContinuation<Bool, Never>?

        func attach(_ continuation: CheckedContinuation<Bool, Never>) {
            lock.lock()
            self.continuation = continuation
            lock.unlock()
        }

        func finish(_ value: Bool) {
            lock.lock()
            let pending = continuation
            continuation = nil
            lock.unlock()
            pending?.resume(returning: value)
        }
    }
}

private extension Bool {
    func also(_ action: () -> Void) -> Bool {
        action()
        return self
    }
}
