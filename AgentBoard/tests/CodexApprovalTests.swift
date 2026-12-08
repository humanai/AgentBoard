import Foundation
import SQLite3

@main
@MainActor
private struct CodexApprovalTests {
    private static let key = TaskKey(provider: .codex, providerSessionID: "approval-session")
    private static func date(_ value: Double) -> Date { Date(timeIntervalSince1970: value) }

    static func main() async throws {
        try mergerCases()
        try toolCompletionCases()
        try unrelatedTurnCompletionCases()
        try await readerAndBoardCases()
        print("PASS Codex approval allow/reject, ordering, duplicates, parallel waits, terminal and unreadable recovery")
    }

    private static func toolCompletionCases() throws {
        let store = StateStore()
        let merger = Merger(store: store)
        merger.apply(event(.promptSubmitted, at: 20, turn: "tool-turn"))
        merger.apply(event(.permissionRequested, at: 21, turn: "tool-turn"))
        try expect(store.item(for: key)?.state == .waitingApproval,
                   "permission request must enter waitingApproval")

        var unrelatedTool = event(.toolExecutionFinished, at: 22, turn: "tool-turn")
        unrelatedTool.toolName = "Read"
        merger.apply(unrelatedTool)
        try expect(store.item(for: key)?.state == .waitingApproval,
                   "completion of an unrelated tool must not clear the approval")

        let matchingTool = event(.toolExecutionFinished, at: 23, turn: "tool-turn")
        merger.apply(matchingTool)
        try expect(store.item(for: key)?.state == .running,
                   "completion of the uniquely matching tool must clear the approval")

        merger.apply(event(.permissionRequested, at: 24, turn: "tool-turn"))
        merger.apply(event(.permissionRequested, at: 24.1, turn: "tool-turn"))
        merger.apply(event(.toolExecutionFinished, at: 25, turn: "tool-turn"))
        try expect(store.item(for: key)?.state == .waitingApproval,
                   "same-name requests without call IDs must remain pending when ambiguous")

        merger.apply(event(.turnEnded, at: 26, turn: "tool-turn"))
        merger.apply(event(.toolExecutionFinished, at: 27, turn: "tool-turn"))
        try expect(store.item(for: key)?.state == .completed,
                   "late tool completion must not revive a completed turn")

        merger.apply(event(.promptSubmitted, at: 28, turn: "next-turn"))
        merger.apply(event(.permissionRequested, at: 29, turn: "next-turn"))
        let oldTurnCompletion = event(.toolExecutionFinished, at: 30, turn: "tool-turn")
        merger.apply(oldTurnCompletion)
        try expect(store.item(for: key)?.state == .waitingApproval,
                   "prior-turn tool completion must not clear a new turn's approval")
        merger.apply(event(.toolExecutionFinished, at: 31, turn: "next-turn"))
        try expect(store.item(for: key)?.state == .running,
                   "current-turn tool completion must clear its unique approval")

        merger.apply(event(.promptSubmitted, at: 32, turn: "out-of-order-turn"))
        merger.apply(event(.toolExecutionFinished, at: 33, turn: "out-of-order-turn"))
        merger.apply(event(.permissionRequested, at: 34, turn: "out-of-order-turn"))
        try expect(store.item(for: key)?.state == .waitingApproval,
                   "an earlier same-name completion must not be paired with a later approval")
        merger.apply(event(.turnEnded, at: 35, turn: "out-of-order-turn"))
        try expect(store.item(for: key)?.state == .completed,
                   "Stop must clear a late-arriving approval when no safe tool pairing exists")
    }

    private static func unrelatedTurnCompletionCases() throws {
        let store = StateStore()
        let merger = Merger(store: store)
        let activeTurn = "active"
        let unrelatedTurn = "unrelated"
        merger.apply(event(.promptSubmitted, at: 1, turn: activeTurn))
        let running = store.item(for: key)
        merger.apply(event(.toolExecutionFinished, at: 2, turn: unrelatedTurn))
        try expect(running?.state == .running && store.item(for: key) == running,
                   "an off-turn tool completion must leave the running turn unchanged")

        merger.apply(event(.permissionRequested, at: 3, turn: activeTurn))
        let waiting = store.item(for: key)
        merger.apply(event(.toolExecutionFinished, at: 4, turn: unrelatedTurn))
        try expect(waiting?.state == .waitingApproval && store.item(for: key) == waiting,
                   "an off-turn tool completion must leave a matching-name approval pending")
        merger.apply(event(.toolExecutionFinished, at: 5, turn: activeTurn))
        try expect(store.item(for: key)?.state == .running,
                   "a same-turn tool completion must still resolve its unique approval")

        merger.apply(event(.turnEnded, at: 6, turn: activeTurn))
        let completed = store.item(for: key)
        merger.apply(event(.toolExecutionFinished, at: 7, turn: "unseen-after-stop"))
        try expect(completed?.state == .completed && store.item(for: key) == completed,
                   "an off-turn tool completion must leave the completed turn unchanged")
        if let completed { merger.dismissTerminalItem(completed) }
        merger.apply(event(.toolExecutionFinished, at: 8, turn: unrelatedTurn))
        try expect(store.item(for: key) == nil, "an off-turn completion must not republish a dismissed turn")

        merger.apply(event(.promptSubmitted, at: 9, turn: unrelatedTurn))
        merger.apply(event(.permissionRequested, at: 10, turn: unrelatedTurn))
        try expect(store.item(for: key)?.state == .waitingApproval,
                   "an earlier completion must not retire an unobserved turn or clear its later approval")
    }

    private static func event(_ kind: AgentEvent.Kind, at time: Double, turn: String = "turn-1") -> AgentEvent {
        AgentEvent(key: key, kind: kind, observedAt: date(time), turnID: turn, toolName: "Bash")
    }

    private static func decision(_ id: String, at time: Double, turn: String = "turn-1") -> CodexApprovalDecision {
        CodexApprovalDecision(key: key, turnID: turn, executionID: id, decidedAt: date(time))
    }

    private static func expect(_ condition: @autoclosure () -> Bool, _ text: String) throws {
        if !condition() { throw Failure(text: text) }
    }

    private static func mergerCases() throws {
        let store = StateStore()
        let merger = Merger(store: store)
        try expect(merger.codexApprovalTargets.isEmpty, "empty board must not query history")
        merger.apply(event(.promptSubmitted, at: 1))
        merger.apply(event(.permissionRequested, at: 2))
        merger.reconcileCodexApprovals([decision("old", at: 1.5)], ignoring: [])
        try expect(store.item(for: key)?.state == .waitingApproval, "old decision must not consume a new request")
        merger.reconcileCodexApprovals([decision("a", at: 3)], ignoring: [])
        try expect(store.item(for: key)?.state == .running, "handled approval must restore running")
        merger.apply(event(.permissionRequested, at: 4))
        merger.reconcileCodexApprovals([decision("a", at: 3)], ignoring: [])
        try expect(store.item(for: key)?.state == .waitingApproval, "replayed decision must not clear next approval")
        merger.apply(event(.permissionRequested, at: 5))
        merger.reconcileCodexApprovals([decision("b", at: 4.5), decision("b", at: 4.5)], ignoring: [])
        try expect(store.item(for: key)?.state == .waitingApproval, "parallel newer approval survives older and duplicate decision")
        merger.reconcileCodexApprovals([decision("c", at: 6, turn: "other-turn")], ignoring: [])
        try expect(store.item(for: key)?.state == .waitingApproval, "foreign turn must not resolve")
        merger.reconcileCodexApprovals([decision("c", at: 6)], ignoring: [key])
        try expect(store.item(for: key)?.state == .waitingApproval, "refresh race skips changed sessions")
        merger.reconcileCodexApprovals([decision("c", at: 6)], ignoring: [])
        try expect(store.item(for: key)?.state == .running, "second parallel decision restores running")
        merger.apply(event(.permissionRequested, at: 7))
        merger.apply(event(.permissionRequested, at: 7.01))
        merger.reconcileCodexApprovals([decision("d", at: 8)], ignoring: [])
        try expect(store.item(for: key)?.state == .waitingApproval, "unidentified duplicate hook is conservatively retained")
        merger.apply(event(.turnEnded, at: 9))
        merger.reconcileCodexApprovals([decision("e", at: 10)], ignoring: [])
        try expect(store.item(for: key)?.state == .completed && merger.codexApprovalTargets.isEmpty,
                   "late decision cannot revive a completed turn")
        merger.apply(event(.promptSubmitted, at: 11, turn: "turn-2"))
        merger.apply(event(.permissionRequested, at: 12, turn: "turn-2"))
        merger.reconcileCodexApprovals([decision("late", at: 13)], ignoring: [])
        try expect(store.item(for: key)?.state == .waitingApproval, "prior-turn decision cannot clear current wait")
        var question = event(.stateObserved(.waitingAnswer), at: 13, turn: "turn-2")
        question.requestID = "question-1"
        merger.apply(question)
        merger.reconcileCodexApprovals([decision("new", at: 14, turn: "turn-2")], ignoring: [])
        try expect(store.item(for: key)?.state == .waitingAnswer, "independent pending answer survives approval resolution")
        merger.apply(event(.codexInterrupted, at: 15, turn: "turn-2"))
        let cancelled = store.item(for: key)
        try expect(cancelled?.state == .cancelled && cancelled?.endedWithoutOutcome == false,
                   "Interrupt must clear the pending answer and report the known cancellation")
        merger.reconcileCodexApprovals([decision("after-cancel", at: 16, turn: "turn-2")], ignoring: [])
        try expect(store.item(for: key) == cancelled, "late decision cannot revive cancelled turn")

        merger.apply(event(.promptSubmitted, at: 17, turn: "turn-3"))
        merger.apply(event(.permissionRequested, at: 18, turn: "turn-3"))
        var polledQuestion = event(.stateObserved(.waitingAnswer), at: 19, turn: "turn-3")
        polledQuestion.origin = .startupSnapshot
        polledQuestion.sourceTimestamp = date(19)
        polledQuestion.requestID = "polled-question"
        let answers = [key.providerSessionID: [polledQuestion]]
        _ = merger.reconcileCodexAnswers(answers, visibleSessions: [key.providerSessionID],
                                        canRemoveMissing: true, ignoring: [])
        merger.apply(event(.codexInterrupted, at: 20, turn: "turn-3"))
        let cancelledWithRequests = store.item(for: key)
        try expect(cancelledWithRequests?.state == .cancelled && merger.codexApprovalTargets.isEmpty,
                   "Interrupt must clear both polled answers and outstanding approvals")
        merger.reconcileCodexApprovals([decision("after-cancel-2", at: 21, turn: "turn-3")], ignoring: [])
        merger.apply(event(.toolExecutionFinished, at: 22, turn: "turn-3"))
        _ = merger.reconcileCodexAnswers(answers, visibleSessions: [key.providerSessionID],
                                        canRemoveMissing: true, ignoring: [])
        try expect(store.item(for: key) == cancelledWithRequests,
                   "late decisions, tool completions and stale answer snapshots must preserve cancellation")

        merger.apply(event(.promptSubmitted, at: 23, turn: "turn-4"))
        merger.apply(event(.permissionRequested, at: 24, turn: "turn-4"))
        merger.reconcileCodexApprovals([decision("old-turn", at: 25, turn: "turn-3")], ignoring: [])
        try expect(store.item(for: key)?.state == .waitingApproval,
                   "cancelled-turn decisions cannot resolve the next turn's approval")
        merger.reconcileCodexApprovals([decision("current-turn", at: 26, turn: "turn-4")], ignoring: [])
        try expect(store.item(for: key)?.state == .running, "the next turn's own decision must resume it")
    }

    private static func readerAndBoardCases() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("codex-approval-\(UUID().uuidString)")
        let directory = root.appendingPathComponent(".codex")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let target = CodexApprovalTarget(key: key, turnID: "turn-1", requestedAt: date(2))
        let reader = CodexApprovalLogReader()
        try expect(reader.decisions(for: [], homeDirectory: root)?.isEmpty == true, "no targets requires no database")
        try expect(reader.decisions(for: [target], homeDirectory: root) == nil, "missing database is unreadable")
        var database: OpaquePointer?
        try expect(sqlite3_open(directory.appendingPathComponent("logs_2.sqlite").path, &database) == SQLITE_OK,
                   "fixture database opens")
        guard let database else { throw Failure(text: "fixture database missing") }
        defer { sqlite3_close(database) }
        try sql(database, "CREATE TABLE logs(id INTEGER PRIMARY KEY, ts INTEGER, ts_nanos INTEGER, target TEXT, thread_id TEXT, feedback_log_body TEXT)")
        try add(database, id: 1, time: 1, execution: "exec-old", decision: "approved")
        try add(database, id: 2, time: 3, execution: "exec-allowed", decision: "approved")
        try add(database, id: 3, time: 4, execution: "exec-foreign", decision: "approved", session: "other-session")
        try add(database, id: 4, time: 5, execution: "exec-unknown", decision: "unknown")
        try add(database, id: 5, time: 6, execution: "exec-foreign-turn", decision: "approved", turn: "other-turn")
        let decisions = reader.decisions(for: [target], homeDirectory: root)
        try expect(decisions?.map(\.executionID) == ["exec-allowed"], "only exact session and turn with known decision is accepted")

        let board = BoardStore(startupSnapshotHomeDirectory: root,
            codexAnswerRefreshInterval: .milliseconds(20), workBuddyRefreshInterval: .seconds(60),
            isWorkBuddyRunning: { false })
        board.receive(event(.promptSubmitted, at: 1))
        board.receive(event(.permissionRequested, at: 2))
        try await wait(board, state: .running)
        board.receive(event(.permissionRequested, at: 7))
        try await wait(board, state: .waitingApproval)
        try sql(database, "ALTER TABLE logs RENAME TO unavailable_logs")
        try await Task.sleep(for: .milliseconds(100))
        try expect(board.presentation.items.first?.state == .waitingApproval, "unreadable source preserves pending")
        try sql(database, "ALTER TABLE unavailable_logs RENAME TO logs")
        try add(database, id: 6, time: 8, execution: "exec-rejected", decision: "denied")
        try await wait(board, state: .running)
        board.receive(event(.turnEnded, at: 9))
        try await wait(board, state: .completed)
        try await Task.sleep(for: .milliseconds(60))
        try expect(board.presentation.items.first?.state == .completed, "normal refresh cannot revive terminal board row")
    }

    private static func wait(_ board: BoardStore, state: TaskState) async throws {
        for _ in 0..<100 {
            if board.presentation.items.first?.state == state { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        throw Failure(text: "BoardStore did not reach \(state)")
    }

    private static func add(_ database: OpaquePointer, id: Int, time: Int, execution: String, decision: String,
                            session: String = "approval-session", turn: String = "turn-1") throws {
        let body = "Submission op=ExecApproval { id: \"\(execution)\", turn_id: Some(\"\(turn)\"), decision: \(decision) }"
        try sql(database, "INSERT INTO logs VALUES(\(id), \(time), 1000, 'codex_core::session::handlers', '\(session)', '\(body)')")
    }

    private static func sql(_ database: OpaquePointer, _ sql: String) throws {
        try expect(sqlite3_exec(database, sql, nil, nil, nil) == SQLITE_OK, "fixture statement failed")
    }

    private struct Failure: Error { let text: String }
}
