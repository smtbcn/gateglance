import Foundation

/// Menü çubuğu simgesine sol tıklayınca yapılacak iş.
public enum ClickAction: Equatable, Sendable {
    case connect
    case disconnect
    case showPanel
    case newProfile
    case nothing

    /// - Parameters:
    ///   - hasProfile: en az bir profil kayıtlı mı.
    ///   - defaultHasPassword: varsayılan profilin şifresi kayıtlı mı (profil yoksa anlamsız).
    public static func decide(state: TunnelState, hasProfile: Bool, defaultHasPassword: Bool) -> ClickAction {
        switch state {
        case .external:
            return .showPanel
        case .connecting, .on:
            return .disconnect  // Açık bağlantı her zaman kapatılabilmeli.
        case .disconnecting:
            return .nothing
        case .off, .dropped:
            return connectOrPanel(hasProfile: hasProfile, defaultHasPassword: defaultHasPassword)
        case .failed(let failure):
            if !hasProfile { return .newProfile }
            switch failure {
            // Hesap kilitlenmesin: aynı bilgiyle tekrar denenmez, panel açılır.
            case .wrongPassword, .certificateChanged, .otpRequired, .helperMissing:
                return .showPanel
            case .unreachable, .alreadyRunning, .other:
                return connectOrPanel(hasProfile: hasProfile, defaultHasPassword: defaultHasPassword)
            }
        }
    }

    private static func connectOrPanel(hasProfile: Bool, defaultHasPassword: Bool) -> ClickAction {
        if !hasProfile { return .newProfile }
        return defaultHasPassword ? .connect : .showPanel
    }
}
