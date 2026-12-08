import Foundation

struct HookConfiguration {
    let command: String
    let groupJSON: String

    init?(provider: AgentProvider, bundleURL: URL) {
        let scriptName = switch provider {
        case .codex: "dispatch-codex-hook.sh"
        case .workBuddy: "dispatch-workbuddy-hook.sh"
        }
        let script = bundleURL.appendingPathComponent("Contents/Resources/\(scriptName)").path
        let helper = bundleURL.appendingPathComponent("Contents/Helpers/hook-helper").path
        let fileManager = FileManager.default
        guard fileManager.isExecutableFile(atPath: script),
              fileManager.isExecutableFile(atPath: helper) else { return nil }

        let command = [script, helper].map(Self.quoteShellArgument).joined(separator: " ")
        var entry: [String: Any] = ["type": "command", "command": command]
        var group: [String: Any] = [:]
        if provider == .workBuddy {
            entry["timeout"] = 3
            group["matcher"] = ""
        }
        group["hooks"] = [entry]
        guard let json = try? JSONSerialization.data(
            withJSONObject: group, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        ) else { return nil }

        self.command = command
        groupJSON = String(decoding: json, as: UTF8.self)
    }

    private static func quoteShellArgument(_ path: String) -> String {
        "'" + path.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}
