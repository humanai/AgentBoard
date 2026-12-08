import CoreFoundation
import Darwin
import Foundation

enum IPCEvent {
    enum InputFormat {
        case standard
        case workBuddyHook
    }

    static let maximumBytes = 65_536
    static let maximumInputBytes = 262_144
    static let socketPath: String = {
        let size = confstr(_CS_DARWIN_USER_TEMP_DIR, nil, 0)
        if size > 0 {
            var path = [CChar](repeating: 0, count: size)
            if confstr(_CS_DARWIN_USER_TEMP_DIR, &path, path.count) == size {
                return String(cString: path) + "agentboard.sock"
            }
        }
        return "/private/tmp/agentboard-\(geteuid()).sock"
    }()

    static func address(for path: String) -> sockaddr_un? {
        var address = sockaddr_un()
        let bytes = Array(path.utf8)
        guard !bytes.isEmpty, !bytes.contains(0),
              bytes.count < MemoryLayout.size(ofValue: address.sun_path) else { return nil }
        address.sun_family = sa_family_t(AF_UNIX)
        address.sun_len = UInt8(2 + bytes.count + 1)
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: bytes) }
        return address
    }

    static func isOwnUser(_ descriptor: Int32) -> Bool {
        var uid: uid_t = 0
        var gid: gid_t = 0
        return getpeereid(descriptor, &uid, &gid) == 0 && uid == geteuid()
    }

    static func fields(from data: Data, format: InputFormat = .standard) -> [String: Any]? {
        guard let object = try? JSONSerialization.jsonObject(with: data),
              let input = object as? [String: Any] else { return nil }

        if format == .workBuddyHook {
            return workBuddyHookFields(input)
        }
        if let hookEvent = text(input["hook_event_name"], maximumBytes: 32) {
            return codexHookFields(input, event: hookEvent)
        }

        guard let provider = text(input["provider"], maximumBytes: 16),
              ["codex", "workBuddy"].contains(provider),
              let sessionID = text(input["providerSessionID"], maximumBytes: 4096),
              let kind = text(input["eventKind"], maximumBytes: 32) else { return nil }

        var fields: [String: Any] = [
            "provider": provider, "providerSessionID": sessionID, "eventKind": kind,
        ]
        switch kind {
        case "turnStarted":
            break
        case "turnEnded":
            break
        case "promptSubmitted":
            guard text(input["turnID"], maximumBytes: 4096) != nil else { return nil }
        case "workBuddyStopped":
            guard provider == "workBuddy",
                  text(input["turnID"], maximumBytes: 4096) != nil else { return nil }
        case "codexInterrupted":
            guard provider == "codex",
                  text(input["turnID"], maximumBytes: 4096) != nil else { return nil }
        case "permissionRequested":
            guard provider == "codex",
                  text(input["turnID"], maximumBytes: 4096) != nil,
                  text(input["toolName"], maximumBytes: 128) != nil else { return nil }
        case "toolExecutionFinished":
            guard provider == "codex",
                  text(input["turnID"], maximumBytes: 4096) != nil,
                  text(input["toolName"], maximumBytes: 128) != nil else { return nil }
        case "stateObserved":
            guard let state = text(input["normalizedState"], maximumBytes: 32),
                  ["running", "waitingApproval", "waitingAnswer", "completed",
                   "failed", "cancelled", "unknown"].contains(state) else { return nil }
            fields["normalizedState"] = state
        case "requestResolved":
            guard let requestKind = text(input["requestKind"], maximumBytes: 16),
                  ["approval", "answer"].contains(requestKind),
                  text(input["requestID"], maximumBytes: 4096) != nil else { return nil }
            fields["requestKind"] = requestKind
        default:
            return nil
        }

        for name in ["turnID", "requestID", "eventID"] {
            fields[name] = text(input[name], maximumBytes: 4096)
        }
        fields["toolName"] = text(input["toolName"], maximumBytes: 128)
        for name in ["displayTitle", "projectLabel"] {
            fields[name] = text(input[name], maximumBytes: 2048)
        }
        fields["deepLinkTarget"] = text(input["deepLinkTarget"], maximumBytes: 8192)
        for name in ["observedAt", "sourceTimestamp"] {
            fields[name] = date(input[name])?.timeIntervalSince1970
        }
        return fields
    }

    private static func workBuddyHookFields(_ input: [String: Any]) -> [String: Any]? {
        guard let event = text(input["hook_event_name"], maximumBytes: 32),
              let sessionID = text(input["session_id"], maximumBytes: 4096),
              let generationID = text(input["generation_id"], maximumBytes: 4096) else { return nil }

        let kind: String
        switch event {
        case "UserPromptSubmit": kind = "promptSubmitted"
        case "Stop": kind = "workBuddyStopped"
        default: return nil
        }
        return [
            "provider": "workBuddy",
            "providerSessionID": sessionID,
            "turnID": generationID,
            "eventKind": kind,
        ]
    }

    private static func codexHookFields(_ input: [String: Any], event: String) -> [String: Any]? {
        guard let sessionID = text(input["session_id"], maximumBytes: 4096),
              let turnID = text(input["turn_id"], maximumBytes: 4096) else { return nil }

        var fields: [String: Any] = [
            "provider": "codex",
            "providerSessionID": sessionID,
            "turnID": turnID,
        ]
        switch event {
        case "UserPromptSubmit":
            fields["eventKind"] = "promptSubmitted"
        case "PermissionRequest":
            guard let toolName = text(input["tool_name"], maximumBytes: 128) else { return nil }
            fields["eventKind"] = "permissionRequested"
            fields["toolName"] = toolName
        case "PostToolUse":
            guard let toolName = text(input["tool_name"], maximumBytes: 128) else { return nil }
            fields["eventKind"] = "toolExecutionFinished"
            fields["toolName"] = toolName
        case "Stop":
            fields["eventKind"] = "turnEnded"
        case "Interrupt":
            fields["eventKind"] = "codexInterrupted"
        default:
            return nil
        }
        return fields
    }

    static func date(_ value: Any?) -> Date? {
        if let number = value as? NSNumber,
           CFGetTypeID(number) != CFBooleanGetTypeID(), number.doubleValue.isFinite {
            return Date(timeIntervalSince1970: number.doubleValue)
        }
        guard let text = text(value, maximumBytes: 64) else { return nil }
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions.insert(.withFractionalSeconds)
        if let date = formatter.date(from: text) { return date }
        formatter.formatOptions.remove(.withFractionalSeconds)
        return formatter.date(from: text)
    }

    private static func text(_ value: Any?, maximumBytes: Int) -> String? {
        guard let text = value as? String, !text.isEmpty, text.utf8.count <= maximumBytes else {
            return nil
        }
        return text
    }
}
