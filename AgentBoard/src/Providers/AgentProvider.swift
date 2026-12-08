enum AgentProvider: String, CaseIterable, Sendable {
    case codex
    case workBuddy

    var desktopBundleIdentifier: String {
        switch self {
        case .codex: "com.openai.codex"
        case .workBuddy: "com.tencent.workbuddy.mac"
        }
    }
}
