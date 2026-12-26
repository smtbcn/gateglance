import Foundation
import GateGlanceCore

/// Uygulamanın bu sürümünü yardımcıya tanıtma işi. Görünüm yalnız bu arayüzü bilir; gerçek istemci
/// (`XPCHelperRegistrar`) `AppDelegate.makeSSHServices` içinde takılır.
protocol HelperRegistering: Sendable {
    /// Başarılıysa döner. Onay verilmezse ya da yardımcı reddederse hata fırlatır.
    func register() async throws
}

/// Kurulu yardımcıya bağlantı kurulamadığında kartın gösterdiği durum.
enum VersionRegistration: Equatable {
    case idle
    case working
    case failed(String)
}

/// Yardımcının tanıtma hizmetiyle konuşan gerçek istemci. Onayı yardımcı ister ve doğrular; uygulama yalnız
/// boş yetki formunu (`HelperConnection.authorizationForm`) ve kendi paket yolunu yollar.
struct XPCHelperRegistrar: HelperRegistering {
    let client: HelperRegistrationClient
    let bundlePath: String

    /// Yardımcının imza şartı geçersizse nil.
    init?(bundlePath: String = Bundle.main.bundlePath) {
        guard let requirement = HelperConnection.helperRequirement(),
              let client = HelperRegistrationClient(helperRequirement: requirement) else { return nil }
        self.client = client
        self.bundlePath = bundlePath
    }

    func register() async throws {
        guard let form = await HelperConnection.authorizationForm() else { throw HelperRegistrationError.authorizationRequired }
        try await client.register(bundlePath: bundlePath, authorization: form)
    }
}
