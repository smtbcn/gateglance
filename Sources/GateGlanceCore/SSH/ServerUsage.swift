import Foundation

/// Bir sunucuya şu an açık olan terminal oturumları (ana sayfadaki "Kullanılıyor · 2 oturum" ve program listesi için).
public struct ServerUsage: Equatable, Sendable {
    /// Programı bulunamayan oturumun adı.
    public static let unknownProgram = "Bilinmeyen program"

    /// Açık oturum sayısı; ölçülemediyse nil ("Bağlı" yazılır, sayı uydurulmaz).
    public var sessions: Int?
    /// Oturumları açan programların adları (ör. "Claude", "Terminal"); bilinmiyorsa boş.
    public var programs: [String]

    public init(sessions: Int?, programs: [String] = []) {
        self.sessions = sessions
        self.programs = programs
    }
}
