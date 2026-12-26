// Sahte openfortivpn (yalnız test fikstürü). Gerçek 1.24.2 günlük satır biçimlerini basar; ağa, rotaya ya da
// DNS'e dokunmaz. Davranış, kendi yanındaki scenario.json ile seçilir. Gözlemlediği her şeyi observed.json'a yazar.
import CryptoKit
import Darwin
import Foundation

struct Scenario: Codable {
    var scenario: String
    var passwordSHA256: String?
    var closeDelayMs: Int?
    var dropAfterMs: Int?
    var ignoreTerm: Bool?
}

let arguments = CommandLine.arguments
let selfDirectory = URL(fileURLWithPath: arguments[0]).deletingLastPathComponent()

func emit(_ text: String, newline: Bool = true) {
    FileHandle.standardOutput.write(Data((text + (newline ? "\n" : "")).utf8))
}

func writeObserved() {
    var openDescriptors: [Int] = []
    for descriptor in 3..<256 where fcntl(Int32(descriptor), F_GETFD) != -1 { openDescriptors.append(descriptor) }
    var confText: String?
    if arguments.count >= 3, arguments[1] == "-c" { confText = try? String(contentsOfFile: arguments[2], encoding: .utf8) }
    var info = stat()
    fstat(0, &info)
    let cwd = FileManager.default.currentDirectoryPath
    let observed: [String: Any] = [
        "argv": arguments,
        "env": ProcessInfo.processInfo.environment,
        "cwd": cwd,
        "pid": getpid(),
        "sid": getsid(0),
        "stdinIsPipe": (info.st_mode & S_IFMT) == S_IFIFO,
        "openDescriptors": openDescriptors,
        "confText": confText ?? NSNull(),
        "sigpipeIgnored": { () -> Bool in
            var action = sigaction()
            sigaction(SIGPIPE, nil, &action)
            return unsafeBitCast(action.__sigaction_u.__sa_handler, to: Int.self) == 1  // SIG_IGN
        }(),
    ]
    if let data = try? JSONSerialization.data(withJSONObject: observed, options: [.sortedKeys]) {
        let target = selfDirectory.appendingPathComponent("observed.json")
        let temp = selfDirectory.appendingPathComponent("observed.json.tmp")
        try? data.write(to: temp)
        rename(temp.path, target.path)
    }
}

writeObserved()

let scenario = (try? JSONDecoder().decode(Scenario.self, from: Data(contentsOf: selfDirectory.appendingPathComponent("scenario.json"))))
    ?? Scenario(scenario: "success")

if scenario.scenario == "exitImmediately" { exit(3) }

// Şifre stdin'den satır sonuna kadar okunur.
let passwordLine = readLine(strippingNewline: true) ?? ""
let passwordHash = SHA256.hash(data: Data(passwordLine.utf8)).map { String(format: "%02x", $0) }.joined()

func waitForTermination(thenExitAfter delayMs: Int, ignoring: Bool) -> Never {
    signal(SIGTERM, SIG_IGN)
    let source = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
    source.setEventHandler {
        if ignoring {
            emit("WARN:   SIGTERM yok sayıldı (test).")
            return
        }
        emit("INFO:   Cancelling threads...")
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(delayMs)) {
            emit("INFO:   Setting ppp interface down.")
            emit("INFO:   Restoring routes...")
            emit("INFO:   Closed connection to gateway.")
            exit(0)
        }
    }
    source.resume()
    dispatchMain()
}

switch scenario.scenario {
case "otp":
    emit("INFO:   Connected to gateway.")
    emit("Two-factor authentication token: ", newline: false)
    let token = readLine(strippingNewline: true)
    if token == nil || token == "" {
        emit("")
        emit("ERROR:  No OTP specified")
    }
    emit("ERROR:  Could not authenticate to gateway. Please check the password, client certificate, etc.")
    exit(1)

case "certificate":
    let digest = String(repeating: "ab12", count: 16)
    emit("ERROR:  Gateway certificate validation failed, and the certificate digest is not in the local whitelist.")
    emit("ERROR:  If you trust it, rerun with:")
    emit("ERROR:      --trusted-cert \(digest)")
    emit("ERROR:  or add this line to your configuration file:")
    emit("ERROR:      trusted-cert = \(digest)")
    emit("ERROR:  Gateway certificate:")
    emit("ERROR:      subject:")
    emit("ERROR:          CN=vpn.example.com")
    emit("ERROR:      issuer:")
    emit("ERROR:          CN=Example CA")
    emit("ERROR:      sha256 digest:")
    emit("ERROR:          \(digest)")
    exit(1)

case "silent":
    // Hiçbir şey yazmaz (ayar dosyasının zamanlayıcıyla silinmesini denemek için).
    waitForTermination(thenExitAfter: scenario.closeDelayMs ?? 0, ignoring: scenario.ignoreTerm ?? false)

case "unreachable":
    emit("ERROR:  getaddrinfo: nodename nor servname provided, or not known")
    exit(1)

default:
    emit("INFO:   Connected to gateway.")
    if let expected = scenario.passwordSHA256, expected != passwordHash {
        emit("ERROR:  Could not authenticate to gateway. Please check the password, client certificate, etc.")
        exit(1)
    }
    if scenario.scenario == "hangConnecting" {
        waitForTermination(thenExitAfter: scenario.closeDelayMs ?? 0, ignoring: scenario.ignoreTerm ?? false)
    }
    emit("INFO:   Authenticated.")
    emit("INFO:   Remote gateway has allocated a VPN.")
    emit("INFO:   Interface ppp0 is UP.")
    emit("INFO:   Tunnel is up and running.")
    if scenario.scenario == "drop" {
        usleep(UInt32((scenario.dropAfterMs ?? 200) * 1000))
        emit("ERROR:  Connection lost (test).")
        exit(1)
    }
    waitForTermination(thenExitAfter: scenario.closeDelayMs ?? 0, ignoring: scenario.ignoreTerm ?? false)
}
