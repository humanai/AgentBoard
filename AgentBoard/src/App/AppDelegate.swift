import AppKit
import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let preferences = Preferences()
    private let boardStore: BoardStore
    private var boardWindow: BoardWindow?
    private var socketServer: SocketServer?
    private let displaysMenu = NSMenu(title: "显示器")

    init(startupSnapshotHomeDirectory: URL) {
        boardStore = BoardStore(
            startupSnapshotHomeDirectory: startupSnapshotHomeDirectory,
            isWorkBuddyRunning: {
                !NSRunningApplication.runningApplications(
                    withBundleIdentifier: AgentProvider.workBuddy.desktopBundleIdentifier
                ).isEmpty
            },
            workBuddyLaunchDate: {
                NSRunningApplication.runningApplications(
                    withBundleIdentifier: AgentProvider.workBuddy.desktopBundleIdentifier
                ).compactMap(\.launchDate).max()
            }
        )
        super.init()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        configureMenu()
        let boardWindow = BoardWindow(store: boardStore, preferences: preferences)
        self.boardWindow = boardWindow
        boardWindow.show()
        let socketServer = SocketServer { [weak boardStore] event in boardStore?.receive(event) }
        do {
            try socketServer.start()
            self.socketServer = socketServer
        } catch {
            NSLog("AgentBoard local event receiver could not start: %@", String(describing: error))
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        socketServer?.stop()
        socketServer = nil
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        guard menu === displaysMenu else { return }
        menu.removeAllItems()

        for screen in NSScreen.screens {
            guard let id = BoardWindow.identifier(for: screen) else { continue }
            let size = screen.frame.size
            let title = "\(screen.localizedName)（\(Int(size.width)) × \(Int(size.height))）"
            let item = menu.addItem(withTitle: title, action: #selector(selectDisplay), keyEquivalent: "")
            item.representedObject = id
            item.target = self
            if id == preferences.preferredDisplayID {
                item.state = .on
            }
        }
    }

    @objc private func selectDisplay(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        boardWindow?.selectDisplay(id: id)
    }

    @objc private func toggleBoardFullScreen(_ sender: NSMenuItem) {
        boardWindow?.window.toggleFullScreen(sender)
    }

    @objc private func showCodexHookGuide() {
        showHookGuide(for: .codex)
    }

    @objc private func showWorkBuddyHookGuide() {
        showHookGuide(for: .workBuddy)
    }

    private func showHookGuide(for provider: AgentProvider) {
        guard let window = boardWindow?.window, window.attachedSheet == nil else { return }
        let availableSize = window.contentLayoutRect.size
        let guide = NSWindow()
        let content = HookGuideView(
            provider: provider,
            configuration: HookConfiguration(provider: provider, bundleURL: Bundle.main.bundleURL),
            close: { [weak window, weak guide] in
                guard let guide else { return }
                window?.endSheet(guide)
            }
        )
        .frame(width: min(540, availableSize.width - 20), height: min(390, availableSize.height - 20))
        guide.contentViewController = NSHostingController(rootView: content)
        window.beginSheet(guide)
    }

    private func configureMenu() {
        let mainMenu = NSMenu()
        let applicationItem = NSMenuItem()
        mainMenu.addItem(applicationItem)

        let applicationMenu = NSMenu()
        applicationItem.submenu = applicationMenu
        let hooksItem = applicationMenu.addItem(
            withTitle: "Codex Hook 配置说明…", action: #selector(showCodexHookGuide), keyEquivalent: ""
        )
        hooksItem.target = self
        let workBuddyHooksItem = applicationMenu.addItem(
            withTitle: "WorkBuddy Hook 配置说明…", action: #selector(showWorkBuddyHookGuide), keyEquivalent: ""
        )
        workBuddyHooksItem.target = self
        applicationMenu.addItem(.separator())
        let quitItem = applicationMenu.addItem(
            withTitle: "退出 AgentBoard", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"
        )
        quitItem.target = NSApp

        let viewItem = NSMenuItem()
        mainMenu.addItem(viewItem)
        let viewMenu = NSMenu(title: "显示")
        viewItem.submenu = viewMenu
        let fullScreenItem = viewMenu.addItem(
            withTitle: "切换全屏", action: #selector(toggleBoardFullScreen), keyEquivalent: "f"
        )
        fullScreenItem.target = self
        fullScreenItem.keyEquivalentModifierMask = [.control, .command]

        let displaysItem = NSMenuItem()
        mainMenu.addItem(displaysItem)
        displaysItem.submenu = displaysMenu
        displaysMenu.delegate = self
        NSApp.mainMenu = mainMenu
    }
}
