import AppKit
import SwiftUI

// These fixtures keep the test focused on the production window controller.
@MainActor
final class BoardStore {}

struct BoardView: View {
    let store: BoardStore

    var body: some View { Color.clear }
}

@main
@MainActor
private struct BoardWindowTests {
    static func main() throws {
        let application = NSApplication.shared
        guard let screen = NSScreen.screens.first,
              let displayID = BoardWindow.identifier(for: screen) else {
            throw Failure("A desktop session with at least one display is required")
        }
        let defaultsName = "local.agentboard.window-test.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: defaultsName) else {
            throw Failure("Could not create isolated display preferences")
        }
        defer { defaults.removePersistentDomain(forName: defaultsName) }
        let preferences = Preferences(defaults: defaults)
        preferences.preferredDisplayID = displayID
        let board = BoardWindow(store: BoardStore(), preferences: preferences)
        let originalWindow = board.window
        let initiallyActive = application.isActive
        let initialKeyWindow = application.keyWindow
        let initialMainWindow = application.mainWindow

        func displaceWindow() {
            var frame = board.window.frame
            frame.origin = NSPoint(x: screen.visibleFrame.maxX + 500, y: screen.visibleFrame.maxY + 500)
            board.window.setFrame(frame, display: false)
        }

        func expectRestored(_ label: String) throws {
            try expect(screen.visibleFrame.insetBy(dx: -1, dy: -1).contains(board.window.frame),
                       "\(label) should restore the window inside the selected screen")
            try expect(board.window === originalWindow, "\(label) should retain the original window")
            try expect(preferences.preferredDisplayID == displayID, "\(label) should preserve the preferred display")
            try expect(!board.window.isVisible, "\(label) should not order a hidden window to the front")
            try expect(application.isActive == initiallyActive && application.keyWindow === initialKeyWindow &&
                       application.mainWindow === initialMainWindow, "\(label) should preserve application focus")
            print("PASS \(label)")
        }

        displaceWindow()
        NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.screensDidWakeNotification, object: nil)
        try expectRestored("display-only wake notification")

        displaceWindow()
        NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.didWakeNotification, object: nil)
        try expectRestored("computer wake notification")

        displaceWindow()
        NotificationCenter.default.post(name: NSApplication.didChangeScreenParametersNotification, object: nil)
        try expectRestored("display configuration notification")

        displaceWindow()
        let transition = Notification(name: NSWindow.willEnterFullScreenNotification, object: board.window)
        board.windowWillEnterFullScreen(transition)
        let deferredFrame = board.window.frame
        NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.screensDidWakeNotification, object: nil)
        try expect(board.window.frame == deferredFrame, "window placement should wait for the fullscreen transition")
        board.windowDidEnterFullScreen(transition)
        try expectRestored("deferred placement after fullscreen callback")

        preferences.preferredDisplayID = "temporarily-disconnected-display"
        displaceWindow()
        NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.screensDidWakeNotification, object: nil)
        try expect(screen.visibleFrame.insetBy(dx: -1, dy: -1).contains(board.window.frame),
                   "an unavailable preferred display should use the existing fallback")
        try expect(preferences.preferredDisplayID == "temporarily-disconnected-display",
                   "fallback placement must preserve the disconnected preferred display")
        print("PASS unavailable preferred display preserves its identity")

        board.selectDisplay(id: displayID)
        try expect(preferences.preferredDisplayID == displayID, "explicit selection should update the preference")
        try expectRestored("explicit display selection")
        print("PASS notification regression checks complete; physical display power-cycle remains a manual check")
    }

    private struct Failure: Error, CustomStringConvertible {
        let description: String
        init(_ description: String) { self.description = description }
    }

    private static func expect(_ condition: @autoclosure () -> Bool, _ message: String) throws {
        if !condition() { throw Failure(message) }
    }
}
