import Foundation

enum CodexStartupSnapshotResult {
    case loaded([AgentEvent], isComplete: Bool)
    case failed
}

struct CodexAnswerSnapshot: Sendable {
    let answersBySession: [String: [AgentEvent]]
    let terminalEventsBySession: [String: [AgentEvent]]
    let visibleSessions: Set<String>
    let canRemoveMissingAnswers: Bool
    let isReadable: Bool
    let isComplete: Bool
}

actor CodexAnswerSnapshotMonitor {
    private var reader = CodexStartupSnapshotReader()

    func read(homeDirectory: URL) -> CodexAnswerSnapshot? {
        reader.readAnswers(homeDirectory: homeDirectory)
    }
}

struct CodexStartupSnapshotReader {
    private let fileManager = FileManager.default
    private var rolloutCache: [URL: CachedRollout] = [:]

    static func startupHomeDirectory(
        arguments: [String] = CommandLine.arguments,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        currentUserHome: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> URL {
        if arguments.contains("--codex-startup-snapshot-probe"),
           let fixtureHome = environment["AGENTBOARD_CODEX_STARTUP_SNAPSHOT_PROBE_HOME"] {
            return URL(fileURLWithPath: fixtureHome, isDirectory: true)
        }
        return currentUserHome
    }

    func title(for sessionID: String, homeDirectory: URL) -> String? {
        guard !sessionID.isEmpty else { return nil }
        let indexURL = homeDirectory
            .appendingPathComponent(".codex", isDirectory: true)
            .appendingPathComponent("session_index.jsonl")
        guard let data = try? Data(contentsOf: indexURL) else { return nil }
        return Self.sessionTitle(for: sessionID, in: data)
    }

    func read(homeDirectory: URL, observedAt: Date = Date()) -> CodexStartupSnapshotResult {
        var reader = self
        guard let snapshot = reader.readAnswers(homeDirectory: homeDirectory, observedAt: observedAt),
              snapshot.isReadable else { return .failed }
        return .loaded(snapshot.answersBySession.values.flatMap { $0 }, isComplete: snapshot.isComplete)
    }

    mutating func readAnswers(homeDirectory: URL, observedAt: Date = .now) -> CodexAnswerSnapshot? {
        let codexDirectory = homeDirectory.appendingPathComponent(".codex", isDirectory: true)
        let rolloutDirectory = codexDirectory.appendingPathComponent("sessions", isDirectory: true).resolvingSymlinksInPath()
        var isRolloutDirectory: ObjCBool = false
        guard let sessions = CodexLocalSessionCatalog().sessions(homeDirectory: homeDirectory),
              fileManager.fileExists(atPath: rolloutDirectory.path, isDirectory: &isRolloutDirectory),
              isRolloutDirectory.boolValue else { return nil }

        var requestsBySession: [String: SessionRequests] = [:]
        var enumerationFailed = false
        var unreadableSessions: Set<String> = []
        var filesBySession: [String: Set<URL>] = [:]
        for (sessionID, session) in sessions {
            guard let path = session.rolloutPath, path.hasPrefix("/") else { continue }
            let url = URL(fileURLWithPath: path).resolvingSymlinksInPath()
            if Self.isRollout(url, inside: rolloutDirectory), fileManager.fileExists(atPath: url.path) {
                filesBySession[sessionID, default: []].insert(url)
            }
        }
        guard let enumerator = fileManager.enumerator(
            at: rolloutDirectory,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles],
            errorHandler: { _, _ in enumerationFailed = true; return true }
        ) else { return nil }
        for case let fileURL as URL in enumerator {
            let url = fileURL.resolvingSymlinksInPath()
            guard Self.isRollout(url, inside: rolloutDirectory),
                  let sessionID = Self.sessionID(from: url.lastPathComponent),
                  sessions[sessionID] != nil else { continue }
            filesBySession[sessionID, default: []].insert(url)
        }
        let visibleFiles = Set(filesBySession.values.flatMap { $0 })
        rolloutCache = rolloutCache.filter { visibleFiles.contains($0.key) }
        for (sessionID, files) in filesBySession {
            var sessionRequests = SessionRequests()
            for fileURL in files.sorted(by: { $0.path < $1.path }) {
                guard let fileRequests = readRequests(at: fileURL, sessionID: sessionID) else {
                    unreadableSessions.insert(sessionID)
                    break
                }
                sessionRequests.merge(fileRequests)
            }
            if !unreadableSessions.contains(sessionID) {
                requestsBySession[sessionID] = sessionRequests
            }
        }

        var answersBySession: [String: [AgentEvent]] = [:]
        var terminalEventsBySession: [String: [AgentEvent]] = [:]
        var isComplete = !enumerationFailed && requestsBySession.count == sessions.count
        for (sessionID, requests) in requestsBySession {
            if let latestTurnID = requests.latestTurnID,
               let terminal = requests.terminals[latestTurnID],
               let terminalAt = terminal.timestamp {
                let key = TaskKey(provider: .codex, providerSessionID: sessionID)
                terminalEventsBySession[sessionID] = [AgentEvent(
                    key: key,
                    kind: terminal.kind == .completed ? .turnEnded : .codexInterrupted,
                    observedAt: observedAt,
                    origin: .startupSnapshot,
                    sourceTimestamp: terminalAt,
                    turnID: latestTurnID,
                    eventID: "startup-terminal:\(latestTurnID):\(terminal.kind.rawValue)",
                    displayTitle: sessions[sessionID]?.title
                )]
            }
            guard let questions = requests.unansweredQuestions else {
                isComplete = false
                continue
            }
            answersBySession[sessionID] = questions.map { question in
                AgentEvent(
                    key: TaskKey(provider: .codex, providerSessionID: sessionID),
                    kind: .stateObserved(.waitingAnswer),
                    observedAt: observedAt,
                    origin: .startupSnapshot,
                    sourceTimestamp: question.timestamp,
                    turnID: question.turnID,
                    requestID: question.requestID,
                    eventID: "startup-answer:\(question.requestID)",
                    displayTitle: sessions[sessionID]?.title
                )
            }
        }
        return CodexAnswerSnapshot(
            answersBySession: answersBySession, terminalEventsBySession: terminalEventsBySession,
            visibleSessions: Set(sessions.keys),
            canRemoveMissingAnswers: !enumerationFailed,
            isReadable: sessions.isEmpty || !requestsBySession.isEmpty,
            isComplete: isComplete
        )
    }

    private struct FileVersion: Equatable {
        let modification: Date
        let size: UInt64
        let inode: UInt64
        let device: UInt64
    }

    private struct CachedRollout {
        let sessionID: String
        let version: FileVersion
        let requests: SessionRequests
        let parsedThrough: UInt64
        let contextualTurnID: String?
    }

    private func fileVersion(_ url: URL) -> FileVersion? {
        guard let attributes = try? fileManager.attributesOfItem(atPath: url.path),
              attributes[.type] as? FileAttributeType == .typeRegular,
              let modification = attributes[.modificationDate] as? Date,
              let size = attributes[.size] as? NSNumber,
              let inode = attributes[.systemFileNumber] as? NSNumber,
              let device = attributes[.systemNumber] as? NSNumber else { return nil }
        return FileVersion(
            modification: modification, size: size.uint64Value,
            inode: inode.uint64Value, device: device.uint64Value
        )
    }

    private mutating func readRequests(at url: URL, sessionID: String) -> SessionRequests? {
        guard let version = fileVersion(url) else { return nil }
        let cached = rolloutCache[url]
        if let cached, cached.sessionID == sessionID, cached.version == version {
            return cached.requests
        }

        // Codex appends JSONL records, including to files already open during a refresh.
        // Reopen from byte zero after replacement, truncate, or a same-size change.
        let append = cached.flatMap { previous in
            previous.sessionID == sessionID
                && previous.version.inode == version.inode
                && previous.version.device == version.device
                && version.size > previous.version.size
                && previous.parsedThrough > 0 ? previous : nil
        }
        let offset = append?.parsedThrough ?? 0
        guard let length = Int(exactly: version.size - offset),
              let file = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? file.close() }
        let data: Data
        do {
            try file.seek(toOffset: offset)
            data = try file.read(upToCount: length) ?? Data()
        } catch {
            return nil
        }
        guard data.count == length,
              append != nil || Self.matchesSession(sessionID, in: data, filename: url.lastPathComponent)
        else { return nil }
        // An incomplete final line remains at the resume point until a later append.
        let completeBytes = data.lastIndex(of: 0x0A).map { $0 + 1 } ?? 0
        var requests = append?.requests ?? SessionRequests()
        var contextualTurnID = append?.contextualTurnID
        guard Self.collectRequests(in: data.prefix(completeBytes), into: &requests, contextualTurnID: &contextualTurnID)
        else { return nil }
        rolloutCache[url] = CachedRollout(
            sessionID: sessionID, version: version, requests: requests,
            parsedThrough: offset + UInt64(completeBytes), contextualTurnID: contextualTurnID
        )
        return requests
    }

    private struct QuestionReference: Hashable {
        let itemID: String
        let index: Int
    }

    private struct Question {
        let requestID: String
        let reference: QuestionReference?
        let turnID: String?
        let timestamp: Date?
    }

    private struct TurnStart {
        let timestamp: Date?
    }

    private struct SessionRequests {
        enum TerminalKind: String {
            case completed
            case aborted
        }

        struct Terminal {
            let kind: TerminalKind
            let timestamp: Date?
        }

        var questions: [Question] = []
        var seenQuestions: Set<String> = []
        var answered: Set<QuestionReference> = []
        var completedCalls: Set<String> = []
        var starts: [String: TurnStart] = [:]
        var completedTurns: Set<String> = []
        var abortedTurns: Set<String> = []
        var terminals: [String: Terminal] = [:]
        var plainFinalAnswers: [String: Date] = [:]

        mutating func merge(_ other: Self) {
            for question in other.questions where seenQuestions.insert(question.requestID).inserted {
                questions.append(question)
            }
            answered.formUnion(other.answered)
            completedCalls.formUnion(other.completedCalls)
            completedTurns.formUnion(other.completedTurns)
            abortedTurns.formUnion(other.abortedTurns)
            for (turnID, terminal) in other.terminals {
                if terminals[turnID]?.timestamp.map({ $0 >= (terminal.timestamp ?? .distantPast) }) != true {
                    terminals[turnID] = terminal
                }
            }
            for (turnID, start) in other.starts {
                observeTurnStart(turnID, timestamp: start.timestamp)
            }
            plainFinalAnswers.merge(other.plainFinalAnswers, uniquingKeysWith: max)
        }

        mutating func observeTurnStart(_ turnID: String, timestamp: Date?) {
            if let previous = starts[turnID]?.timestamp,
               timestamp.map({ $0 >= previous }) ?? true { return }
            starts[turnID] = TurnStart(timestamp: timestamp)
        }

        // nil means the pending items cannot be assigned to one current turn.
        var unansweredQuestions: [Question]? {
            let pending = questions.filter(isPending)
            guard let first = pending.first else { return pending }
            if !starts.isEmpty {
                guard let latestTurnID else { return nil }
                if pending.contains(where: { $0.turnID == nil }) { return nil }
                return pending.filter { $0.turnID == latestTurnID }
            }
            if pending.contains(where: { $0.turnID == nil }) {
                // Children of a single recorded question item can be recovered together.
                guard pending.allSatisfy({
                    $0.turnID == nil && $0.reference?.itemID == first.reference?.itemID
                }) else { return nil }
                return pending
            }
            let questionsByTurn = Dictionary(grouping: pending, by: \.turnID)
            guard questionsByTurn.count > 1 else { return pending }

            let datedTurns = questionsByTurn.values.compactMap { questions -> (Date, [Question])? in
                let times = questions.compactMap(\.timestamp)
                guard times.count == questions.count, let latest = times.max() else { return nil }
                return (latest, questions)
            }
            guard datedTurns.count == questionsByTurn.count else { return nil }
            let orderedTurns = datedTurns.sorted { $0.0 > $1.0 }
            guard orderedTurns[0].0 > orderedTurns[1].0 else { return nil }
            return orderedTurns[0].1
        }

        var latestTurnID: String? {
            if starts.count == 1 { return starts.keys.first }
            let dated = starts.compactMap { id, start in start.timestamp.map { (id, $0) } }
                .sorted { $0.1 > $1.1 }
            guard dated.count == starts.count, dated.count > 1, dated[0].1 > dated[1].1 else { return nil }
            return dated[0].0
        }

        private func isPending(_ question: Question) -> Bool {
            if let turnID = question.turnID, abortedTurns.contains(turnID) { return false }
            if let reference = question.reference {
                if answered.contains(reference) { return false }
                if let turnID = question.turnID, let finalAt = plainFinalAnswers[turnID],
                   let askedAt = question.timestamp, finalAt > askedAt { return false }
                return true
            }
            guard let turnID = question.turnID else { return false }
            return !completedTurns.contains(turnID) && !completedCalls.contains(question.requestID)
        }
    }

    private static func sessionTitle(for sessionID: String, in data: Data) -> String? {
        var title: String?
        for line in completeLines(data) {
            guard let record = jsonObject(line),
                  record["id"] as? String == sessionID,
                  let candidate = record["thread_name"] as? String,
                  !candidate.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
            title = candidate
        }
        return title
    }

    private static func collectRequests(
        in data: Data, into requests: inout SessionRequests, contextualTurnID: inout String?
    ) -> Bool {
        for line in completeLines(data) {
            guard let record = jsonObject(line) else { return false }
            let payload = record["payload"] as? [String: Any] ?? [:]
            let recordType = record["type"] as? String
            let type = payload["type"] as? String
            let explicitTurnID = nonemptyString(payload["turn_id"]) ?? nonemptyString(record["turn_id"])
            if recordType == "turn_context" {
                contextualTurnID = explicitTurnID
            } else if recordType == "event_msg", let explicitTurnID {
                if type == "task_started" {
                    contextualTurnID = explicitTurnID
                    requests.observeTurnStart(explicitTurnID, timestamp: parseTimestamp(record["timestamp"] as? String))
                } else if type == "task_complete" {
                    requests.completedTurns.insert(explicitTurnID)
                    requests.terminals[explicitTurnID] = SessionRequests.Terminal(
                        kind: .completed, timestamp: parseTimestamp(record["timestamp"] as? String)
                    )
                    if contextualTurnID == explicitTurnID { contextualTurnID = nil }
                } else if type == "turn_aborted" {
                    requests.abortedTurns.insert(explicitTurnID)
                    requests.terminals[explicitTurnID] = SessionRequests.Terminal(
                        kind: .aborted, timestamp: parseTimestamp(record["timestamp"] as? String)
                    )
                    if contextualTurnID == explicitTurnID { contextualTurnID = nil }
                }
            }
            let turnID = explicitTurnID ?? contextualTurnID
            if recordType == "event_msg", type == "item_completed",
               let item = payload["item"] as? [String: Any],
               item["type"] as? String == "AgentMessage", item["phase"] as? String == "final_answer" {
                collectFinalAnswer(item, turnID: turnID, timestamp: parseTimestamp(record["timestamp"] as? String),
                                   into: &requests)
            } else if recordType == "response_item", type == "function_call",
                      payload["name"] as? String == "request_user_input", let turnID,
                      let callID = nonemptyString(payload["call_id"]), hasQuestions(payload) {
                let requestID = "input:\(callID)"
                if requests.seenQuestions.insert(requestID).inserted {
                    requests.questions.append(Question(
                        requestID: requestID, reference: nil, turnID: turnID,
                        timestamp: parseTimestamp(record["timestamp"] as? String)
                    ))
                }
            } else if (recordType == "response_item" && type == "function_call_output"
                       || recordType == "retained_context" && type == "verified_answer"),
                      let callID = nonemptyString(payload["call_id"]) {
                requests.completedCalls.insert("input:\(callID)")
            }
            requests.answered.formUnion(replyReferences(record))
        }
        return true
    }

    private static func collectFinalAnswer(
        _ item: [String: Any], turnID: String?, timestamp: Date?, into requests: inout SessionRequests
    ) {
        let values = item["questions"] as? [Any] ?? []
        if item["delivery"] as? String == "async", let itemID = nonemptyString(item["id"]),
           !values.isEmpty {
            for index in values.indices {
                let requestID = "\(itemID):\(index)"
                guard requests.seenQuestions.insert(requestID).inserted else { continue }
                requests.questions.append(Question(
                    requestID: requestID, reference: QuestionReference(itemID: itemID, index: index),
                    turnID: turnID, timestamp: timestamp
                ))
            }
        } else if values.isEmpty, let turnID, let timestamp,
                  requests.plainFinalAnswers[turnID].map({ $0 < timestamp }) ?? true {
            requests.plainFinalAnswers[turnID] = timestamp
        }
    }

    private static func hasQuestions(_ payload: [String: Any]) -> Bool {
        guard let arguments = payload["arguments"] as? String,
              let data = arguments.data(using: .utf8),
              let questions = jsonObject(data)?["questions"] as? [Any] else { return false }
        return !questions.isEmpty
    }

    private static func nonemptyString(_ value: Any?) -> String? {
        guard let string = value as? String, !string.isEmpty else { return nil }
        return string
    }

    private static func replyReferences(_ record: [String: Any]) -> [QuestionReference] {
        let payload = record["payload"] as? [String: Any] ?? record
        guard (payload["role"] as? String ?? record["role"] as? String) == "user",
              let content = payload["content"] ?? record["content"] else { return [] }
        return bodyTexts(content).flatMap { text in
            markedReplyValues(text).compactMap { value in
                guard let data = value.data(using: .utf8),
                      let tuple = try? JSONSerialization.jsonObject(with: data) as? [Any],
                      tuple.count >= 3,
                      tuple[0] as? String == "request_user_input_async",
                      let itemID = tuple[1] as? String,
                      let index = tuple[2] as? Int,
                      !itemID.isEmpty, index >= 0 else { return nil }
                return QuestionReference(itemID: itemID, index: index)
            }
        }
    }

    private static func bodyTexts(_ content: Any) -> [String] {
        if let text = content as? String { return [text] }
        if let parts = content as? [Any] { return parts.flatMap(bodyTexts) }
        guard let part = content as? [String: Any] else { return [] }
        if let text = part["text"] as? String { return [text] }
        return part["content"].map(bodyTexts) ?? []
    }

    private static func markedReplyValues(_ body: String) -> [String] {
        let marker = "<send_user_message_question_reply>"
        var found: [String] = []
        var searchStart = body.startIndex
        while let markerRange = body.range(of: marker, range: searchStart..<body.endIndex) {
            let suffix = markerRange.upperBound
            guard let start = body[suffix...].firstIndex(of: "["),
                  let end = jsonArrayEnd(body, from: start) else {
                searchStart = suffix
                continue
            }
            let fragment = String(body[start...end])
            if let data = fragment.data(using: .utf8),
               let replies = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] {
                found.append(contentsOf: replies.compactMap { $0["questionItemId"] as? String })
            }
            searchStart = body.index(after: end)
        }
        return found
    }

    private static func jsonArrayEnd(_ text: String, from start: String.Index) -> String.Index? {
        var depth = 0
        var quoted = false
        var escaped = false
        var cursor = start
        while cursor < text.endIndex {
            let character = text[cursor]
            if quoted {
                if escaped { escaped = false }
                else if character == "\\" { escaped = true }
                else if character == "\"" { quoted = false }
            } else if character == "\"" { quoted = true }
            else if character == "[" { depth += 1 }
            else if character == "]" {
                depth -= 1
                if depth == 0 { return cursor }
            }
            cursor = text.index(after: cursor)
        }
        return nil
    }

    private static func sessionID(from filename: String) -> String? {
        let stem = filename.dropLast(".jsonl".count)
        // Some registered rollouts include an extra UUID after the session UUID.
        guard !stem.contains("_"), stem.count >= 36 else { return nil }
        let candidate = String(stem.suffix(36))
        return UUID(uuidString: candidate)?.uuidString.lowercased()
    }

    private static func isRollout(_ url: URL, inside directory: URL) -> Bool {
        url.path.hasPrefix(directory.path + "/")
            && url.lastPathComponent.hasPrefix("rollout-")
            && url.pathExtension == "jsonl"
    }

    private static func matchesSession(_ sessionID: String, in data: Data, filename: String) -> Bool {
        if let firstLine = completeLines(data).first(where: { _ in true }),
           let metadata = jsonObject(firstLine), metadata["type"] as? String == "session_meta" {
            let payload = metadata["payload"] as? [String: Any]
            let recordedID = nonemptyString(payload?["id"]).flatMap(UUID.init(uuidString:))
            return recordedID?.uuidString.lowercased() == sessionID
        }
        return Self.sessionID(from: filename) == sessionID
    }

    private static func parseTimestamp(_ value: String?) -> Date? {
        guard let value else { return nil }
        return (try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(value))
            ?? (try? Date.ISO8601FormatStyle().parse(value))
    }

    private static func jsonObject(_ line: Data) -> [String: Any]? {
        guard let object = try? JSONSerialization.jsonObject(with: line) else { return nil }
        return object as? [String: Any]
    }

    private static func completeLines(_ data: Data) -> some Sequence<Data> {
        // Use slices so a rollout is never duplicated into an array of records.
        sequence(state: data.startIndex) { start -> Data? in
            while let end = data[start...].firstIndex(of: 0x0A) {
                let line = data[start..<end]
                start = data.index(after: end)
                if !line.allSatisfy({ $0 == 0x20 || $0 == 0x09 || $0 == 0x0D }) {
                    return line
                }
            }
            return nil
        }
    }
}
