import AppKit
import SwiftUI

@MainActor
final class BoardWindow: NSObject, NSWindowDelegate {
    let window: NSWindow
    private let preferences: Preferences
    private var lastPositionedDisplayID: String?
    private var fullScreenTransition = false
    private var needsPlacement = false

    init(store: BoardStore, preferences: Preferences) {
        self.preferences = preferences
        window = NSWindow(
            contentRect: NSRect(origin: .zero, size: Layout.referenceScreen),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        super.init()

        window.title = "Agent 副屏状态看板"
        window.isReleasedWhenClosed = false
        window.collectionBehavior = [.fullScreenPrimary]
        window.minSize = Layout.minimumFrame
        window.contentViewController = NSHostingController(rootView: BoardView(store: store))
        window.delegate = self

        NotificationCenter.default.addObserver(
            self, selector: #selector(screensDidChange),
            name: NSApplication.didChangeScreenParametersNotification, object: nil
        )
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(didWake),
            name: NSWorkspace.didWakeNotification, object: nil
        )
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(didWake),
            name: NSWorkspace.screensDidWakeNotification, object: nil
        )
    }

    func show() {
        placeIfNeeded(force: true)
        window.orderFront(nil)
    }

    func selectDisplay(id: String) {
        preferences.preferredDisplayID = id
        placeIfNeeded(force: true)
    }

    static func identifier(for screen: NSScreen) -> String? {
        guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber,
              let uuid = CGDisplayCreateUUIDFromDisplayID(number.uint32Value)?.takeRetainedValue() else {
            return nil
        }
        return CFUUIDCreateString(nil, uuid) as String
    }

    @objc private func screensDidChange(_ notification: Notification) {
        placeIfNeeded(force: false)
    }

    @objc private func didWake(_ notification: Notification) {
        placeIfNeeded(force: false)
    }

    private func destination() -> NSScreen? {
        let screens = NSScreen.screens
        if let preferred = preferences.preferredDisplayID {
            return screens.first { Self.identifier(for: $0) == preferred } ?? screens.first
        }

        if let wokyis = screens.first(where: { $0.localizedName.localizedCaseInsensitiveContains("Wokyis") }) {
            preferences.preferredDisplayID = Self.identifier(for: wokyis)
            return wokyis
        }
        return screens.first
    }

    private func placeIfNeeded(force: Bool) {
        guard let screen = destination() else { return }
        let displayID = Self.identifier(for: screen)
        let frame = screen.visibleFrame
        let currentDisplayID = window.screen.flatMap(Self.identifier(for:))

        if fullScreenTransition {
            needsPlacement = true
            return
        }
        if window.styleMask.contains(.fullScreen) {
            if currentDisplayID != displayID {
                needsPlacement = true
                window.toggleFullScreen(nil)
            }
            return
        }
        if !force, lastPositionedDisplayID == displayID,
           currentDisplayID == displayID, frame.insetBy(dx: -1, dy: -1).contains(window.frame) {
            return
        }

        lastPositionedDisplayID = displayID
        let size = CGSize(
            width: min(frame.width, Layout.referenceScreen.width),
            height: min(frame.height, Layout.referenceScreen.height)
        )
        let rect = NSRect(
            x: frame.midX - size.width / 2,
            y: frame.midY - size.height / 2,
            width: size.width,
            height: size.height
        )
        window.setFrame(rect, display: true)
    }

    func windowWillEnterFullScreen(_ notification: Notification) {
        fullScreenTransition = true
    }

    func windowDidEnterFullScreen(_ notification: Notification) {
        finishFullScreenTransition()
    }

    func windowWillExitFullScreen(_ notification: Notification) {
        fullScreenTransition = true
    }

    func windowDidExitFullScreen(_ notification: Notification) {
        finishFullScreenTransition()
    }

    func windowDidFailToEnterFullScreen(_ window: NSWindow) {
        finishFullScreenTransition()
    }

    func windowDidFailToExitFullScreen(_ window: NSWindow) {
        fullScreenTransition = false
        needsPlacement = false
    }

    private func finishFullScreenTransition() {
        fullScreenTransition = false
        guard needsPlacement else { return }
        needsPlacement = false
        placeIfNeeded(force: false)
    }
}
