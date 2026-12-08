import AppKit

@main
@MainActor
struct AgentBoardApp {
    static func main() {
        let application = NSApplication.shared
        let delegate = AppDelegate(startupSnapshotHomeDirectory: CodexStartupSnapshotReader.startupHomeDirectory())
        application.setActivationPolicy(.regular)
        application.delegate = delegate
        withExtendedLifetime(delegate) {
            application.run()
        }
    }
}
