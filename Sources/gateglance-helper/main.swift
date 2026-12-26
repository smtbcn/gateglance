import Darwin
import Foundation
import GateGlanceHelperCore

// Yollar ve kip sabittir: argüman ve ortam değişkeni okunmaz. Test kipi bu ikilide yoktur.
guard geteuid() == 0 else {
    FileHandle.standardError.write(Data("gateglance-helper: root olarak çalışmalıdır (LaunchDaemon). Hiçbir şey yazılmadı.\n".utf8))
    exit(78)
}
HelperDaemon.run()
