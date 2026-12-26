import Foundation
import GateGlanceCore

/// Üretim yardımcısının kurulumu. Yollar sabittir (`HelperPaths.production`); ortam değişkeni ya da argümanla
/// değişmez. Bu işlev root olmayan bir süreçte çağrılmamalıdır; çağıran (`main`) denetler.
public enum HelperDaemon {
    /// Hiç dönmez.
    public static func run() -> Never {
        signal(SIGPIPE, SIG_IGN)
        let paths = HelperPaths.production
        let keys = KeyManager(
            file: paths.keyFile, providers: [SecureEnclaveKeyProvider(), FileKeyProvider()], owner: 0
        )
        let vault = VaultStore(paths: paths, keys: keys)
        let gate = SystemAuthorizationGate()
        let tunnel = TunnelController(paths: paths, source: VaultProfileSource(vault: vault), scanner: SystemExternalScanner())
        let service = HelperService(vault: vault, tunnel: tunnel, gate: gate)
        Task { await tunnel.start() }

        let mainDelegate = HelperListenerDelegate(service: service, policy: ClientPolicyEnforcer(file: paths.clientPolicyFile, owner: 0))
        let mainListener = NSXPCListener(machServiceName: HelperServiceNames.main)
        mainListener.delegate = mainDelegate
        mainListener.resume()

        let registrar = VersionRegistrar(policyFile: paths.clientPolicyFile, owner: 0, teamID: BundleSigning.selfTeamIdentifier(), gate: gate)
        let registrationDelegate = RegistrationListenerDelegate(registrar: registrar)
        let registrationListener = NSXPCListener(machServiceName: HelperServiceNames.registration)
        registrationListener.delegate = registrationDelegate
        registrationListener.resume()

        withExtendedLifetime((mainDelegate, registrationDelegate, mainListener, registrationListener, service)) {
            RunLoop.main.run()
        }
        exit(0)
    }
}
