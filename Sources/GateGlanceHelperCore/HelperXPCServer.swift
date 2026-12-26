import Foundation
import GateGlanceCore

/// `reply` blokları Sendable değildir; XPC bunları herhangi bir kuyruktan çağırmaya izin verir.
private struct ReplyBox: @unchecked Sendable {
    let reply: (Data) -> Void
}

/// `loginSecret` yanıt bloğu da Sendable değildir.
private struct SecretReplyBox: @unchecked Sendable {
    let reply: (Data, NSData?, NSData?, NSData?) -> Void
}

/// Bir XPC bağlantısına hizmet veren nesne. Yanıtlar `Reply<...>` zarfıdır ve hiçbirinde sır alanı yoktur.
/// Tek istisna `loginSecret`: sırları zarfın dışında, ham bayt olarak verir (VPN şifresini veren çağrı yoktur).
final class HelperXPCServer: NSObject, HelperXPC {
    private let service: HelperService
    private var statusTask: Task<Void, Never>?

    init(service: HelperService, connection: NSXPCConnection) {
        self.service = service
        super.init()
        let connectionBox = ConnectionBox(connection: connection)
        statusTask = Task { [service] in
            for await status in await service.statusUpdates() {
                guard let data = try? JSONEncoder().encode(status) else { continue }
                (connectionBox.connection.remoteObjectProxy as? HelperClientXPC)?.statusChanged(data)
            }
        }
    }

    func cancel() { statusTask?.cancel() }

    func listProfiles(reply: @escaping (Data) -> Void) {
        let box = ReplyBox(reply: reply)
        Task { [service] in
            box.reply(await Reply<[WireProfileEntry]>.encoded { try await service.profiles().map(WireProfileEntry.init) })
        }
    }

    func saveProfile(_ profile: Data, password: NSData?, authorization: Data?, reply: @escaping (Data) -> Void) {
        let box = ReplyBox(reply: reply)
        // XPC'den gelen düz bayt hemen `Secret` tamponuna kopyalanır.
        let secret = password.map(Secret.init(nsData:))
        Task { [service] in
            box.reply(await Reply<Empty>.encoded {
                guard let decoded = try? JSONDecoder().decode(VPNProfile.self, from: profile) else {
                    throw VPNServiceError.invalid([.name: "Profil bilgileri geçersiz."])
                }
                try await service.save(decoded, newPassword: secret, authorization: authorization)
                return Empty()
            })
        }
    }

    func deleteProfile(_ id: String, reply: @escaping (Data) -> Void) {
        let box = ReplyBox(reply: reply)
        Task { [service] in
            box.reply(await Reply<Empty>.encoded {
                guard let uuid = UUID(uuidString: id) else { throw VPNServiceError.notFound }
                try await service.delete(id: uuid)
                return Empty()
            })
        }
    }

    func connect(_ id: String, reply: @escaping (Data) -> Void) {
        let box = ReplyBox(reply: reply)
        Task { [service] in
            box.reply(await Reply<Empty>.encoded {
                guard let uuid = UUID(uuidString: id) else { throw VPNServiceError.notFound }
                try await service.connect(id: uuid)
                return Empty()
            })
        }
    }

    func disconnect(reply: @escaping (Data) -> Void) {
        let box = ReplyBox(reply: reply)
        Task { [service] in
            box.reply(await Reply<Empty>.encoded {
                await service.disconnect()
                return Empty()
            })
        }
    }

    func forceClose(reply: @escaping (Data) -> Void) {
        let box = ReplyBox(reply: reply)
        Task { [service] in
            box.reply(await Reply<Empty>.encoded {
                try await service.forceClose()
                return Empty()
            })
        }
    }

    func currentStatus(reply: @escaping (Data) -> Void) {
        let box = ReplyBox(reply: reply)
        Task { [service] in
            box.reply(await Reply<TunnelStatus>.encoded { await service.currentStatus() })
        }
    }

    func helperInfo(reply: @escaping (Data) -> Void) {
        let box = ReplyBox(reply: reply)
        Task { [service] in
            box.reply(await Reply<HelperInfo>.encoded {
                guard let info = await service.helperInfo() else { throw VPNServiceError.vaultUnavailable }
                return info
            })
        }
    }

    func refreshStatus(reply: @escaping (Data) -> Void) {
        let box = ReplyBox(reply: reply)
        Task { [service] in
            box.reply(await Reply<TunnelStatus>.encoded {
                await service.refresh()
                return await service.currentStatus()
            })
        }
    }

    // MARK: SSH sunucuları

    func listServers(reply: @escaping (Data) -> Void) {
        let box = ReplyBox(reply: reply)
        Task { [service] in
            box.reply(await Reply<[SSHServerEntry]>.encodedSSH { try await service.servers() })
        }
    }

    func saveServer(
        _ server: Data, changes: Data, password: NSData?, privateKey: NSData?, passphrase: NSData?,
        authorization: Data?, reply: @escaping (Data) -> Void
    ) {
        let box = ReplyBox(reply: reply)
        // XPC'den gelen düz baytlar hemen `Secret` tamponlarına kopyalanır.
        let passwordSecret = password.map(Secret.init(nsData:))
        let privateKeySecret = privateKey.map(Secret.init(nsData:))
        let passphraseSecret = passphrase.map(Secret.init(nsData:))
        Task { [service] in
            box.reply(await Reply<Empty>.encodedSSH {
                guard let decoded = try? JSONDecoder().decode(SSHServer.self, from: server) else {
                    throw SSHServiceError.invalid([.alias: "Sunucu bilgileri geçersiz."])
                }
                guard let wire = try? JSONDecoder().decode(WireCredentialChanges.self, from: changes) else {
                    throw SSHServiceError.invalid([.password: "Sır değişikliği geçersiz."])
                }
                let credentials = try wire.changes(password: passwordSecret, privateKey: privateKeySecret, passphrase: passphraseSecret)
                try await service.saveServer(decoded, credentials: credentials, authorization: authorization)
                return Empty()
            })
        }
    }

    func deleteServer(_ id: String, reply: @escaping (Data) -> Void) {
        let box = ReplyBox(reply: reply)
        Task { [service] in
            box.reply(await Reply<Empty>.encodedSSH {
                guard let uuid = UUID(uuidString: id) else { throw SSHServiceError.notFound }
                try await service.deleteServer(id: uuid)
                return Empty()
            })
        }
    }

    func setServerMode(_ id: String, mode: String, authorization: Data?, reply: @escaping (Data) -> Void) {
        let box = ReplyBox(reply: reply)
        Task { [service] in
            box.reply(await Reply<Empty>.encodedSSH {
                guard let uuid = UUID(uuidString: id) else { throw SSHServiceError.notFound }
                guard let parsed = SSHMode(rawValue: mode) else { throw SSHServiceError.invalid([:]) }
                try await service.setMode(id: uuid, mode: parsed, authorization: authorization)
                return Empty()
            })
        }
    }

    func setServerAccess(_ id: String, enabled: Bool, authorization: Data?, reply: @escaping (Data) -> Void) {
        let box = ReplyBox(reply: reply)
        Task { [service] in
            box.reply(await Reply<Empty>.encodedSSH {
                guard let uuid = UUID(uuidString: id) else { throw SSHServiceError.notFound }
                try await service.setAccess(id: uuid, enabled: enabled, authorization: authorization)
                return Empty()
            })
        }
    }

    /// Sırlar `Secret.wipingCopy()` ile verilir: XPC iletiyi kodladıktan sonra tamponlar sıfırlanır.
    func loginSecret(_ id: String, reply: @escaping (Data, NSData?, NSData?, NSData?) -> Void) {
        let box = SecretReplyBox(reply: reply)
        Task { [service] in
            var secret: SSHLoginSecret?
            let envelope = await Reply<Empty>.encodedSSH {
                guard let uuid = UUID(uuidString: id) else { throw SSHServiceError.notFound }
                secret = try await service.loginSecret(id: uuid)
                return Empty()
            }
            box.reply(envelope, secret?.password?.wipingCopy(), secret?.privateKey?.wipingCopy(), secret?.passphrase?.wipingCopy())
        }
    }
}

private struct ConnectionBox: @unchecked Sendable {
    let connection: NSXPCConnection
}

/// Ana hizmetin dinleyicisi: her bağlantı önce `ConnectionPolicy` ile denetlenir.
public final class HelperListenerDelegate: NSObject, NSXPCListenerDelegate {
    private let service: HelperService
    private let policy: ConnectionPolicy

    public init(service: HelperService, policy: ConnectionPolicy) {
        self.service = service
        self.policy = policy
    }

    public func listener(_ listener: NSXPCListener, shouldAcceptNewConnection newConnection: NSXPCConnection) -> Bool {
        guard policy.prepare(newConnection) else { return false }
        newConnection.exportedInterface = NSXPCInterface(with: HelperXPC.self)
        newConnection.remoteObjectInterface = NSXPCInterface(with: HelperClientXPC.self)
        let server = HelperXPCServer(service: service, connection: newConnection)
        newConnection.exportedObject = server
        newConnection.invalidationHandler = { server.cancel() }
        newConnection.resume()
        return true
    }
}

/// Sürüm tanıtma hizmeti: yalnız `register` çağrısı sunar.
final class RegistrationXPCServer: NSObject, HelperRegistrationXPC {
    private let registrar: VersionRegistrar
    private let callerUID: UInt32

    init(registrar: VersionRegistrar, callerUID: UInt32) {
        self.registrar = registrar
        self.callerUID = callerUID
    }

    func register(bundlePath: String, authorization: Data, reply: @escaping (Data) -> Void) {
        let box = ReplyBox(reply: reply)
        Task { [registrar, callerUID] in
            let result: Reply<Empty>
            do {
                try await registrar.register(bundlePath: bundlePath, authorization: authorization, callerUID: callerUID)
                result = Reply(value: Empty())
            } catch let error as RegistrationError {
                result = Reply(error: error.wire)
            } catch {
                result = Reply(error: RegistrationError.storage.wire)
            }
            box.reply((try? JSONEncoder().encode(result)) ?? Data())
        }
    }
}

/// Tanıtma hizmetinin dinleyicisi: yalnız ekip + uygulama kimliği şartı. Ad-hoc kurulumda hiç kimse bağlanamaz.
public final class RegistrationListenerDelegate: NSObject, NSXPCListenerDelegate {
    private let registrar: VersionRegistrar

    public init(registrar: VersionRegistrar) {
        self.registrar = registrar
    }

    public func listener(_ listener: NSXPCListener, shouldAcceptNewConnection newConnection: NSXPCConnection) -> Bool {
        guard let requirement = registrar.connectionRequirement, SigningRequirement.isValid(requirement) else { return false }
        newConnection.setCodeSigningRequirement(requirement)
        newConnection.exportedInterface = NSXPCInterface(with: HelperRegistrationXPC.self)
        newConnection.exportedObject = RegistrationXPCServer(registrar: registrar, callerUID: UInt32(newConnection.effectiveUserIdentifier))
        newConnection.resume()
        return true
    }
}
