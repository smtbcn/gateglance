import Foundation

/// Uygulamanın bu sürümünü yardımcıya tanıtma işi. Görünüm yalnız bu arayüzü bilir; gerçek istemci
/// (sistem onayını isteyen, yardımcının tanıtma hizmetiyle konuşan) `AppDelegate.makeSSHServices` yanında takılır.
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
