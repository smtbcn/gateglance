import AppKit

@main
struct GateGlanceMain {
    @MainActor
    static func main() {
        let arguments = CommandLine.arguments

        if let index = arguments.firstIndex(of: "--snapshot") {
            guard index + 1 < arguments.count else {
                FileHandle.standardError.write(Data("Kullanım: GateGlance --snapshot <dizin>\n".utf8))
                exit(2)
            }
            SnapshotMode.run(directory: arguments[index + 1])
            exit(0)
        }

        let application = NSApplication.shared
        let delegate = AppDelegate()
        application.delegate = delegate
        application.run()
    }
}
