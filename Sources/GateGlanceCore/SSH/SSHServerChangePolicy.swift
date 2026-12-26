import Foundation

/// Kayıtlı sunucuda hangi değişiklikler sistem onayı ister? Yardımcı ve testler aynı kuralı kullanır.
///
/// Sır korunurken adres, port, kullanıcı ya da sunucu anahtarı değişirse kayıtlı sır başka bir yere gidebilir.
/// Kayıtlı sunucu anahtarının değişmesi ve Şifresiz kipe geçmek ya da erişimi açmak sırdan bağımsız olarak onay ister.
public enum SSHServerChangePolicy {
    /// Bağlantının nereye gittiğini belirleyen alanlar değişti mi (sunucu anahtarının boştan doluya geçişi dahil).
    public static func destinationChanged(existing: SSHServer, new: SSHServer) -> Bool {
        existing.host != new.host || existing.port != new.port
            || existing.username != new.username || existing.hostKeys != new.hostKeys
    }

    /// - Parameter keepsSecret: kayıtlı sırlardan en az biri bu kayıttan sonra da duruyor.
    public static func requiresApproval(existing: SSHServer?, new: SSHServer, keepsSecret: Bool) -> Bool {
        guard let existing else { return false }
        if !existing.hostKeys.isEmpty, existing.hostKeys != new.hostKeys { return true }
        if existing.mode == .prompt, new.mode == .passwordless { return true }
        if !existing.accessEnabled, new.accessEnabled { return true }
        return keepsSecret && destinationChanged(existing: existing, new: new)
    }
}
