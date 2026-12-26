import Darwin
import Foundation
import GateGlanceHelperCore

// Argümansız çağrı servistir: yollar ve kip sabittir, ortam değişkeni okunmaz, root ister. Tek ek kip salt okunur
// onay hakkı denetimidir (`HelperCommand`): yalnız çıkış koduyla cevap verir. Test kipi bu ikilide yoktur.
switch HelperCommand.parse(Array(CommandLine.arguments.dropFirst())) {
case .service:
    guard geteuid() == 0 else {
        FileHandle.standardError.write(Data("gateglance-helper: root olarak çalışmalıdır (LaunchDaemon). Hiçbir şey yazılmadı.\n".utf8))
        exit(HelperCommand.notRootExitCode)
    }
    HelperDaemon.run()
case .checkInstalledRight:
    exit(RightCheck.installed().exitCode)
case .checkRightFile(let path):
    exit(RightCheck.file(atPath: path).exitCode)
case .invalid:
    FileHandle.standardError.write(Data("gateglance-helper: geçersiz argüman. Kullanım: argümansız (servis, root), --hak-denetle ya da --hak-denetle-dosya <yol>. Hiçbir şey yapılmadı.\n".utf8))
    exit(HelperCommand.usageExitCode)
}
