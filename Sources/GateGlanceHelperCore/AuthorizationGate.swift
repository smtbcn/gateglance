import Foundation
import GateGlanceCore
import Security

/// Hassas işlemlerin sistem onayını yardımcıda doğrular. Onay yalnız uygulamada sorulsaydı,
/// uygulamanın yerine geçen bir istemci onu atlardı.
public protocol AuthorizationGate: Sendable {
    /// `externalForm`: uygulamanın `AuthorizationMakeExternalForm` ile verdiği 32 bayt.
    /// `prompt`: onay penceresinde görünen, hangi işlemin onaylandığını söyleyen metin.
    func verify(_ externalForm: Data?, right: String, prompt: String) async -> Bool
}

/// Authorization Services ile doğrular. Onay penceresini yardımcının isteğiyle sistem gösterir: hak `timeout=0`
/// ve `shared=false` olduğu için uygulamada önceden alınmış bir onay burada geçmez, her işlem ayrıca onaylanır.
/// Uygulamanın dış biçimi yalnız pencerenin hangi oturumda açılacağını belirler.
public struct SystemAuthorizationGate: AuthorizationGate {
    private let interactive: Bool

    /// `interactive: false`: pencere açılmaz, onay gerekiyorsa reddedilir (testler).
    public init(interactive: Bool = true) {
        self.interactive = interactive
    }

    /// Pencere açıkken bekler; çağıran aktörü tıkamasın diye ayrı bir kuyrukta çalışır (bu sırada VPN kapatılabilir).
    public func verify(_ externalForm: Data?, right: String, prompt: String) async -> Bool {
        guard let externalForm, externalForm.count == MemoryLayout<AuthorizationExternalForm>.size else { return false }
        let interactive = self.interactive
        return await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(returning: Self.check(externalForm, right: right, prompt: prompt, interactive: interactive))
            }
        }
    }

    private static func check(_ externalForm: Data, right: String, prompt: String, interactive: Bool) -> Bool {
        var form = AuthorizationExternalForm()
        withUnsafeMutableBytes(of: &form) { target in
            externalForm.withUnsafeBytes { target.copyMemory(from: $0) }
        }
        var reference: AuthorizationRef?
        guard AuthorizationCreateFromExternalForm(&form, &reference) == errAuthorizationSuccess, let reference else { return false }
        defer { AuthorizationFree(reference, []) }

        var flags: AuthorizationFlags = [.extendRights]
        if interactive { flags.insert(.interactionAllowed) }
        var text = Array(prompt.utf8)
        let length = text.count
        return right.withCString { rightName in
            kAuthorizationEnvironmentPrompt.withCString { promptName in
                text.withUnsafeMutableBytes { bytes in
                    var item = AuthorizationItem(name: rightName, valueLength: 0, value: nil, flags: 0)
                    var promptItem = AuthorizationItem(name: promptName, valueLength: length, value: bytes.baseAddress, flags: 0)
                    return withUnsafeMutablePointer(to: &item) { itemPointer in
                        withUnsafeMutablePointer(to: &promptItem) { promptPointer in
                            var rights = AuthorizationRights(count: 1, items: itemPointer)
                            var environment = AuthorizationEnvironment(count: 1, items: promptPointer)
                            return AuthorizationCopyRights(reference, &rights, &environment, flags, nil) == errAuthorizationSuccess
                        }
                    }
                }
            }
        }
    }
}
