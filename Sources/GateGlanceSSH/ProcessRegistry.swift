import Darwin
import Foundation

/// Uygulamanın başlattığı ve yaşayan süreçlerin kaydı (`surecler.json`, 0600). Uygulama çökerse bir sonraki açılışta
/// yalnız bu kayıttaki pid + başlangıç zamanı + yol birebir eşleşen süreçlere sinyal yollanır.
struct ProcessRegistry {
    struct Record: Codable, Equatable {
        var identity: SSHProcessIdentity
        /// "ana" (ssh ana bağlantısı). "ajan" eski sürümlerin geçici ssh-agent kaydıdır; yalnız temizlikte tanınır.
        var kind: String
        /// Ana bağlantının soketi ya da ajanın klasörü: süreç temizlenince silinir.
        var path: String?
    }

    let file: String
    private(set) var records: [Record] = []

    init(file: String) {
        self.file = file
    }

    mutating func add(_ record: Record) {
        records.removeAll { $0.identity.pid == record.identity.pid }
        records.append(record)
        save()
    }

    mutating func remove(pid: Int32) {
        let before = records.count
        records.removeAll { $0.identity.pid == pid }
        if records.count != before { save() }
    }

    private func save() {
        guard let data = try? JSONEncoder().encode(records) else { return }
        try? PrivateFiles.writeAtomically(data, to: file)
    }

    /// Önceki çalışmadan kalan süreçleri sonlandırır ve dosyayı sıfırlar. Kayıt okunamazsa (izin, bozuk) sinyal yollanmaz.
    /// Dönüş: sinyal yollanan pid'ler.
    @discardableResult
    mutating func cleanUpPreviousRun() -> [Int32] {
        var signalled: [SSHProcessIdentity] = []
        if let data = try? PrivateFiles.readPrivateFile(file), let old = try? JSONDecoder().decode([Record].self, from: data) {
            for record in old where record.kind == "ana" || record.kind == "ajan" {
                if ProcessControl.signal(record.identity, SIGTERM) { signalled.append(record.identity) }
            }
            if !signalled.isEmpty {
                let deadline = Date().addingTimeInterval(1)
                while Date() < deadline, signalled.contains(where: { identity in
                    ProcessInfoReader.identity(of: identity.pid).map { $0.sameProcess(as: identity) } ?? false
                }) {
                    usleep(10_000)
                }
                // SIGTERM'i yok sayan kalırsa: yalnız sinyal yollanmış ve kimliği hâlâ tutan süreçler.
                for identity in signalled { ProcessControl.signal(identity, SIGKILL) }
            }
        }
        records = []
        save()
        return signalled.map(\.pid)
    }
}
