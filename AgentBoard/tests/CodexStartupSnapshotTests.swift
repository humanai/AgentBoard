import Foundation
import SQLite3

@main
@MainActor
private struct CodexStartupSnapshotTests {
    static func main() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("agentboard-startup-snapshot-\(UUID().uuidString)", isDirectory: true)
        let codex = root.appendingPathComponent(".codex", isDirectory: true)
        let sessions = codex.appendingPathComponent("sessions/2026/12/05", isDirectory: true)
        try FileManager.default.createDirectory(at: sessions, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let firstSession = "11111111-1111-4111-8111-111111111111"
        let secondSession = "22222222-2222-4222-8222-222222222222"
        let ordinarySession = "44444444-4444-4444-8444-444444444444"
        try writeCatalog(root, sessions: [
            firstSession: "Open question", secondSession: "Answered question", ordinarySession: "Ordinary completed turn"
        ])
        let index = [
            #"{"id":"\#(firstSession)","thread_name":"Open question"}"#,
            #"{"id":"\#(secondSession)","thread_name":"Answered question"}"#,
            #"{"id":"\#(ordinarySession)","thread_name":"Ordinary completed turn"}"#,
            #"{"id":"33333333-3333-4333-8333-333333333333","thread_name":"   "}"#,
            "not-json"
        ].joined(separator: "\n") + "\n"
        try Data(index.utf8).write(to: codex.appendingPathComponent("session_index.jsonl"))

        let titleReader = CodexStartupSnapshotReader()
        try expect(titleReader.title(for: firstSession, homeDirectory: root) == "Open question",
                   "exact session ID should resolve to its indexed title")
        try expect(titleReader.title(for: "unmapped-session", homeDirectory: root) == nil,
                   "an unmapped session should use the short-ID fallback")
        try expect(titleReader.title(for: "", homeDirectory: root) == nil,
                   "an empty session ID must not resolve a title")

        let unanswered = question(id: "item-open", count: 1)
        let partiallyAnswered = question(id: "item-partial", count: 2)
        let reply = response(body: replyBody(itemID: "item-partial", indices: [0]))
        try Data((unanswered + "\n" + partiallyAnswered + "\n").utf8)
            .write(to: sessions.appendingPathComponent("rollout-2026-12-05T12-00-00-\(firstSession).jsonl"))
        try Data((reply + "\n" + question(id: "item-partial", count: 2) + "\n").utf8)
            .write(to: sessions.appendingPathComponent("rollout-2026-12-05T12-01-00-\(firstSession).jsonl"))

        let answered = question(id: "item-done", count: 1)
        let answer = response(body: replyBody(itemID: "item-done", indices: [0]))
        try Data((answered + "\n" + answer + "\n").utf8)
            .write(to: sessions.appendingPathComponent("rollout-2026-12-05T12-02-00-\(secondSession).jsonl"))

        let ordinaryTurn = response(body: "The requested task is complete.", role: "assistant")
        try Data((ordinaryTurn + "\n").utf8)
            .write(to: sessions.appendingPathComponent("rollout-2026-12-05T12-03-00-\(ordinarySession).jsonl"))

        let result = CodexStartupSnapshotReader().read(homeDirectory: root, observedAt: Date(timeIntervalSince1970: 100))
        guard case let .loaded(events, true) = result else { throw Failure("reader should load readable sources") }
        try expect(events.count == 2, "one open question and one unanswered child should be restored")
        try expect(events.allSatisfy { $0.kind.isWaitingAnswer }, "restored events must represent waitingAnswer")
        try expect(Set(events.map(\.requestID)).count == 2, "request identifiers must be unique per subquestion")
        let firstSessionRequestIDs = Set(events
            .filter { $0.key.providerSessionID == firstSession }
            .compactMap(\.requestID))
        try expect(firstSessionRequestIDs == ["item-open:0", "item-partial:1"],
                   "a partially answered multi-question item must restore only its unanswered child")
        try expect(events.allSatisfy { $0.origin == .startupSnapshot }, "events must be tagged as startup snapshots")
        try expect(events.allSatisfy { $0.turnID == "turn-fixture" }, "turn identity must be read from the payload schema")
        try expect(events.contains { $0.key.providerSessionID == firstSession && $0.displayTitle == "Open question" },
                   "session title and identity should come from the desktop catalog")
        try expect(events.allSatisfy { $0.key.providerSessionID != ordinarySession },
                   "an ordinary completed assistant turn without structured questions must not create waitingAnswer")

        let store = StateStore()
        let merger = Merger(store: store)
        for event in events { merger.apply(event) }
        let key = TaskKey(provider: .codex, providerSessionID: firstSession)
        try expect(store.item(for: key)?.state == .waitingAnswer, "startup events must create a visible pending task")
        let firstRequest = store.item(for: key)?.requestID
        let resolve = AgentEvent(
            key: key, kind: .requestResolved(.answer), observedAt: Date(timeIntervalSince1970: 101),
            turnID: "turn-fixture", requestID: firstRequest, eventID: "resolve-first"
        )
        merger.apply(resolve)
        try expect(store.item(for: key)?.state == .waitingAnswer && store.item(for: key)?.requestID != firstRequest,
                   "resolving one child request must leave another pending request visible")

        let partialTail = sessions.appendingPathComponent("rollout-2026-12-05T12-03-00-\(firstSession).jsonl")
        try Data(question(id: "incomplete", count: 1).utf8).write(to: partialTail)
        guard case let .loaded(afterTail, true) = CodexStartupSnapshotReader().read(homeDirectory: root) else {
            throw Failure("reader should still load after an incomplete JSONL tail")
        }
        try expect(afterTail.count == 2, "incomplete final records must be ignored")

        let missing = root.appendingPathComponent("missing", isDirectory: true)
        guard case .failed = CodexStartupSnapshotReader().read(homeDirectory: missing) else {
            throw Failure("unreadable or absent source must be distinct from a successful empty scan")
        }
        try expect(titleReader.title(for: firstSession, homeDirectory: missing) == nil,
                   "a missing index should leave the short-ID fallback available")

        let malformed = root.appendingPathComponent("malformed", isDirectory: true)
        let malformedCodex = malformed.appendingPathComponent(".codex", isDirectory: true)
        try FileManager.default.createDirectory(at: malformedCodex, withIntermediateDirectories: true)
        try Data("not-json\n".utf8).write(to: malformedCodex.appendingPathComponent("session_index.jsonl"))
        try expect(titleReader.title(for: firstSession, homeDirectory: malformed) == nil,
                   "a malformed index should leave the short-ID fallback available")

        let malformedSessions = malformedCodex.appendingPathComponent("sessions", isDirectory: true)
        try FileManager.default.createDirectory(at: malformedSessions, withIntermediateDirectories: true)
        guard case .failed = titleReader.read(homeDirectory: malformed) else {
            throw Failure("a missing catalog must not appear synchronized")
        }

        let malformedRollout = sessions.appendingPathComponent("rollout-2026-12-05T12-04-00-\(firstSession).jsonl")
        try Data("not-json\n".utf8).write(to: malformedRollout)
        guard case let .loaded(afterCorruption, false) = titleReader.read(homeDirectory: root) else {
            throw Failure("a failed rollout must mark the scan incomplete")
        }
        try expect(afterCorruption.isEmpty, "a failed rollout must suppress other history for its own session")
        try FileManager.default.removeItem(at: malformedRollout)
        try await verifyCompetingTurns(in: root.appendingPathComponent("competing-turns"))
        try verifyVisibleCurrentQuestions(in: root.appendingPathComponent("visible-current-questions"))
        try await verifyNormalStartup(root, firstSession: firstSession)
        try await verifyStopKeepsQuestions(root, firstSession: firstSession)
        try await verifyCodexRealtimeExpiry(root, sessionID: ordinarySession)
        print("PASS live Codex Stop and Interrupt expire and are not replayed on launch")
        try await verifyCodexLiveAnswers(in: root.appendingPathComponent("live-answers"))
        try verifyCodexAnswerTurnOrdering()
        print("PASS Codex live question appearance, partial and full replies, ordering, source recovery and archive")
        try await verifySourcePresentation(previousHome: root, freshHome: malformed, firstSession: firstSession)
        print("PASS Codex startup snapshot, normal launch, source isolation and live Stop ordering")
        try verifySessionJump(firstSession, secondSession)
        print("PASS exact session URLs, failed handoff retry and terminal row protection")
        try await verifyWorkBuddyCurrentSessions(in: root.appendingPathComponent("workbuddy"))
        print("PASS WorkBuddy startup, local-only recovery, missed Stops, source failure, client exit and terminal expiry")
        try await verifyWorkBuddyAnswers(in: root.appendingPathComponent("workbuddy-answers"))
        print("PASS WorkBuddy live and startup questions, exact result matching and historical exclusion")
        try await verifyWorkBuddyApprovals(in: root.appendingPathComponent("workbuddy-approvals"))
        print("PASS WorkBuddy live and startup approvals, command/file isolation, audit rotation and exact decisions")
    }

    private static func verifyCompetingTurns(in fixtureHome: URL) async throws {
        let codex = fixtureHome.appendingPathComponent(".codex", isDirectory: true)
        let sessions = codex.appendingPathComponent("sessions", isDirectory: true)
        try FileManager.default.createDirectory(at: sessions, withIntermediateDirectories: true)
        let fractionalSession = "55555555-5555-4555-8555-555555555555"
        let integerSession = "66666666-6666-4666-8666-666666666666"
        let tiedSession = "77777777-7777-4777-8777-777777777777"
        let undatedSession = "88888888-8888-4888-8888-888888888888"
        let unidentifiedSession = "99999999-9999-4999-8999-999999999999"
        let singleItemSession = "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa"
        let sessionIDs = [fractionalSession, integerSession, tiedSession, undatedSession,
                          unidentifiedSession, singleItemSession]
        try writeCatalog(fixtureHome, sessions: Dictionary(uniqueKeysWithValues: sessionIDs.map { ($0, $0) }))

        func write(_ records: [String], session: String, fileTime: String = "12-00-00") throws {
            let path = sessions.appendingPathComponent("rollout-2026-12-05T\(fileTime)-\(session).jsonl")
            try Data((records.joined(separator: "\n") + "\n").utf8).write(to: path)
        }

        let earlier = "2026-12-05T12:00:00.123456789Z"
        let later = "2026-12-05T12:00:00.123457789Z"
        let integer = "2026-12-05T12:00:01Z"
        try write([
            question(id: "fractional-new", count: 2, turnID: "new", timestamp: later),
            response(body: replyBody(itemID: "fractional-new", indices: [0]))
        ], session: fractionalSession)
        try write([
            question(id: "fractional-old", count: 1, turnID: "old", timestamp: earlier)
        ], session: fractionalSession, fileTime: "12-00-01")
        try write([
            question(id: "integer-old", count: 1, turnID: "old", timestamp: later),
            question(id: "integer-new", count: 1, turnID: "new", timestamp: integer)
        ], session: integerSession)
        try write([
            question(id: "tied-a", count: 1, turnID: "a", timestamp: later),
            question(id: "tied-b", count: 1, turnID: "b", timestamp: later)
        ], session: tiedSession)
        try write([
            question(id: "undated-a", count: 1, turnID: "a"),
            question(id: "undated-b", count: 1, turnID: "b", timestamp: later)
        ], session: undatedSession)
        try write([
            question(id: "unidentified-a", count: 1, turnID: nil, timestamp: earlier),
            question(id: "unidentified-b", count: 1, turnID: "", timestamp: later)
        ], session: unidentifiedSession)
        try write([
            question(id: "single-item", count: 2, turnID: nil),
            response(body: replyBody(itemID: "single-item", indices: [0]))
        ], session: singleItemSession)

        guard case let .loaded(events, false) = CodexStartupSnapshotReader().read(homeDirectory: fixtureHome) else {
            throw Failure("unorderable sessions should make the snapshot incomplete")
        }
        try expect(Set(events.compactMap(\.requestID)) == ["fractional-new:1", "integer-new:0", "single-item:1"],
                   "only unanswered children of attributable latest turns should be restored")
        let board = BoardStore(startupSnapshotHomeDirectory: fixtureHome)
        await board.startupSnapshotLoad?.value
        board.select(nil)
        try expect(board.sourcePresentation(for: .codex) == .partiallySynchronized,
                   "ambiguous evidence must not appear as a complete scan with no open questions")
        let restored = board.presentation.items.filter { $0.state == .waitingAnswer }
        try expect(restored.count == 3 && restored.count == board.presentation.items.count,
                   "ambiguous sessions should not create unknown rows or suppress confirmed sessions")
        try expect(board.sourcePresentation(for: .workBuddy) == .sourceNotSynchronized,
                   "partial Codex startup evidence should not change WorkBuddy status")
        try FileManager.default.removeItem(at: sessions.appendingPathComponent(
            "rollout-2026-12-05T12-00-00-\(fractionalSession).jsonl"
        ))
        try FileManager.default.removeItem(at: sessions.appendingPathComponent(
            "rollout-2026-12-05T12-00-01-\(fractionalSession).jsonl"
        ))
        try FileManager.default.removeItem(at: sessions.appendingPathComponent(
            "rollout-2026-12-05T12-00-00-\(integerSession).jsonl"
        ))
        try FileManager.default.removeItem(at: sessions.appendingPathComponent(
            "rollout-2026-12-05T12-00-00-\(singleItemSession).jsonl"
        ))
        let ambiguousOnly = BoardStore(startupSnapshotHomeDirectory: fixtureHome)
        await ambiguousOnly.startupSnapshotLoad?.value
        ambiguousOnly.select(nil)
        try expect(ambiguousOnly.presentation.items.isEmpty
                   && ambiguousOnly.sourcePresentation(for: .codex) == .partiallySynchronized,
                   "a snapshot with only ambiguous evidence must not claim it found no unanswered questions")
    }

    private static func verifyVisibleCurrentQuestions(in fixtureHome: URL) throws {
        let sessions = fixtureHome.appendingPathComponent(".codex/sessions", isDirectory: true)
        try FileManager.default.createDirectory(at: sessions, withIntermediateDirectories: true)
        let blocked = "ba000001-0000-4000-8000-000000000001"
        let answered = "ba000002-0000-4000-8000-000000000002"
        let ended = "ba000003-0000-4000-8000-000000000003"
        let superseded = "ba000004-0000-4000-8000-000000000004"
        let sameTurnFinal = "ba000005-0000-4000-8000-000000000005"
        let asyncPending = "ba000006-0000-4000-8000-000000000006"
        let archived = "ba000007-0000-4000-8000-000000000007"
        let subagent = "ba000008-0000-4000-8000-000000000008"
        let remote = "ba000009-0000-4000-8000-000000000009"
        let absent = "ba000010-0000-4000-8000-000000000010"
        let missing = "ba000011-0000-4000-8000-000000000011"
        let aborted = "ba000012-0000-4000-8000-000000000012"
        let missingRollout = "ba000013-0000-4000-8000-000000000013"
        let untrustedRollout = "ba000014-0000-4000-8000-000000000014"
        let visible = [blocked, answered, ended, superseded, sameTurnFinal,
                       asyncPending, aborted, missingRollout, untrustedRollout]
        let dualUUIDFilename = "rollout-2026-12-05T12-00-00-\(blocked)_\(untrustedRollout).jsonl"
        let registeredPath = sessions.appendingPathComponent(dualUUIDFilename)
        try writeCatalog(fixtureHome, sessions: Dictionary(uniqueKeysWithValues: visible.map { ($0, $0) }),
                         archived: archived, subagent: subagent, remote: remote, missing: missing,
                         rolloutPaths: [blocked: registeredPath.path])
        let catalog = CodexLocalSessionCatalog()
        try expect(catalog.contains(blocked.uppercased(), homeDirectory: fixtureHome),
                   "a visible local chat lookup should normalize the known UUID")
        for id in [archived, subagent, remote, absent, missing] {
            try expect(!catalog.contains(id, homeDirectory: fixtureHome),
                       "a hidden, nonlocal, or absent identity is not a jump target")
        }

        func write(_ records: [String], session: String, metadataID: String? = nil) throws {
            let path = session == blocked ? registeredPath
                : sessions.appendingPathComponent("rollout-2026-12-05T12-00-00-\(session).jsonl")
            var lines = records
            if let metadataID {
                lines.insert(serialize(["type": "session_meta", "payload": ["id": metadataID]]), at: 0)
            }
            try Data((lines.joined(separator: "\n") + "\n").utf8).write(to: path)
        }

        let begin = turnEvent("task_started", id: "one", timestamp: "2026-12-05T12:00:00Z")
        let complete = turnEvent("task_complete", id: "one", timestamp: "2026-12-05T12:00:08Z")
        let abort = turnEvent("turn_aborted", id: "one", timestamp: "2026-12-05T12:00:08Z")
        let next = turnEvent("task_started", id: "two", timestamp: "2026-12-05T12:01:00Z")
        let call = standardCall("call-ordinary")
        let output = serialize(["type": "response_item", "payload": [
            "type": "function_call_output", "call_id": "call-ordinary"
        ]])
        let async = question(id: "async-latest", count: 2, turnID: "one", timestamp: "2026-12-05T12:00:04Z")
        let final = serialize(["type": "event_msg", "timestamp": "2026-12-05T12:00:06Z", "payload": [
            "type": "item_completed", "turn_id": "one", "item": ["type": "AgentMessage", "phase": "final_answer"]
        ]])
        try write([begin, call], session: blocked, metadataID: blocked)
        try write([begin, call, output], session: answered)
        try write([begin, call, complete], session: ended)
        try write([begin, async, complete, next], session: superseded)
        try write([begin, async, final, complete], session: sameTurnFinal)
        try write([begin, async, complete, response(body: replyBody(itemID: "async-latest", indices: [0]))],
                  session: asyncPending)
        try write([begin, async, abort], session: aborted)
        try write([begin, async, complete], session: untrustedRollout, metadataID: absent)
        for id in [archived, subagent, remote, absent, missing] {
            try write([begin, async, complete], session: id)
        }
        let reader = CodexStartupSnapshotReader()
        guard case let .loaded(events, false) = reader.read(homeDirectory: fixtureHome) else {
            throw Failure("a visible chat with no rollout must make the scan incomplete")
        }
        var snapshotReader = CodexStartupSnapshotReader()
        guard let snapshot = snapshotReader.readAnswers(homeDirectory: fixtureHome),
              let endedEvent = snapshot.terminalEventsBySession[ended]?.first,
              let abortedEvent = snapshot.terminalEventsBySession[aborted]?.first else {
            throw Failure("the rollout snapshot should expose exact terminal evidence for the latest turns")
        }
        try expect(endedEvent.turnID == "one" && endedEvent.sourceTimestamp != nil,
                   "a completed turn must retain its exact ID and source timestamp")
        guard case .codexInterrupted = abortedEvent.kind else {
            throw Failure("an aborted rollout turn must preserve its cancelled outcome")
        }
        try expect(snapshot.terminalEventsBySession[superseded] == nil,
                   "an older completed turn must not terminate a newer current turn")
        try expect(Set(events.map(\.key.providerSessionID)) == [blocked, asyncPending],
                   "only visible unresolved questions in the latest turn should be restored")
        try expect(Set(events.compactMap(\.requestID)) == ["input:call-ordinary", "async-latest:1"],
                   "a blocking input and the unanswered async child must both restore")
        try expect(snapshot.answersBySession[asyncPending]?.count == 1
                   && snapshot.terminalEventsBySession[asyncPending]?.count == 1,
                   "a completed turn must preserve its still-unanswered question alongside terminal evidence")

        let verified = serialize(["type": "retained_context", "payload": [
            "type": "verified_answer", "turn_id": "one", "call_id": "call-ordinary"
        ]])
        try write([begin, call, verified], session: blocked, metadataID: blocked)
        guard case let .loaded(afterAnswer, false) = reader.read(homeDirectory: fixtureHome) else {
            throw Failure("the second snapshot should load")
        }
        try expect(afterAnswer.map(\.key.providerSessionID) == [asyncPending],
                   "an exact verified blocking answer clears the row before tool output is appended")
        try FileManager.default.removeItem(at: registeredPath)
        for sessionID in visible where sessionID != missingRollout && sessionID != blocked {
            try FileManager.default.removeItem(at: sessions.appendingPathComponent(
                "rollout-2026-12-05T12-00-00-\(sessionID).jsonl"
            ))
        }
        guard case .failed = reader.read(homeDirectory: fixtureHome) else {
            throw Failure("a catalog whose visible records are all unavailable cannot yield an empty success")
        }
    }

    private static func verifyNormalStartup(_ fixtureHome: URL, firstSession: String) async throws {
        let probeEnvironment = ["AGENTBOARD_CODEX_STARTUP_SNAPSHOT_PROBE_HOME": "/unused-probe-home"]
        let home = CodexStartupSnapshotReader.startupHomeDirectory(
            arguments: ["AgentBoard"], environment: probeEnvironment, currentUserHome: fixtureHome
        )
        try expect(home == fixtureHome, "normal launch must load the account home and ignore probe overrides")
        let board = BoardStore(startupSnapshotHomeDirectory: home)
        await board.startupSnapshotLoad?.value
        board.select(nil)
        let key = TaskKey(provider: .codex, providerSessionID: firstSession)
        try expect(board.showsCodexStartupSnapshot && board.sourcePresentation(for: .codex) == .tasks,
                   "normal startup must synchronize the Codex question snapshot")
        try expect(board.presentation.items.contains { $0.id == key && $0.state == .waitingAnswer },
                   "normal startup must restore unanswered questions")
        try expect(board.sourcePresentation(for: .workBuddy) == .sourceNotSynchronized,
                   "loading Codex questions must not synchronize WorkBuddy")

        let probeHome = CodexStartupSnapshotReader.startupHomeDirectory(
            arguments: ["AgentBoard", "--codex-startup-snapshot-probe"],
            environment: probeEnvironment, currentUserHome: fixtureHome
        )
        try expect(probeHome.path == "/unused-probe-home", "explicit probe must continue accepting fixture homes")
    }

    private static func verifyStopKeepsQuestions(_ fixtureHome: URL, firstSession: String) async throws {
        let key = TaskKey(provider: .codex, providerSessionID: firstSession)
        let turn = "turn-fixture"
        let stop = AgentEvent(key: key, kind: .turnEnded, observedAt: .now, turnID: turn)
        let approval = AgentEvent(key: key, kind: .permissionRequested, observedAt: .now, turnID: turn)

        let pendingOnly = BoardStore(startupSnapshotHomeDirectory: fixtureHome)
        await pendingOnly.startupSnapshotLoad?.value
        pendingOnly.receive(stop)
        pendingOnly.select(nil)
        try expect(pendingOnly.presentation.items.first?.state == .waitingAnswer,
                   "Codex Stop cannot answer a restored question")

        let snapshotFirst = BoardStore(startupSnapshotHomeDirectory: fixtureHome)
        await snapshotFirst.startupSnapshotLoad?.value
        snapshotFirst.receive(approval)
        snapshotFirst.receive(stop)
        snapshotFirst.select(nil)
        try expect(snapshotFirst.presentation.items.first?.state == .waitingAnswer,
                   "a Stop clearing a live approval must preserve existing unanswered questions")

        let snapshotLast = BoardStore(startupSnapshotHomeDirectory: fixtureHome)
        snapshotLast.receive(approval)
        snapshotLast.receive(stop)
        await snapshotLast.startupSnapshotLoad?.value
        snapshotLast.select(nil)
        try expect(snapshotLast.presentation.items.first?.state == .waitingAnswer,
                   "a snapshot received after the same-turn Stop must restore independent unanswered questions")
        snapshotLast.receive(AgentEvent(
            key: key, kind: .permissionRequested, observedAt: .now, turnID: "newer-live-approval"
        ))
        snapshotLast.select(nil)
        try expect(snapshotLast.presentation.items.first?.state == .waitingApproval
                   && snapshotLast.presentation.items.first?.turnID == "newer-live-approval",
                   "new live approval must replace a restored older turn for that session")

        let liveFirst = BoardStore(startupSnapshotHomeDirectory: fixtureHome)
        liveFirst.receive(AgentEvent(
            key: key, kind: .permissionRequested, observedAt: .now, turnID: "newer-live-approval"
        ))
        await liveFirst.startupSnapshotLoad?.value
        liveFirst.select(nil)
        try expect(liveFirst.presentation.items.first?.state == .waitingApproval
                   && liveFirst.sourcePresentation(for: .codex) == .noTasks,
                   "a late snapshot must not replace a newer live approval or count it as a restored question")
    }

    private static func verifyCodexRealtimeExpiry(_ fixtureHome: URL, sessionID: String) async throws {
        let board = BoardStore(startupSnapshotHomeDirectory: fixtureHome, terminalLifetime: .milliseconds(350))
        await board.startupSnapshotLoad?.value
        let key = TaskKey(provider: .codex, providerSessionID: sessionID)

        let scenarios: [(String, AgentEvent.Kind, TaskState)] = [
            ("ordinary-stop", .turnEnded, .completed),
            ("manual-stop", .codexInterrupted, .cancelled)
        ]
        for (turn, terminalKind, finalState) in scenarios {
            board.receive(AgentEvent(key: key, kind: .promptSubmitted, observedAt: .now, turnID: turn))
            try await waitUntil("live Codex submission must be visible as running") {
                board.presentation.items.contains { $0.id == key && $0.turnID == turn && $0.state == .running }
            }
            board.receive(AgentEvent(key: key, kind: terminalKind, observedAt: .now, turnID: turn))
            try await waitUntil("live Codex terminal state must be visible before expiry") {
                board.presentation.items.contains { $0.id == key && $0.turnID == turn && $0.state == finalState }
            }
            try await waitUntil("the Codex terminal row must expire") {
                !board.presentation.items.contains { $0.id == key }
            }
            board.receive(AgentEvent(key: key, kind: terminalKind, observedAt: .now, turnID: turn))
            board.select(nil)
            try expect(!board.presentation.items.contains { $0.id == key }, "a duplicate terminal Hook must stay hidden")
        }

        let reopened = BoardStore(startupSnapshotHomeDirectory: fixtureHome)
        reopened.receive(AgentEvent(key: key, kind: .turnEnded, observedAt: .now, turnID: "ordinary-stop"))
        reopened.receive(AgentEvent(key: key, kind: .codexInterrupted, observedAt: .now, turnID: "manual-stop"))
        await reopened.startupSnapshotLoad?.value
        reopened.select(nil)
        try expect(!reopened.presentation.items.contains { $0.id == key }, "a fresh board must not replay terminal rows")
    }

    private static func verifyCodexLiveAnswers(in fixtureHome: URL) async throws {
        let codex = fixtureHome.appendingPathComponent(".codex", isDirectory: true)
        let sessions = codex.appendingPathComponent("sessions", isDirectory: true)
        try FileManager.default.createDirectory(at: sessions, withIntermediateDirectories: true)
        let id = "cafe0000-0000-4000-8000-000000000000"
        let key = TaskKey(provider: .codex, providerSessionID: id)
        let rollout = sessions.appendingPathComponent("rollout-2026-12-05T12-06-00-\(id).jsonl")
        let database = codex.appendingPathComponent("state_5.sqlite")
        try writeCatalog(fixtureHome, sessions: [id: "Live questions"], rolloutPaths: [id: rollout.path])
        let writer = try openFixtureDatabase(database)
        defer { sqlite3_close(writer) }
        try writeFixtureDatabase(writer, name: database.lastPathComponent, sql: """
            PRAGMA journal_mode=WAL;
            CREATE TABLE fixture_write_barrier (id INTEGER);
            """)
        let date = ISO8601DateFormatter()
        func timestamp() -> String { date.string(from: .now) }
        func append(_ records: String) throws {
            let file = try FileHandle(forWritingTo: rollout)
            defer { try? file.close() }
            try file.seekToEnd()
            try file.write(contentsOf: Data(records.utf8))
        }
        try Data((turnEvent("task_started", id: "old", timestamp: "2026-12-05T12:00:00Z") + "\n"
            + question(id: "old-question", count: 1, turnID: "old") + "\n"
            + turnEvent("task_complete", id: "old", timestamp: "2026-12-05T12:00:08Z") + "\n"
            + turnEvent("task_started", id: "active", timestamp: timestamp()) + "\n").utf8).write(to: rollout)

        let board = BoardStore(startupSnapshotHomeDirectory: fixtureHome, codexAnswerRefreshInterval: .milliseconds(30))
        await board.startupSnapshotLoad?.value
        try expect(board.sourcePresentation(for: .codex) == .noTasks, "older unresolved history must never be recovered")
        let other = TaskKey(provider: .workBuddy, providerSessionID: "other-running-session")
        board.receive(AgentEvent(key: other, kind: .stateObserved(.running), observedAt: .now))
        board.receive(AgentEvent(key: key, kind: .promptSubmitted, observedAt: .now, turnID: "active"))
        board.receive(AgentEvent(key: key, kind: .turnEnded, observedAt: .now, turnID: "active"))

        let questions = question(id: "live-group", count: 2, turnID: "active", timestamp: timestamp())
        try append(questions)
        try await Task.sleep(for: .milliseconds(100))
        try expect(!board.presentation.items.contains(where: { $0.state == .waitingAnswer }),
                   "an incomplete final line cannot appear before Codex writes the newline")
        // A live Codex rollout records async acceptance, then an empty final output and
        // a completed turn even when the question card still needs an answer.
        let accepted = serialize(["type": "response_item", "payload": [
            "type": "function_call_output", "call_id": "live-group", "output": #"{"accepted":true}"#
        ]])
        let emptyFinal = serialize(["type": "response_item", "payload": [
            "type": "message", "role": "assistant", "status": "completed", "phase": "final_answer",
            "content": [["type": "output_text", "text": ""]]
        ]])
        let completed = turnEvent("task_complete", id: "active", timestamp: timestamp())
        try append("\n" + [accepted, emptyFinal, completed].joined(separator: "\n") + "\n")
        try await waitUntil("the existing board must place the new question ahead of running work") {
            board.presentation.items.first?.id == key && board.presentation.items.first?.requestID == "live-group:0"
        }

        let corrupt = sessions.appendingPathComponent("rollout-2026-12-05T12-07-00-\(id).jsonl")
        try Data("invalid-json\n".utf8).write(to: corrupt)
        try await waitUntil("an unreadable transcript must report a synchronization failure") {
            board.sourcePresentation(for: .codex) == .sourceNotSynchronized
        }
        try expect(board.presentation.items.first?.requestID == "live-group:0",
                   "an unreadable source must not count as answering a visible question")
        try FileManager.default.removeItem(at: corrupt)

        try append(response(body: replyBody(itemID: "live-group", indices: [0])) + "\n")
        try await waitUntil("answering one child on the same board must keep the remaining question") {
            board.presentation.items.first?.id == key && board.presentation.items.first?.requestID == "live-group:1"
        }
        try append(response(body: replyBody(itemID: "live-group", indices: [1])) + "\n")
        try await waitUntil("answering all children should hide the question and the earlier Stop") {
            !board.presentation.items.contains(where: { $0.id == key })
        }
        try expect(board.presentation.items.contains { $0.id == other && $0.state == .running },
                   "clearing Codex answers must preserve other sources")

        try append(turnEvent("task_started", id: "batch", timestamp: "2099-12-05T11:58:00Z") + "\n"
            + question(id: "batch-questions", count: 2, turnID: "batch", timestamp: "2099-12-05T11:58:10Z")
            + "\n" + turnEvent("task_complete", id: "batch", timestamp: "2099-12-05T11:58:12Z") + "\n")
        try await waitUntil("both questions must be visible as one pending session before batch submission") {
            board.presentation.items.first?.id == key && board.presentation.items.first?.requestID == "batch-questions:0"
        }
        try append(response(body: replyBody(itemID: "batch-questions", indices: [0, 1])) + "\n")
        try await waitUntil("one submission with both question references must clear the waiting state") {
            !board.presentation.items.contains(where: { $0.id == key })
        }

        try append(turnEvent("task_started", id: "unanswered", timestamp: "2099-12-05T11:59:00Z") + "\n"
            + question(id: "unconfirmed-dismissal", count: 1, turnID: "unanswered", timestamp: "2099-12-05T11:59:10Z")
            + "\n" + turnEvent("task_complete", id: "unanswered", timestamp: "2099-12-05T11:59:12Z") + "\n")
        try await waitUntil("an unanswered question must be visible before the next turn") {
            board.presentation.items.first?.id == key
                && board.presentation.items.first?.requestID == "unconfirmed-dismissal:0"
        }
        try append(turnEvent("task_started", id: "ordinary", timestamp: "2099-12-05T12:00:00Z") + "\n"
            + response(body: "Done.", role: "assistant") + "\n"
            + turnEvent("task_complete", id: "ordinary", timestamp: "2099-12-05T12:01:00Z") + "\n")
        try await waitUntil("a later ordinary turn must clear the earlier unanswered question") {
            !board.presentation.items.contains(where: { $0.id == key })
        }

        try append(turnEvent("task_started", id: "next", timestamp: "2099-12-05T12:02:00Z") + "\n"
            + question(id: "next-question", count: 1, turnID: "next", timestamp: "2099-12-05T12:03:00Z") + "\n")
        try await waitUntil("another turn must be detected without restarting AgentBoard") {
            board.presentation.items.first?.id == key && board.presentation.items.first?.requestID == "next-question:0"
        }
        try writeFixtureDatabase(writer, name: database.lastPathComponent,
                                 sql: "UPDATE threads SET archived = 1 WHERE id = '\(id)';")
        try await waitUntil("archiving must remove the visible question on the next catalog refresh") {
            !board.presentation.items.contains(where: { $0.id == key })
        }
    }

    private static func verifyCodexAnswerTurnOrdering() throws {
        let store = StateStore()
        let merger = Merger(store: store)
        let sessionID = "test-turn-ordering"
        let key = TaskKey(provider: .codex, providerSessionID: sessionID)
        let now = Date()
        merger.apply(AgentEvent(
            key: key, kind: .promptSubmitted, observedAt: now.addingTimeInterval(-10), turnID: "previous"
        ))
        merger.apply(AgentEvent(key: key, kind: .turnEnded, observedAt: now, turnID: "previous"))
        let current = AgentEvent(
            key: key, kind: .stateObserved(.waitingAnswer), observedAt: now,
            origin: .startupSnapshot, sourceTimestamp: now.addingTimeInterval(-1),
            turnID: "current", requestID: "current-question"
        )
        _ = merger.reconcileCodexAnswers(
            [sessionID: [current]], visibleSessions: [sessionID], canRemoveMissing: true, ignoring: []
        )
        try expect(store.item(for: key)?.requestID == "current-question",
                   "receipt of a delayed Stop cannot hide the next turn's question")

        merger.apply(AgentEvent(key: key, kind: .permissionRequested, observedAt: now, turnID: "newer-approval"))
        _ = merger.reconcileCodexAnswers(
            [sessionID: [current]], visibleSessions: [sessionID], canRemoveMissing: true, ignoring: []
        )
        try expect(store.item(for: key)?.state == .waitingApproval,
                   "the earlier question must not replace a newer turn's approval")
    }

    private static func verifySourcePresentation(previousHome: URL, freshHome: URL, firstSession: String) async throws {
        let previousBoard = BoardStore(startupSnapshotHomeDirectory: previousHome)
        await previousBoard.startupSnapshotLoad?.value
        previousBoard.select(nil)
        let previousKey = TaskKey(provider: .codex, providerSessionID: firstSession)
        try expect(previousBoard.sourcePresentation(for: .codex) == .tasks,
                   "the first launch should have a synchronized Codex snapshot")
        try expect(previousBoard.presentation.items.contains { $0.id == previousKey },
                   "the first launch should present its waiting Codex task")

        let index = previousHome.appendingPathComponent(".codex/sqlite/codex.db")
        try FileManager.default.removeItem(at: index)
        let failedBoard = BoardStore(startupSnapshotHomeDirectory: previousHome)
        let workBuddySource = failedBoard.sourcePresentation(for: .workBuddy)
        let liveCodex = TaskKey(provider: .codex, providerSessionID: "live-codex")
        let liveWorkBuddy = TaskKey(provider: .workBuddy, providerSessionID: "live-workbuddy")
        failedBoard.receive(AgentEvent(key: liveCodex, kind: .permissionRequested, observedAt: .now, turnID: "live-turn"))
        failedBoard.receive(AgentEvent(key: liveWorkBuddy, kind: .stateObserved(.running), observedAt: .now))
        await failedBoard.startupSnapshotLoad?.value
        failedBoard.select(nil)
        try expect(failedBoard.sourcePresentation(for: .codex) == .sourceNotSynchronized,
                   "a failed Codex source must stay unsynchronized with new realtime tasks")
        try expect(failedBoard.sourcePresentation(for: .workBuddy) == workBuddySource,
                   "a Codex snapshot failure must not change the WorkBuddy source status")
        try expect(Set(failedBoard.presentation.items.map(\.id)) == [liveCodex, liveWorkBuddy],
                   "a failed snapshot must not replay previous rows or suppress current realtime rows")
        failedBoard.select(.noTasks)
        try expect(failedBoard.sourcePresentation(for: .codex) == .noTasks,
                   "the no-tasks demo must display its own source status after a failed live snapshot")
        failedBoard.select(nil)
        try expect(failedBoard.sourcePresentation(for: .codex) == .sourceNotSynchronized,
                   "returning to live sources must restore the failed snapshot status")

        try writeCatalog(freshHome, sessions: [:])
        let emptyBoard = BoardStore(startupSnapshotHomeDirectory: freshHome)
        await emptyBoard.startupSnapshotLoad?.value
        try expect(emptyBoard.sourcePresentation(for: .codex) == .noTasks,
                   "a readable empty source must display no tasks")
        emptyBoard.select(.unsynchronized)
        try expect(emptyBoard.sourcePresentation(for: .codex) == .sourceNotSynchronized,
                   "the unsynchronized demo must display its own source status after a successful live snapshot")

        let sessionsPath = freshHome.appendingPathComponent(".codex/sessions")
        try FileManager.default.removeItem(at: sessionsPath)
        try Data().write(to: sessionsPath)
        guard case .failed = CodexStartupSnapshotReader().read(homeDirectory: freshHome) else {
            throw Failure("the sessions source must be a directory")
        }
    }

    private static func verifySessionJump(_ firstSession: String, _ secondSession: String) throws {
        let first = TaskKey(provider: .codex, providerSessionID: firstSession)
        let letters = "abcdefab-cdef-4abc-8def-abcdefabcdef"
        let second = TaskKey(provider: .codex, providerSessionID: letters.uppercased())
        let invalid = TaskKey(provider: .codex, providerSessionID: firstSession + "/extra?query=1")
        let embeddedNUL = TaskKey(provider: .codex, providerSessionID: secondSession + "\0tail")
        let workBuddy = TaskKey(provider: .workBuddy, providerSessionID: "session /?one")
        let invalidWorkBuddy = TaskKey(provider: .workBuddy, providerSessionID: "current\0suffix")
        var urls: [String] = []
        var acceptsURL = false
        var availabilityChecks: [TaskKey] = []
        var visibleKeys: Set<TaskKey> = [
            first, TaskKey(provider: .codex, providerSessionID: letters), workBuddy
        ]
        var lookedUpIDs: [String] = []
        let jumper = SessionJumper(isAvailable: { key in
            availabilityChecks.append(key)
            if key.provider == .codex { lookedUpIDs.append(key.providerSessionID) }
            return visibleKeys.contains(key)
        }, openURL: { url in
            urls.append(url.absoluteString)
            return acceptsURL
        })
        let board = BoardStore(sessionJumper: jumper)
        let invalidWorkBuddyOutcome = jumper.open(invalidWorkBuddy)
        try expect(invalidWorkBuddyOutcome == .failed(.invalidWorkBuddySessionID),
                   "WorkBuddy IDs containing NUL must fail as invalid")
        try expect(availabilityChecks.isEmpty && urls.isEmpty,
                   "invalid WorkBuddy IDs must skip both catalog lookup and URL handoff")
        let originalTime = Date(timeIntervalSince1970: 100)

        for key in [first, second, invalid, embeddedNUL, workBuddy] {
            board.receive(AgentEvent(
                key: key, kind: .stateObserved(.completed), observedAt: originalTime, sourceTimestamp: originalTime,
                turnID: "first-turn", displayTitle: "Same title"
            ))
        }
        board.select(nil)
        try expect(board.presentation.items.count == 5, "all five rows should be visible in the store")
        for (key, failure) in [(invalid, SessionJumper.Failure.invalidCodexSessionID),
                               (embeddedNUL, .invalidCodexSessionID)] {
            guard let row = board.presentation.items.first(where: { $0.id == key }) else {
                throw Failure("expected a visible fixture row")
            }
            board.open(row)
            try expect(board.presentation.sessionJumpFailure == failure && urls.isEmpty,
                       "malformed links must not be handed to macOS")
            board.dismissSessionJumpFailure()
        }
        guard let firstRow = board.presentation.items.first(where: { $0.id == first }),
              let secondRow = board.presentation.items.first(where: { $0.id == second }) else {
            throw Failure("expected both same-title rows")
        }
        try expect(lookedUpIDs.isEmpty, "malformed targets must skip the Codex catalog")
        visibleKeys.remove(first)
        board.open(firstRow)
        try expect(board.presentation.sessionJumpFailure == .codexSessionUnavailable && urls.isEmpty,
                   "a chat that disappears from the local catalog after the row loads must not open")
        visibleKeys.insert(first)
        board.open(firstRow)
        board.select(nil)
        try expect(board.presentation.items.contains(firstRow), "failed handoff must retain the terminal row")
        board.open(firstRow)
        try expect(board.presentation.sessionJumpFailure == .codexOpenFailed,
                   "failed handoff must provide a retryable failure")

        acceptsURL = true
        board.open(firstRow)
        board.select(nil)
        try expect(board.presentation.sessionJumpFailure == nil && board.presentation.items.contains(firstRow),
                   "accepted handoff should clear the failure and leave the terminal row available for retry")
        board.dismissTerminalItem(firstRow)
        board.select(nil)
        try expect(!board.presentation.items.contains(firstRow),
                   "explicit dismissal should remove the original terminal row")

        let nextTime = originalTime.addingTimeInterval(1)
        board.receive(AgentEvent(
            key: second, kind: .turnStarted, observedAt: nextTime, sourceTimestamp: nextTime, turnID: "next-turn"
        ))
        board.open(secondRow)
        board.dismissTerminalItem(secondRow)
        board.select(nil)
        try expect(board.presentation.items.contains { $0.id == second && $0.turnID == "next-turn" },
                   "a stale terminal row must not dismiss a newer turn")
        try expect(urls == [firstSession, firstSession, firstSession, letters].map { "codex://threads/\($0)" },
                   "retry and same-title selection must use the exact session IDs")

        acceptsURL = true
        guard let workBuddyRow = board.presentation.items.first(where: { $0.id == workBuddy }) else {
            throw Failure("expected the WorkBuddy fixture row")
        }
        board.open(workBuddyRow)
        try expect(urls.last == "workbuddy://chat/session%20%2F%3Fone",
                   "WorkBuddy links must encode the session ID as one path component")
        try expect(board.presentation.sessionJumpFailure == nil,
                   "an accepted WorkBuddy handoff should clear the previous failure")
        visibleKeys.remove(workBuddy)
        board.open(workBuddyRow)
        try expect(board.presentation.sessionJumpFailure == .workBuddySessionUnavailable,
                   "a missing WorkBuddy session must keep its row and offer a useful failure")
        board.dismissSessionJumpFailure()

        board.select(.parallel)
        guard let simulated = board.presentation.items.first(where: { $0.state.isTerminal }) else {
            throw Failure("expected a finished demonstration row")
        }
        board.open(simulated)
        try expect(board.presentation.selectedItem == simulated && urls.count == 5,
                   "demonstration rows should still open local details")
    }

    private static func verifyWorkBuddyCurrentSessions(in root: URL) async throws {
        let directory = root.appendingPathComponent(".workbuddy")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let database = directory.appendingPathComponent("workbuddy.db")
        let writer = try openFixtureDatabase(database)
        defer { sqlite3_close(writer) }
        func write(_ sql: String) throws {
            try writeFixtureDatabase(writer, name: database.lastPathComponent, sql: sql)
        }
        try write("""
            PRAGMA journal_mode=WAL;
            CREATE TABLE sessions (
                id TEXT, custom_title TEXT, title TEXT, transport TEXT, deleted_at INTEGER,
                status TEXT, updated_at INTEGER NOT NULL
            );
            INSERT INTO sessions VALUES ('current', 'Current work', 'Default title', 'local', NULL, 'working', 1000);
            INSERT INTO sessions VALUES ('idle', NULL, NULL, 'local', NULL, 'active', 1000);
            INSERT INTO sessions VALUES ('ended-before-launch', NULL, NULL, 'local', NULL, 'completed', 1000);
            INSERT INTO sessions VALUES ('remote', NULL, NULL, 'remote', NULL, 'working', 1000);
            INSERT INTO sessions VALUES ('deleted', NULL, NULL, 'local', 1, 'working', 1000);
            """)
        try expect(WorkBuddyProvider.containsLocalSession("current", homeDirectory: root),
                   "the WorkBuddy catalog should recognize an existing local session")
        try expect(!WorkBuddyProvider.containsLocalSession("current\0suffix", homeDirectory: root),
                   "the WorkBuddy catalog must reject NUL IDs instead of matching their SQLite C-string prefix")
        try expect(!WorkBuddyProvider.containsLocalSession("remote", homeDirectory: root),
                   "the WorkBuddy catalog must not accept a remote session")
        try expect(!WorkBuddyProvider.containsLocalSession("deleted", homeDirectory: root),
                   "the WorkBuddy catalog must not accept a deleted session")
        let key = TaskKey(provider: .workBuddy, providerSessionID: "current")
        var clientIsRunning = true
        let board = BoardStore(
            startupSnapshotHomeDirectory: root, terminalLifetime: .milliseconds(350),
            workBuddyRefreshInterval: .milliseconds(15), isWorkBuddyRunning: { clientIsRunning }
        )
        try await waitUntil("ordinary startup must restore only live local work") {
            let rows = board.presentation.items
            return rows.map(\.id) == [key] && rows.first?.state == .running
                && rows.first?.displayTitle == "Current work" && board.sourcePresentation(for: .workBuddy) == .tasks
        }
        try write("UPDATE sessions SET status = 'active' WHERE id = 'current';")
        try await waitUntil("database-only work must display an observed, unclassified end") {
            board.presentation.items.first?.endedWithoutOutcome == true
        }
        try await waitUntil("the end must expire automatically") { board.presentation.items.isEmpty }
        try expect(board.sourcePresentation(for: .workBuddy) == .noTasks, "an idle readable source is synchronized")

        let reopened = BoardStore(
            startupSnapshotHomeDirectory: root, workBuddyRefreshInterval: .milliseconds(15),
            isWorkBuddyRunning: { clientIsRunning }
        )
        try await waitUntil("reopening must not replay the ended session") {
            reopened.sourcePresentation(for: .workBuddy) == .noTasks && reopened.presentation.items.isEmpty
        }

        func hook(_ kind: AgentEvent.Kind, turn: String, at observedAt: Date = .now) {
            board.receive(AgentEvent(key: key, kind: kind, observedAt: observedAt, turnID: turn))
        }

        try write("UPDATE sessions SET status = 'working' WHERE id = 'current';")
        hook(.promptSubmitted, turn: "hook-1")
        hook(.workBuddyStopped, turn: "hook-1")
        try await waitUntil("the known generation must end while the database still reports working") {
            board.presentation.items.first?.turnID == "hook-1"
                && board.presentation.items.first?.endedWithoutOutcome == true
        }
        try await waitUntil("the lagging database must not resurrect the ended generation") {
            board.presentation.items.isEmpty
        }
        hook(.workBuddyStopped, turn: "hook-1")
        try await Task.sleep(for: .milliseconds(60))
        try expect(board.presentation.items.isEmpty, "a duplicate stop must leave the end hidden")

        try write("UPDATE sessions SET status = 'active' WHERE id = 'current';")
        let promptAt = Date(timeIntervalSince1970: 200)
        hook(.promptSubmitted, turn: "hook-2", at: promptAt)
        try await waitUntil("an identified new generation must take precedence over old idle state") {
            board.presentation.items.first?.turnID == "hook-2" && board.presentation.items.first?.state == .running
        }
        try await Task.sleep(for: .milliseconds(60))
        try expect(board.presentation.items.first?.turnID == "hook-2"
            && board.presentation.items.first?.state == .running,
            "idle without a generation must not end a new Hook generation")

        try write("""
            UPDATE sessions SET status = 'working', custom_title = 'Old working revision', updated_at = 199900
            WHERE id = 'current';
            """)
        try await waitUntil("the old working revision must be sampled") {
            board.presentation.items.first?.displayTitle == "Old working revision"
        }
        try write("UPDATE sessions SET status = 'active', updated_at = 200050 WHERE id = 'current';")
        try await Task.sleep(for: .milliseconds(60))
        try expect(board.presentation.items.first?.state == .running,
                   "working from before a generation cannot confirm later idle for that generation")

        try write("""
            UPDATE sessions SET status = 'working', custom_title = 'Current Hook work', updated_at = 200100
            WHERE id = 'current';
            """)
        try await waitUntil("the post-submission working revision must be sampled") {
            board.presentation.items.first?.displayTitle == "Current Hook work"
        }
        try write("UPDATE sessions SET status = 'active', updated_at = 200050 WHERE id = 'current';")
        try await Task.sleep(for: .milliseconds(60))
        try expect(board.presentation.items.first?.state == .running,
                   "an idle revision older than observed work cannot end it")
        try write("UPDATE sessions SET updated_at = 200200 WHERE id = 'current';")
        try await waitUntil("a later idle revision must end the current Hook work when Stop is missing") {
            board.presentation.items.first?.turnID == "hook-2" && board.presentation.items.first?.endedWithoutOutcome == true
        }
        try await waitUntil("the fallback end must expire automatically") { board.presentation.items.isEmpty }
        hook(.workBuddyStopped, turn: "hook-2")
        try await Task.sleep(for: .milliseconds(60))
        try expect(board.presentation.items.isEmpty, "a delayed Stop must not replay a fallback end")

        hook(.promptSubmitted, turn: "hook-3")
        try write("DROP TABLE sessions;")
        try await waitUntil("an unreadable source must report incomplete synchronization after a live Hook") {
            board.sourcePresentation(for: .workBuddy) == .partiallySynchronized
                && board.presentation.items.first?.turnID == "hook-3"
        }
        clientIsRunning = false
        try await waitUntil("client exit must clear Hook work without presenting an end") {
            board.sourcePresentation(for: .workBuddy) == .sourceNotSynchronized && board.presentation.items.isEmpty
        }
    }

    private static func verifyWorkBuddyAnswers(in root: URL) async throws {
        let directory = root.appendingPathComponent(".workbuddy")
        let project = directory.appendingPathComponent("projects/fixture-project")
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        let database = directory.appendingPathComponent("workbuddy.db")
        let writer = try openFixtureDatabase(database)
        defer { sqlite3_close(writer) }
        func write(_ sql: String) throws {
            try writeFixtureDatabase(writer, name: database.lastPathComponent, sql: sql)
        }
        try write("""
            PRAGMA journal_mode=WAL;
            CREATE TABLE sessions (
                id TEXT, custom_title TEXT, title TEXT, transport TEXT, deleted_at INTEGER,
                status TEXT, updated_at INTEGER NOT NULL
            );
            INSERT INTO sessions VALUES ('current', 'Live question', NULL, 'local', NULL, 'working', 2900);
            INSERT INTO sessions VALUES ('earlier', NULL, NULL, 'local', NULL, 'active', 3200);
            INSERT INTO sessions VALUES ('before-launch', NULL, NULL, 'local', NULL, 'pending', 1000);
            INSERT INTO sessions VALUES ('plain-pending', NULL, NULL, 'local', NULL, 'pending', 4200);
            INSERT INTO sessions VALUES ('hidden', NULL, NULL, 'local', 1, 'pending', 3200);
            INSERT INTO sessions VALUES ('cloud', NULL, NULL, 'cloud', NULL, 'pending', 3200);
            """)
        func question(_ session: String, _ time: Int, call: String = "call-a") -> String {
            serialize([
                "timestamp": time, "type": "function_call", "sessionId": session,
                "name": "AskUserQuestion", "callId": call,
                "arguments": #"{"questions":[{"question":"Example","options":[{"label":"Option"}]}]}"#,
            ])
        }
        func result(_ session: String, _ time: Int, call: String = "call-a") -> String {
            serialize([
                "timestamp": time, "type": "function_call_result", "sessionId": session,
                "name": "AskUserQuestion", "callId": call, "status": "completed",
            ])
        }
        func terminal(_ time: Int, reason: String) -> String {
            serialize(["timestamp": time, "type": "acp-terminal-state", "stopReason": reason])
        }
        func transcript(_ session: String, _ records: [String]) throws {
            try Data((records.joined(separator: "\n") + "\n").utf8)
                .write(to: project.appendingPathComponent(session + ".jsonl"))
        }
        try transcript("earlier", [question("earlier", 3000)])
        try transcript("before-launch", [question("before-launch", 1100)])
        try transcript("plain-pending", [
            question("plain-pending", 3000), terminal(3100, reason: "cancelled"),
            serialize(["timestamp": 4200, "type": "message", "role": "user", "sessionId": "plain-pending"]),
        ])
        try transcript("hidden", [question("hidden", 3200)])
        try transcript("cloud", [question("cloud", 3200)])
        let key = TaskKey(provider: .workBuddy, providerSessionID: "current")
        let launch = Date(timeIntervalSince1970: 2)
        func board() -> BoardStore {
            BoardStore(
                startupSnapshotHomeDirectory: root, terminalLifetime: .milliseconds(350),
                workBuddyRefreshInterval: .milliseconds(15), workBuddyLaunchDate: { launch }
            )
        }
        let live = board()
        try await waitUntil("only live work may show at initial discovery") {
            live.presentation.items.map(\.id) == [key] && live.presentation.items.first?.state == .running
        }
        live.receive(AgentEvent(
            key: key, kind: .promptSubmitted, observedAt: Date(timeIntervalSince1970: 3), turnID: "hook-turn"
        ))
        try transcript("current", [
            question("current", 3100), result("earlier", 3150), result("current", 3160, call: "wrong-call"),
        ])
        try write("UPDATE sessions SET status = 'pending', updated_at = 3100 WHERE id = 'current';")
        try await waitUntil("a recognized question must overlay its running WorkBuddy Hook turn") {
            let rows = live.presentation.items
            return rows.map(\.id) == [key] && rows.first?.state == .waitingAnswer
                && rows.first?.requestID == "call-a" && rows.first?.turnID == "hook-turn"
        }
        let reopened = board()
        try await waitUntil("ordinary startup must recover the genuine unanswered question") {
            reopened.presentation.items.map(\.id) == [key]
                && reopened.presentation.items.first?.state == .waitingAnswer
        }
        try write("ALTER TABLE sessions RENAME TO unavailable_sessions;")
        try await waitUntil("an unreadable database must retain previously observed questions") {
            [live, reopened].allSatisfy {
                $0.presentation.items.first?.state == .waitingAnswer
                    && $0.sourcePresentation(for: .workBuddy) == .partiallySynchronized
            }
        }
        try write("ALTER TABLE unavailable_sessions RENAME TO sessions;")
        try await waitUntil("restoring database access must restore synchronization") {
            live.sourcePresentation(for: .workBuddy) == .tasks
                && reopened.sourcePresentation(for: .workBuddy) == .tasks
        }
        try transcript("current", ["invalid JSON"])
        try await waitUntil("an unreadable pending transcript must preserve the confirmed waiting state") {
            live.sourcePresentation(for: .workBuddy) == .partiallySynchronized
                && live.presentation.items.first?.state == .waitingAnswer
        }
        try transcript("current", [question("current", 3100), result("current", 3300)])
        try await waitUntil("matching the result must clear the question while SQLite is still pending") {
            live.presentation.items.first?.state == .running && reopened.presentation.items.first?.state == .running
                && live.sourcePresentation(for: .workBuddy) == .tasks
        }
        try transcript("current", [
            question("current", 3100), result("current", 3300), terminal(3400, reason: "end_turn"),
        ])
        try write("UPDATE sessions SET status = 'active', updated_at = 3500 WHERE id = 'current';")
        try await waitUntil("the answer and the subsequent end must each keep the same session identity") {
            live.presentation.items.first?.id == key && live.presentation.items.first?.endedWithoutOutcome == true
                && reopened.presentation.items.first?.endedWithoutOutcome == true
        }
        let afterEnd = board()
        try await waitUntil("the completed question must not replay upon restart") {
            afterEnd.sourcePresentation(for: .workBuddy) == .noTasks && afterEnd.presentation.items.isEmpty
        }
        try transcript("current", [question("current", 4000, call: "interrupted-question")])
        try write("UPDATE sessions SET status = 'pending', updated_at = 4000 WHERE id = 'current';")
        try await waitUntil("a new question is recovered only after the previous one ends") {
            afterEnd.presentation.items.first?.requestID == "interrupted-question"
        }
        try transcript("current", [
            question("current", 4000, call: "interrupted-question"), terminal(4100, reason: "cancelled"),
        ])
        try await waitUntil("a terminal event must invalidate the question even if SQLite remains pending") {
            afterEnd.presentation.items.first?.state.isTerminal == true
        }
        let afterInterruption = board()
        try await waitUntil("a terminated question must not reappear at startup") {
            afterInterruption.sourcePresentation(for: .workBuddy) == .noTasks
                && afterInterruption.presentation.items.isEmpty
        }
        afterInterruption.receive(AgentEvent(
            key: key, kind: .promptSubmitted, observedAt: Date(timeIntervalSince1970: 5), turnID: "deletion-turn"
        ))
        try transcript("current", [question("current", 5100, call: "deleted-question")])
        try write("UPDATE sessions SET status = 'pending', updated_at = 5100 WHERE id = 'current';")
        try await waitUntil("a Hook-backed question must appear before its session is deleted") {
            afterInterruption.presentation.items.first?.requestID == "deleted-question"
                && afterInterruption.presentation.items.first?.turnID == "deletion-turn"
        }
        try write("UPDATE sessions SET deleted_at = 5200 WHERE id = 'current';")
        try await waitUntil("a deleted session must clear a Hook-backed question without presenting an end") {
            afterInterruption.sourcePresentation(for: .workBuddy) == .noTasks
                && afterInterruption.presentation.items.isEmpty
        }
    }

    private static func verifyWorkBuddyApprovals(in root: URL) async throws {
        let directory = root.appendingPathComponent(".workbuddy")
        let project = directory.appendingPathComponent("projects/fixture-project")
        let audit = directory.appendingPathComponent("audit-log")
        let spool = audit.appendingPathComponent("spool")
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: spool, withIntermediateDirectories: true)
        let database = directory.appendingPathComponent("workbuddy.db")
        let writer = try openFixtureDatabase(database)
        defer { sqlite3_close(writer) }
        func write(_ sql: String) throws {
            try writeFixtureDatabase(writer, name: database.lastPathComponent, sql: sql)
        }
        try write("""
            PRAGMA journal_mode=WAL;
            CREATE TABLE sessions (
                id TEXT, custom_title TEXT, title TEXT, transport TEXT, deleted_at INTEGER,
                status TEXT, updated_at INTEGER NOT NULL
            );
            INSERT INTO sessions VALUES ('approval', NULL, 'Command approval', 'local', NULL, 'working', 2800);
            INSERT INTO sessions VALUES ('ordinary', NULL, NULL, 'local', NULL, 'pending', 3000);
            INSERT INTO sessions VALUES ('old', NULL, NULL, 'local', NULL, 'pending', 1000);
            """)
        func lines(_ records: [String], to file: URL) throws {
            try Data((records.joined(separator: "\n") + "\n").utf8).write(to: file, options: .atomic)
        }
        func tool(
            _ name: String, _ call: String, _ time: Int, session: String = "approval", result: String? = nil,
            request: String? = nil
        ) -> String {
            var transcriptRecord: [String: Any] = [
                "timestamp": time, "type": result == nil ? "function_call" : "function_call_result",
                "sessionId": session, "name": name, "callId": call, "status": result ?? "",
            ]
            if let request { transcriptRecord["providerData"] = ["conversationRequestId": request] }
            return serialize(transcriptRecord)
        }
        func bash(_ call: String, _ time: Int, session: String = "approval", result: Bool = false) -> String {
            tool("Bash", call, time, session: session, result: result ? "completed" : nil)
        }
        func record(
            _ event: String, _ decision: String, _ time: Int,
            call: String = "allow-call", request: String = "allow-request", session: String = "approval",
            category: String = "command-safety"
        ) -> String {
            serialize([
                "timestamp": time, "eventType": category + "." + event, "decision": decision,
                "sessionId": session, "requestId": request, "toolCallId": call,
            ])
        }
        func fileRecord(
            _ event: String, _ decision: String, _ time: Int, call: String, request: String
        ) -> String {
            record(event, decision, time, call: call, request: request, category: "file-safety")
        }
        func board() -> BoardStore {
            BoardStore(
                startupSnapshotHomeDirectory: root, terminalLifetime: .milliseconds(350),
                workBuddyRefreshInterval: .milliseconds(15), workBuddyLaunchDate: { Date(timeIntervalSince1970: 2) }
            )
        }
        let transcript = project.appendingPathComponent("approval.jsonl")
        let journal = spool.appendingPathComponent("audit-spool-1-1970-01-01.jsonl")
        let archive = audit.appendingPathComponent("1970-01-01.1.jsonl")
        try lines([
            bash("nonapproval-result", 3000, session: "ordinary"),
            bash("nonapproval-result", 3010, session: "ordinary", result: true),
            bash("ordinary-call", 3050, session: "ordinary"),
        ], to: project.appendingPathComponent("ordinary.jsonl"))
        try lines([bash("previous-launch", 1200, session: "old")], to: project.appendingPathComponent("old.jsonl"))
        try lines([
            record("ask-matched", "info", 1300, call: "previous-launch", request: "old-request", session: "old"),
            record("sandbox-executed", "allowed", 3060, call: "ordinary-call", request: "ordinary-request", session: "ordinary"),
            record("ask-matched", "info", 3060, call: "ordinary-call", request: "cross-session"),
        ], to: archive)
        let key = TaskKey(provider: .workBuddy, providerSessionID: "approval")
        let live = board()
        try await waitUntil("an ordinary command and old approval must stay off the board") {
            live.presentation.items.map(\.id) == [key] && live.presentation.items.first?.state == .running
                && live.sourcePresentation(for: .workBuddy) == .tasks
        }
        live.receive(AgentEvent(
            key: key, kind: .promptSubmitted, observedAt: Date(timeIntervalSince1970: 3), turnID: "approval-turn"
        ))
        let allowCall = bash("allow-call", 3100)
        let ask = record("ask-matched", "info", 3120)
        let wrongDecisions = [
            record("approved", "approved", 3200, request: "another-request"),
            record("rejected", "rejected", 3200, session: "ordinary"),
            record("approved", "approved", 3200, call: "another-call"),
            record("approved", "approved", 3105),
        ]
        try lines([allowCall], to: transcript)
        try lines([ask] + wrongDecisions, to: journal)
        try write("UPDATE sessions SET status = 'pending', updated_at = 3110 WHERE id = 'approval';")
        try await waitUntil("only an open command with matching audit evidence should become an approval") {
            live.presentation.items.map(\.id) == [key]
                && live.presentation.items.first?.state == .waitingApproval
                && live.presentation.items.first?.requestID == "allow-call"
                && live.presentation.items.first?.turnID == "approval-turn"
                && live.presentation.items.first?.displayTitle == "Command approval"
        }
        let reopened = board()
        try await waitUntil("normal startup must recover the open command approval") {
            reopened.presentation.items.map(\.id) == [key]
                && reopened.presentation.items.first?.state == .waitingApproval
        }
        try lines([ask] + wrongDecisions, to: archive)
        try lines(["invalid audit data"], to: journal)
        try await waitUntil("a temporarily unreadable audit must preserve confirmed approvals") {
            [live, reopened].allSatisfy {
                $0.presentation.items.first?.state == .waitingApproval
                    && $0.sourcePresentation(for: .workBuddy) == .partiallySynchronized
            }
        }
        try lines([ask], to: journal)
        try await waitUntil("a duplicated spool entry must stay synchronized through archive rotation") {
            [live, reopened].allSatisfy {
                $0.presentation.items.first?.requestID == "allow-call"
                    && $0.sourcePresentation(for: .workBuddy) == .tasks
            }
        }
        let allow = record("approved", "approved", 3300)
        try lines([allow], to: spool.appendingPathComponent("audit-spool-1-1970-01-02.jsonl"))
        try FileManager.default.removeItem(at: journal)
        try await waitUntil("an exact allowance in another audit file must clear the request while SQLite is pending") {
            [live, reopened].allSatisfy { $0.presentation.items.first?.state == .running }
        }
        let afterAllow = board()
        try await waitUntil("a decided approval must not replay at startup") {
            afterAllow.presentation.items.first?.state == .running
        }
        let rejectCall = bash("reject-call", 3400)
        let rejectAsk = record("ask-matched", "info", 3420, call: "reject-call", request: "reject-request")
        let reject = record("rejected", "rejected", 3500, call: "reject-call", request: "reject-request")
        try lines([allowCall, bash("allow-call", 3350, result: true), rejectCall], to: transcript)
        try lines([rejectAsk], to: journal)
        try await waitUntil("the next command must create an independent approval") {
            live.presentation.items.first?.state == .waitingApproval
                && live.presentation.items.first?.requestID == "reject-call"
        }
        try lines([rejectAsk, reject], to: journal)
        try await waitUntil("an exact rejection must clear the approval while the session continues") {
            live.presentation.items.first?.state == .running
        }

        let finalCall = bash("final-call", 3600)
        let finalAsk = record("ask-matched", "info", 3620, call: "final-call", request: "final-request")
        try lines([finalCall], to: transcript)
        try lines([finalAsk], to: journal)
        try await waitUntil("a subsequent open command must still be tracked") {
            live.presentation.items.first?.requestID == "final-call"
        }
        try lines(["invalid audit data"], to: journal)
        try lines([finalCall, bash("final-call", 3700, result: true)], to: transcript)
        try await waitUntil("a matching tool result must clear approval even with unavailable audit data") {
            live.presentation.items.first?.state == .running
        }
        try lines([
            finalCall, bash("final-call", 3700, result: true),
            serialize(["timestamp": 3800, "type": "acp-terminal-state", "stopReason": "end_turn"]),
        ], to: transcript)
        try await waitUntil("ending the current turn must show a brief terminal row") {
            live.presentation.items.first?.state.isTerminal == true
        }
        let afterEnd = board()
        try await waitUntil("a terminal command or approval must not replay upon restart") {
            afterEnd.presentation.items.isEmpty && afterEnd.sourcePresentation(for: .workBuddy) == .partiallySynchronized
        }

        try write("""
            UPDATE sessions SET status = 'active', updated_at = 3900 WHERE id = 'approval';
            INSERT INTO sessions VALUES ('background', NULL, 'Background task', 'local', NULL, 'working', 3900);
            """)
        let background = TaskKey(provider: .workBuddy, providerSessionID: "background")
        let filePrompt = serialize(["timestamp": 3970, "type": "message", "role": "user", "sessionId": "approval"])
        let fileCall = tool("Read", "file-call", 4000, request: "file-request")
        let noApproval = [
            fileRecord("ask-matched", "info", 3986, call: "file-call", request: "file-request"),
            fileRecord("needs-approval", "info", 3969, call: "file-call", request: "file-request"),
            fileRecord("needs-approval", "info", 3987, call: "file-call", request: "different-request"),
            fileRecord("needs-approval", "info", 4010, call: "file-call", request: "another-request"),
            fileRecord("needs-approval", "info", 3990, call: "no-request-metadata", request: "unverified-request"),
            record("ask-matched", "info", 4020, call: "file-call", request: "command-request"),
            fileRecord("needs-approval", "info", 4020, call: "write-call", request: "write-request"),
        ]
        try lines([
            filePrompt, fileCall, tool("Read", "no-request-metadata", 4000), tool("Write", "write-call", 4000),
        ], to: transcript)
        try lines(noApproval, to: journal)
        try write("UPDATE sessions SET status = 'pending', updated_at = 4015 WHERE id = 'approval';")
        let initial = board()
        try await waitUntil("file approvals must match the request and must not precede the current turn") {
            initial.presentation.items.map(\.id) == [background]
                && initial.sourcePresentation(for: .workBuddy) == .tasks
        }
        // The field sample logged the permission event 14 ms before the Read call.
        let fileAsk = fileRecord("needs-approval", "info", 3986, call: "file-call", request: "file-request")
        let mismatched = [
            record("approved", "approved", 4040, call: "file-call", request: "file-request"),
            fileRecord("rejected", "rejected", 4040, call: "file-call", request: "different-request"),
        ]
        try lines([filePrompt, fileCall, bash("file-call", 4040, result: true)], to: transcript)
        try lines(noApproval + [fileAsk, fileAsk] + mismatched, to: journal)
        try await waitUntil("an approval logged before its matching Read must appear above a live background task") {
            initial.presentation.items.map(\.id) == [key, background]
                && initial.presentation.items.first?.state == .waitingApproval
                && initial.presentation.items.first?.requestID == "file-call"
        }
        let fileReopened = board()
        try await waitUntil("startup must recover a still-open file approval") {
            fileReopened.presentation.items.first?.state == .waitingApproval
                && fileReopened.presentation.items.first?.requestID == "file-call"
        }
        let mixedCall = bash("mixed-call", 4050)
        let mixedAsk = record("ask-matched", "info", 4060, call: "mixed-call", request: "mixed-request")
        let wrongFamily = fileRecord("approved", "approved", 4070, call: "mixed-call", request: "mixed-request")
        try lines([filePrompt, fileCall, mixedCall], to: transcript)
        try lines(noApproval + [fileAsk, mixedAsk, wrongFamily] + mismatched, to: journal)
        let mixed = board()
        try await waitUntil("the older of simultaneous file and command approvals must remain first") {
            mixed.presentation.items.first?.requestID == "file-call"
        }
        let fileAllowed = fileRecord("approved", "approved", 4080, call: "file-call", request: "file-request")
        try lines([fileAsk, mixedAsk, fileAllowed, "invalid audit data"], to: journal)
        try await waitUntil("a file approval decision must leave the confirmed command approval during partial sync") {
            mixed.presentation.items.first?.requestID == "mixed-call"
                && mixed.sourcePresentation(for: .workBuddy) == .partiallySynchronized
        }
        let mixedAllowed = record("approved", "approved", 4090, call: "mixed-call", request: "mixed-request")
        try lines([fileAsk, fileAllowed, mixedAsk, mixedAllowed, wrongFamily], to: journal)
        try await waitUntil("allowing the file read must clear its approval without waiting for the database") {
            [initial, fileReopened, mixed].allSatisfy { board in
                board.presentation.items.first(where: { $0.id == key })?.state == .running
            }
        }

        let newRead = tool("Read", "denied-file-call", 4100)
        let newAsk = fileRecord("needs-approval", "info", 4110, call: "denied-file-call", request: "denied-file-request")
        let rejected = fileRecord("rejected", "rejected", 4130, call: "denied-file-call", request: "denied-file-request")
        let completedRead = tool("Read", "file-call", 4095, result: "completed")
        try lines([filePrompt, fileCall, completedRead, newRead], to: transcript)
        try lines([fileAsk, fileAllowed, newAsk], to: journal)
        try await waitUntil("another file read must become a separate pending approval") {
            mixed.presentation.items.first?.requestID == "denied-file-call"
        }
        try lines([fileAsk, fileAllowed, newAsk, rejected], to: journal)
        try await waitUntil("a matching file rejection must clear the approval even before the tool result") {
            mixed.presentation.items.first(where: { $0.id == key })?.state == .running
        }
        try lines([
            filePrompt, fileCall, completedRead, newRead,
            tool("Read", "denied-file-call", 4140, result: "incomplete"),
            serialize(["timestamp": 4150, "type": "acp-terminal-state", "stopReason": "end_turn"]),
        ], to: transcript)
        try await waitUntil("a rejected file approval followed by turn end must clear the live request") {
            mixed.presentation.items.first(where: { $0.id == key })?.state.isTerminal == true
        }
        let afterFileEnd = board()
        try await waitUntil("startup must not replay the finished file approval") {
            afterFileEnd.presentation.items.map(\.id) == [background]
        }
    }

    private static func waitUntil(_ message: String, _ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(2))
        while !condition() && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        try expect(condition(), message)
    }

    private static func question(
        id: String, count: Int, turnID: String? = "turn-fixture", timestamp: String? = nil
    ) -> String {
        let item: [String: Any] = [
            "type": "AgentMessage", "id": id, "phase": "final_answer", "delivery": "async",
            "questions": Array(repeating: [String: Any](), count: count)
        ]
        var payload: [String: Any] = [
            "type": "item_completed", "session_id": "fixture-session", "item": item
        ]
        if let turnID { payload["turn_id"] = turnID }
        var record: [String: Any] = ["type": "event_msg", "payload": payload]
        if let timestamp { record["timestamp"] = timestamp }
        return serialize(record)
    }

    private static func response(body: String, role: String = "user") -> String {
        serialize(["type": "response_item", "payload": [
            "role": role, "content": [["type": "input_text", "text": body]]
        ]])
    }

    private static func turnEvent(_ type: String, id: String, timestamp: String) -> String {
        serialize(["type": "event_msg", "timestamp": timestamp, "payload": ["type": type, "turn_id": id]])
    }

    private static func standardCall(_ id: String) -> String {
        serialize(["type": "response_item", "timestamp": "2026-12-05T12:00:04Z", "payload": [
            "type": "function_call", "name": "request_user_input", "call_id": id, "arguments": #"{"questions":[{}]}"#
        ]])
    }

    private static func writeCatalog(
        _ home: URL, sessions: [String: String], archived: String? = nil, subagent: String? = nil,
        remote: String? = nil, missing: String? = nil, rolloutPaths: [String: String] = [:]
    ) throws {
        let codex = home.appendingPathComponent(".codex", isDirectory: true)
        let desktop = codex.appendingPathComponent("sqlite", isDirectory: true)
        try FileManager.default.createDirectory(at: desktop, withIntermediateDirectories: true)
        var desktopSQL = """
            CREATE TABLE local_thread_catalog (
                host_id TEXT, thread_id TEXT, display_title TEXT, source_kind TEXT,
                thread_source TEXT, missing_candidate INTEGER
            );
            """
        var runtimeSQL = """
            CREATE TABLE threads (
                id TEXT, source TEXT, thread_source TEXT, archived INTEGER, attached_thread_parent_id TEXT,
                rollout_path TEXT
            );
            """
        let ids = Set(sessions.keys).union([archived, subagent, remote, missing].compactMap { $0 })
        for id in ids {
            let host = id == remote ? "remote" : "local"
            let title = sessions[id] ?? id
            let threadSource = id == subagent ? "subagent" : "user"
            desktopSQL += "\nINSERT INTO local_thread_catalog VALUES ('\(host)', '\(id)', '\(title)', 'vscode', '\(threadSource)', \(id == missing ? 1 : 0));"
            let rolloutPath = rolloutPaths[id].map { "'\($0.replacingOccurrences(of: "'", with: "''"))'" } ?? "NULL"
            runtimeSQL += "\nINSERT INTO threads VALUES ('\(id)', 'vscode', '\(threadSource)', \(id == archived ? 1 : 0), NULL, \(rolloutPath));"
        }
        try createSQLiteDatabase(desktop.appendingPathComponent("codex.db"), sql: desktopSQL)
        try createSQLiteDatabase(codex.appendingPathComponent("state_5.sqlite"), sql: runtimeSQL)
    }

    private static func createSQLiteDatabase(_ url: URL, sql: String) throws {
        let database = try openFixtureDatabase(url)
        defer { sqlite3_close(database) }
        try writeFixtureDatabase(database, name: url.lastPathComponent, sql: sql)
    }

    private static func openFixtureDatabase(_ url: URL) throws -> OpaquePointer {
        var database: OpaquePointer?
        let result = sqlite3_open(url.path, &database)
        guard result == SQLITE_OK, let database else {
            if let database { sqlite3_close(database) }
            throw Failure("cannot open fixture \(url.lastPathComponent)")
        }
        return database
    }

    private static func writeFixtureDatabase(_ database: OpaquePointer, name: String, sql: String) throws {
        // The live BoardStore can hold a read lock while this fixture commits an update.
        guard sqlite3_busy_timeout(database, 500) == SQLITE_OK,
              sqlite3_exec(database, sql, nil, nil, nil) == SQLITE_OK else {
            throw Failure("cannot write fixture \(name): \(String(cString: sqlite3_errmsg(database)))")
        }
    }

    private static func replyBody(itemID: String, indices: [Int]) -> String {
        let replies = indices.map { index in
            ["questionItemId": #"["request_user_input_async","\#(itemID)",\#(index)]"#]
        }
        let json = String(data: try! JSONSerialization.data(withJSONObject: replies), encoding: .utf8)!
        return "<send_user_message_question_reply>\(json)</send_user_message_question_reply>"
    }

    private static func serialize(_ object: [String: Any]) -> String {
        String(data: try! JSONSerialization.data(withJSONObject: object), encoding: .utf8)!
    }

    private static func expect(_ condition: @autoclosure () -> Bool, _ message: String) throws {
        guard condition() else { throw Failure(message) }
    }
}

private extension AgentEvent.Kind {
    var isWaitingAnswer: Bool {
        if case .stateObserved(.waitingAnswer) = self { return true }
        return false
    }
}

private enum Failure: Error, CustomStringConvertible {
    case message(String)
    init(_ message: String) { self = .message(message) }
    var description: String { if case let .message(message) = self { return message }; return "test failure" }
}
