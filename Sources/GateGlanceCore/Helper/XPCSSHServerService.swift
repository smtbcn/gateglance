import Foundation

/// `loginSecret` yanıtı: zarf ve XPC'den gelir gelmez `Secret` tamponlarına kopyalanan sırlar.
private struct LoginReply: Sendable {
    var envelope: Data
    var password: Secret?
    var privateKey: Secret?
    var passphrase: Secret?
}

/// SSH sunucu çağrıları, VPN ile aynı bağlantı üzerinden: `reconnect()` ikisini birlikte yeniler.
/// Sırlar JSON'a girmez; giderken `Secret.wipingCopy()` ile kopyalanır, kopyalar bırakılınca sıfırlanır.
/// Süreler VPN çağrılarıyla aynı (`HelperCallTimeouts`): dış biçimli istek uzun, gerisi kısa; süre dolunca `helperUnavailable`.
extension XPCVPNService: SSHServerService {
    public func servers() async throws -> [SSHServerEntry] {
        try await sshCall { $0.listServers(reply: $1) }
    }

    /// Onay gerekiyorsa yardımcı `authorizationRequired` döner; o zaman sistem onayının dış biçimi alınıp yeniden
    /// gönderilir. Onayı yardımcı doğrular.
    public func saveServer(_ server: SSHServer, credentials: SSHCredentialChanges) async throws {
        guard let serverData = try? JSONEncoder().encode(server),
              let changesData = try? JSONEncoder().encode(WireCredentialChanges(credentials)) else {
            throw SSHServiceError.helperUnavailable
        }
        try await withAuthorizationRetry { authorization in
            let password = Self.wipingCopy(credentials.password)
            let privateKey = Self.wipingCopy(credentials.privateKey)
            let passphrase = Self.wipingCopy(credentials.passphrase)
            let _: Empty = try await self.sshCall(timeout: self.timeout(authorization)) {
                $0.saveServer(
                    serverData, changes: changesData, password: password, privateKey: privateKey, passphrase: passphrase,
                    authorization: authorization, reply: $1
                )
            }
        }
    }

    public func deleteServer(id: UUID) async throws {
        let _: Empty = try await sshCall { $0.deleteServer(id.uuidString, reply: $1) }
    }

    public func setMode(id: UUID, mode: SSHMode) async throws {
        try await withAuthorizationRetry { authorization in
            let _: Empty = try await self.sshCall(timeout: self.timeout(authorization)) { $0.setServerMode(id.uuidString, mode: mode.rawValue, authorization: authorization, reply: $1) }
        }
    }

    public func setAccess(id: UUID, enabled: Bool) async throws {
        try await withAuthorizationRetry { authorization in
            let _: Empty = try await self.sshCall(timeout: self.timeout(authorization)) { $0.setServerAccess(id.uuidString, enabled: enabled, authorization: authorization, reply: $1) }
        }
    }

    public func loginSecret(id: UUID) async throws -> SSHLoginSecret {
        let limit = timeouts.ordinary
        let reply: LoginReply = try await withCheckedThrowingContinuation { continuation in
            let once = TimedResume<LoginReply>(continuation)
            guard let remote = sshRemote(onFailure: { once.resume(.failure(SSHServiceError.helperUnavailable)) }) else {
                once.resume(.failure(SSHServiceError.helperUnavailable))
                return
            }
            once.expire(after: limit, with: SSHServiceError.helperUnavailable)
            // Süre dolduktan sonra gelen sırlar `Secret`'a kopyalanır ve hemen bırakılır (sıfırlanır); devam yok sayılır.
            remote.loginSecret(id.uuidString) { envelope, password, privateKey, passphrase in
                once.resume(.success(LoginReply(
                    envelope: envelope, password: password.map(Secret.init(nsData:)),
                    privateKey: privateKey.map(Secret.init(nsData:)), passphrase: passphrase.map(Secret.init(nsData:))
                )))
            }
        }
        let _: Empty = try Reply<Empty>.decodeSSH(reply.envelope)
        return SSHLoginSecret(password: reply.password, privateKey: reply.privateKey, passphrase: reply.passphrase)
    }

    // MARK: İç

    private static func wipingCopy(_ change: SecretChange) -> NSData? {
        if case .set(let secret) = change { return secret.wipingCopy() }
        return nil
    }

    /// Dış biçimli istek onay penceresini bekleyebilir.
    private func timeout(_ authorization: Data?) -> Duration {
        authorization == nil ? timeouts.ordinary : timeouts.approval
    }

    private func withAuthorizationRetry(_ send: (Data?) async throws -> Void) async throws {
        do {
            try await send(nil)
        } catch SSHServiceError.authorizationRequired {
            guard let form = await authorizationProvider() else { throw SSHServiceError.authorizationRequired }
            try await send(form)
        }
    }

    private func sshRemote(onFailure: @escaping @Sendable () -> Void) -> HelperXPC? {
        guard let connection = currentConnection else { return nil }
        return connection.remoteObjectProxyWithErrorHandler { _ in onFailure() } as? HelperXPC
    }

    private func sshCall<V: Codable & Sendable>(
        timeout: Duration? = nil, _ body: @escaping (HelperXPC, @escaping (Data) -> Void) -> Void
    ) async throws -> V {
        let limit = timeout ?? timeouts.ordinary
        let data: Data = try await withCheckedThrowingContinuation { continuation in
            let once = TimedResume<Data>(continuation)
            guard let remote = sshRemote(onFailure: { once.resume(.failure(SSHServiceError.helperUnavailable)) }) else {
                once.resume(.failure(SSHServiceError.helperUnavailable))
                return
            }
            once.expire(after: limit, with: SSHServiceError.helperUnavailable)
            body(remote) { once.resume(.success($0)) }
        }
        return try Reply<V>.decodeSSH(data)
    }
}
