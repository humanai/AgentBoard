import Foundation
import SQLite3

enum WorkBuddyProvider {
    static let capabilities = ProviderCapabilities(
        startupSnapshot: .verified,
        runningState: .verified,
        approvalState: .verified,
        answerState: .verified,
        sessionDeepLink: .verified
    )

    static func containsLocalSession(_ sessionID: String, homeDirectory: URL) -> Bool {
        guard !sessionID.isEmpty, !sessionID.contains("\0"), sessionID.utf8.count <= 4096 else { return false }
        let databaseURL = homeDirectory.appendingPathComponent(".workbuddy/workbuddy.db")
        var database: OpaquePointer?
        let result = sqlite3_open_v2(databaseURL.path, &database, SQLITE_OPEN_READONLY, nil)
        defer { if let database { sqlite3_close(database) } }
        guard result == SQLITE_OK, let database,
              sqlite3_busy_timeout(database, 40) == SQLITE_OK else { return false }

        let sql = "SELECT 1 FROM sessions WHERE id = ? AND transport = 'local' AND deleted_at IS NULL LIMIT 1"
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(database, sql, -1, &statement, nil) == SQLITE_OK,
              let statement else { return false }
        defer { sqlite3_finalize(statement) }
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        guard sessionID.withCString({ sqlite3_bind_text(statement, 1, $0, -1, transient) }) == SQLITE_OK else {
            return false
        }
        return sqlite3_step(statement) == SQLITE_ROW
    }

    // A nil result indicates an unavailable source. An empty result is a successful idle read.
    static func readSnapshot(
        homeDirectory: URL, clientLaunchedAt: Date? = nil
    ) -> [String: WorkBuddySessionObservation]? {
        let directory = homeDirectory.appendingPathComponent(".workbuddy", isDirectory: true)
        let url = directory.appendingPathComponent("workbuddy.db")
        var database: OpaquePointer?
        let result = sqlite3_open_v2(url.path, &database, SQLITE_OPEN_READONLY, nil)
        defer { if let database { sqlite3_close(database) } }
        guard result == SQLITE_OK, let database, sqlite3_busy_timeout(database, 40) == SQLITE_OK else {
            return nil
        }

        // "active" is also used by idle sessions. Only "working" represents an executing task.
        let sql = """
            SELECT id, status, CASE WHEN status IN ('working', 'pending')
                THEN COALESCE(NULLIF(TRIM(custom_title), ''), NULLIF(TRIM(title), ''), '')
                ELSE '' END, updated_at
            FROM sessions
            WHERE transport = 'local' AND deleted_at IS NULL
              AND status IN ('working', 'pending', 'active', 'completed')
            """
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(database, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
            return nil
        }
        defer { sqlite3_finalize(statement) }

        var snapshot: [String: WorkBuddySessionObservation] = [:]
        var pending: [String: (title: String, updatedAt: Date)] = [:]
        var step = sqlite3_step(statement)
        while step == SQLITE_ROW {
            guard let rawID = sqlite3_column_text(statement, 0), let status = sqlite3_column_text(statement, 1),
                  let title = sqlite3_column_text(statement, 2) else {
                return nil
            }
            let id = String(cString: rawID)
            guard !id.isEmpty, id.utf8.count <= 4096, id.utf8.count == sqlite3_column_bytes(statement, 0) else {
                return nil
            }
            guard sqlite3_column_type(statement, 3) == SQLITE_INTEGER else { return nil }
            let updatedAt = Date(timeIntervalSince1970: Double(sqlite3_column_int64(statement, 3)) / 1000)
            switch String(cString: status) {
            case "pending":
                pending[id] = (String(String(cString: title).prefix(2048)), updatedAt)
            case "working":
                snapshot[id] = WorkBuddySessionObservation(
                    state: .working(title: String(String(cString: title).prefix(2048))), updatedAt: updatedAt
                )
            default:
                snapshot[id] = WorkBuddySessionObservation(state: .idle, updatedAt: updatedAt)
            }
            step = sqlite3_step(statement)
        }
        guard step == SQLITE_DONE else { return nil }
        let projects = directory.appendingPathComponent("projects", isDirectory: true)
        let transcripts = pending.isEmpty ? [:] : transcripts(in: projects, for: Set(pending.keys))
        let records = transcripts.compactMapValues { file in
            readTranscript(in: file, sessionID: file.deletingPathExtension().lastPathComponent,
                           clientLaunchedAt: clientLaunchedAt)
        }
        let openApprovalCalls = records.mapValues(\.openApprovalCalls).filter { !$0.value.isEmpty }
        let approvals = readApprovals(in: directory.appendingPathComponent("audit-log"), for: openApprovalCalls)
        for (sessionID, session) in pending {
            let transcript = records[sessionID]
            let questions = transcript?.openQuestions ?? [:]
            let approval = approvals.bySession[sessionID] ?? ApprovalRecords()
            let openApprovals = approvals.isComplete ? approval.open : [:]
            let unverifiedApprovalCalls: Set<String> = approvals.isComplete
                ? [] : Set((openApprovalCalls[sessionID] ?? [:]).keys).subtracting(approval.resolved.keys)
            let state: WorkBuddySessionObservation.State
            var revision = session.updatedAt
            if !questions.isEmpty || !openApprovals.isEmpty {
                state = .waiting(title: session.title, answers: questions, approvals: openApprovals)
                revision = max(revision, questions.values.max() ?? revision, openApprovals.values.max() ?? revision)
            } else if let terminal = transcript?.terminalAfterRequest, terminal >= session.updatedAt {
                state = .idle
                revision = terminal
            } else if let result = [transcript?.lastAnswer, approval.resolved.values.max()].compactMap({ $0 }).max(),
                      result >= session.updatedAt {
                // The result or approval decision can be committed before SQLite leaves pending.
                state = .working(title: session.title)
                revision = result
            } else {
                state = .pending(transcriptIsReadable: transcript != nil)
            }
            snapshot[sessionID] = WorkBuddySessionObservation(
                state: state, updatedAt: revision, unverifiedApprovalCalls: unverifiedApprovalCalls
            )
        }
        return snapshot
    }

    private static func transcripts(in projects: URL, for sessionIDs: Set<String>) -> [String: URL] {
        let manager = FileManager.default
        let root = projects.resolvingSymlinksInPath()
        guard let folders = try? manager.contentsOfDirectory(
            at: root, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey], options: [.skipsHiddenFiles]
        ) else { return [:] }
        var candidates: [String: URL] = [:]
        var ambiguous: Set<String> = []
        let fileKeys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey]
        for folder in folders {
            guard let values = try? folder.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
                  values.isDirectory == true, values.isSymbolicLink != true else { continue }
            for id in sessionIDs where !id.contains("/") && !id.contains("\\") {
                let file = folder.appendingPathComponent(id + ".jsonl")
                guard let values = try? file.resourceValues(forKeys: fileKeys),
                      values.isRegularFile == true, values.isSymbolicLink != true else { continue }
                if candidates.updateValue(file, forKey: id) != nil { ambiguous.insert(id) }
            }
        }
        return candidates.filter { !ambiguous.contains($0.key) }
    }

    private enum ApprovalTool: String {
        case command = "Bash"
        case fileRead = "Read"
    }

    private struct ApprovalCall {
        let tool: ApprovalTool
        let startedAt: Date
        let requestID: String?
        let earliestAuditAt: Date
    }

    private struct TranscriptRecords {
        var openQuestions: [String: Date] = [:]
        var openApprovalCalls: [String: ApprovalCall] = [:]
        var sawApprovalCall = false
        var userPromptAt: Date?
        var lastAnswer: Date?
        var terminalAfterRequest: Date?
    }

    private static func readTranscript(
        in file: URL, sessionID: String, clientLaunchedAt: Date?
    ) -> TranscriptRecords? {
        guard let handle = try? FileHandle(forReadingFrom: file) else { return nil }
        defer { try? handle.close() }
        guard let end = try? handle.seekToEnd() else { return nil }
        let limit: UInt64 = 1_048_576
        let start = end > limit ? end - limit : 0
        do { try handle.seek(toOffset: start) } catch { return nil }
        guard let data = try? handle.read(upToCount: Int(end - start)),
              let lastNewline = data.lastIndex(of: 0x0A) else { return nil }
        let first = start > 0 ? data.firstIndex(of: 0x0A).map { $0 + 1 } ?? 0 : 0
        guard first <= lastNewline else { return nil }

        var records = TranscriptRecords()
        for line in data[first..<lastNewline].split(separator: 0x0A) {
            guard let record = (try? JSONSerialization.jsonObject(with: Data(line))) as? [String: Any]
            else { return nil }
            guard let type = record["type"] as? String, let milliseconds = record["timestamp"] as? Int64 else {
                continue
            }
            let time = Date(timeIntervalSince1970: Double(milliseconds) / 1000)
            guard clientLaunchedAt.map({ time >= $0 }) ?? true else { continue }
            let recordSession = record["sessionId"] as? String
            if type == "acp-terminal-state", recordSession == nil || recordSession == sessionID {
                if !records.openQuestions.isEmpty || records.sawApprovalCall || records.lastAnswer != nil {
                    records = TranscriptRecords(terminalAfterRequest: time)
                }
                continue
            }
            guard recordSession == sessionID else { continue }
            if type == "message", record["role"] as? String == "user" {
                records = TranscriptRecords(userPromptAt: time)
            }
            guard let name = record["name"] as? String,
                  let id = record["callId"] as? String, !id.isEmpty, id.utf8.count <= 4096 else { continue }
            switch (type, ApprovalTool(rawValue: name)) {
            case ("function_call", let tool?):
                records.sawApprovalCall = true
                if records.openApprovalCalls[id] == nil {
                    var requestID: String?
                    if tool == .fileRead, let providerData = record["providerData"] as? [String: Any],
                       let id = providerData["conversationRequestId"] as? String,
                       !id.isEmpty, id.utf8.count <= 4096 {
                        requestID = id
                    }
                    // File permission events can precede the matching Read in the transcript.
                    let earliestAuditAt = requestID.flatMap { _ in records.userPromptAt } ?? time
                    records.openApprovalCalls[id] = ApprovalCall(
                        tool: tool, startedAt: time, requestID: requestID, earliestAuditAt: earliestAuditAt
                    )
                }
            case ("function_call", nil) where name == "AskUserQuestion":
                guard let rawArguments = record["arguments"] as? String,
                      let arguments = try? JSONSerialization.jsonObject(with: Data(rawArguments.utf8)) as? [String: Any],
                      let questions = arguments["questions"] as? [[String: Any]], !questions.isEmpty else { continue }
                if records.openQuestions[id] == nil { records.openQuestions[id] = time }
            case ("function_call_result", let tool?):
                guard let call = records.openApprovalCalls[id], call.tool == tool,
                      time >= call.startedAt else { continue }
                records.openApprovalCalls[id] = nil
            case ("function_call_result", nil) where name == "AskUserQuestion":
                guard let askedAt = records.openQuestions[id], time >= askedAt else { continue }
                records.openQuestions[id] = nil
                if record["status"] as? String == "completed" { records.lastAnswer = time }
            default:
                continue
            }
        }
        return records
    }

    private struct ApprovalRecords {
        var open: [String: Date] = [:]
        var resolved: [String: Date] = [:]
    }

    private struct AuditRecord: Decodable {
        let eventType: String
        let decision: String
        let timestamp: Int64
        let sessionId: String?
        let toolCallId: String?
        let requestId: String?
    }

    private struct AuditKey: Hashable {
        let sessionID: String
        let callID: String
        let requestID: String
    }

    private struct AuditTimes {
        var askedAt: Date?
        var resolvedAt: Date?
    }

    private static func readApprovals(
        in directory: URL, for calls: [String: [String: ApprovalCall]]
    ) -> (bySession: [String: ApprovalRecords], isComplete: Bool) {
        guard let earliest = calls.values.compactMap({ $0.values.map(\.earliestAuditAt).min() }).min() else {
            return ([:], true)
        }
        let manager = FileManager.default
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]
        let spool = directory.appendingPathComponent("spool", isDirectory: true)
        var isComplete = true
        var files: [URL] = []
        // Read the spool list first so that a subsequent archive listing can see files moved during rotation.
        do {
            files = try manager.contentsOfDirectory(at: spool, includingPropertiesForKeys: Array(keys))
                .filter { $0.lastPathComponent.hasPrefix("audit-spool-") && $0.pathExtension == "jsonl" }
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            // WorkBuddy need not keep an empty spool directory.
        } catch {
            isComplete = false
        }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyy-MM-dd"
        let earliestDay = formatter.string(from: earliest.addingTimeInterval(-86_400))
        do {
            let archives = try manager.contentsOfDirectory(at: directory, includingPropertiesForKeys: Array(keys))
            files += archives.filter { file in
                let name = file.lastPathComponent
                return name.range(of: #"^\d{4}-\d{2}-\d{2}(\.\d+)?\.jsonl$"#, options: .regularExpression) != nil
                    && name.prefix(10) >= earliestDay
            }
        } catch {
            isComplete = false
        }
        let decoder = JSONDecoder()
        var requests: [AuditKey: AuditTimes] = [:]
        for file in files {
            guard let values = try? file.resourceValues(forKeys: keys),
                  values.isRegularFile == true, values.isSymbolicLink != true,
                  let size = values.fileSize, size <= 8_388_608,
                  let data = try? Data(contentsOf: file) else {
                isComplete = false
                continue
            }
            if data.isEmpty { continue }
            guard let lastNewline = data.lastIndex(of: 0x0A) else {
                isComplete = false
                continue
            }
            if lastNewline != data.count - 1 { isComplete = false }
            for line in data[..<lastNewline].split(separator: 0x0A) {
                guard let record = try? decoder.decode(AuditRecord.self, from: Data(line)) else {
                    isComplete = false
                    continue
                }
                guard let sessionID = record.sessionId, let callID = record.toolCallId,
                      let call = calls[sessionID]?[callID],
                      let requestID = record.requestId, !requestID.isEmpty, requestID.utf8.count <= 4096,
                      call.requestID.map({ $0 == requestID }) ?? true else { continue }
                let time = Date(timeIntervalSince1970: Double(record.timestamp) / 1000)
                guard time >= call.earliestAuditAt else { continue }
                let key = AuditKey(sessionID: sessionID, callID: callID, requestID: requestID)
                var times = requests[key] ?? AuditTimes()
                switch (call.tool, record.eventType, record.decision) {
                case (.command, "command-safety.ask-matched", "info"),
                     (.fileRead, "file-safety.needs-approval", "info"):
                    times.askedAt = min(times.askedAt ?? time, time)
                case (.command, "command-safety.approved", "approved"),
                     (.command, "command-safety.rejected", "rejected"),
                     (.fileRead, "file-safety.approved", "approved"),
                     (.fileRead, "file-safety.rejected", "rejected"):
                    times.resolvedAt = max(times.resolvedAt ?? time, time)
                default:
                    continue
                }
                requests[key] = times
            }
        }
        var latestRequests: [String: [String: (time: Date, resolution: Date?)]] = [:]
        for (key, times) in requests {
            guard let ask = times.askedAt,
                  latestRequests[key.sessionID]?[key.callID].map({ $0.time <= ask }) ?? true else { continue }
            let resolution = times.resolvedAt.flatMap { $0 >= ask ? $0 : nil }
            latestRequests[key.sessionID, default: [:]][key.callID] = (ask, resolution)
        }
        let matched = latestRequests.mapValues { requests in
            ApprovalRecords(
                open: requests.compactMapValues { $0.resolution == nil ? $0.time : nil },
                resolved: requests.compactMapValues(\.resolution)
            )
        }
        return (matched, isComplete)
    }
}
