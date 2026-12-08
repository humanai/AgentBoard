import AppKit
import Foundation

@MainActor
struct SessionJumper {
    enum Outcome: Equatable {
        case handedOff
        case failed(Failure)
    }

    enum Failure: Equatable {
        case invalidCodexSessionID
        case invalidWorkBuddySessionID
        case codexSessionUnavailable
        case codexOpenFailed
        case workBuddySessionUnavailable
        case workBuddyOpenFailed

        var message: String {
            switch self {
            case .invalidCodexSessionID:
                "无法识别此任务的 Codex 会话 ID。可在 Codex 中手动查找会话，或等任务更新后再次点击这一行。"
            case .invalidWorkBuddySessionID:
                "无法识别此任务的 WorkBuddy 会话 ID。请在 WorkBuddy 中查找原会话，或等任务更新后再次点击这一行。"
            case .codexSessionUnavailable:
                "暂时无法确认此会话可在本机打开。请在 Codex 中查找原会话，或稍后再次点击这一行。"
            case .codexOpenFailed:
                "macOS 未能打开 Codex 会话。请先打开 Codex，再点击这一行重试。也可以在 Codex 中手动查找会话。"
            case .workBuddySessionUnavailable:
                "暂时无法确认此 WorkBuddy 会话可在本机打开。请在 WorkBuddy 中查找原会话，或稍后再次点击这一行。"
            case .workBuddyOpenFailed:
                "macOS 未能打开 WorkBuddy 会话。请先打开 WorkBuddy，再点击这一行重试。也可以在 WorkBuddy 中手动查找会话。"
            }
        }
    }

    private let isAvailable: @MainActor (TaskKey) -> Bool
    private let openURL: @MainActor (URL) -> Bool

    init(
        isAvailable: @escaping @MainActor (TaskKey) -> Bool = { key in
            let homeDirectory = FileManager.default.homeDirectoryForCurrentUser
            return switch key.provider {
            case .codex:
                CodexLocalSessionCatalog().contains(key.providerSessionID, homeDirectory: homeDirectory)
            case .workBuddy:
                WorkBuddyProvider.containsLocalSession(key.providerSessionID, homeDirectory: homeDirectory)
            }
        },
        openURL: @escaping @MainActor (URL) -> Bool = { NSWorkspace.shared.open($0) }
    ) {
        self.isAvailable = isAvailable
        self.openURL = openURL
    }

    func open(_ key: TaskKey) -> Outcome {
        let sessionID = key.providerSessionID
        let url: URL
        let availabilityKey: TaskKey
        let openFailed: Failure
        switch key.provider {
        case .codex:
            guard sessionID.utf8.count == 36,
                  let uuid = UUID(uuidString: sessionID) else {
                return .failed(.invalidCodexSessionID)
            }
            let canonicalID = uuid.uuidString.lowercased()
            guard let codexURL = URL(string: "codex://threads/\(canonicalID)") else {
                return .failed(.invalidCodexSessionID)
            }
            url = codexURL
            availabilityKey = TaskKey(provider: .codex, providerSessionID: canonicalID)
            openFailed = .codexOpenFailed
        case .workBuddy:
            guard !sessionID.isEmpty, !sessionID.contains("\0"), sessionID.utf8.count <= 4096 else {
                return .failed(.invalidWorkBuddySessionID)
            }
            var components = URLComponents()
            components.scheme = "workbuddy"
            components.host = "chat"
            let pathCharacters = CharacterSet(
                charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~"
            )
            guard let encodedID = sessionID.addingPercentEncoding(withAllowedCharacters: pathCharacters) else {
                return .failed(.workBuddySessionUnavailable)
            }
            components.percentEncodedPath = "/\(encodedID)"
            guard let workBuddyURL = components.url else {
                return .failed(.workBuddySessionUnavailable)
            }
            url = workBuddyURL
            availabilityKey = key
            openFailed = .workBuddyOpenFailed
        }
        guard isAvailable(availabilityKey) else {
            return .failed(key.provider == .codex ? .codexSessionUnavailable : .workBuddySessionUnavailable)
        }
        // Launch Services reports the URL handoff. The selected client owns session navigation.
        return openURL(url) ? .handedOff : .failed(openFailed)
    }
}
