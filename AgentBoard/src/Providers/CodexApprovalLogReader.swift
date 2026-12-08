import Foundation
import SQLite3

struct CodexApprovalLogReader {
    private let databaseName = "logs_2.sqlite"

    // Reads decisions only for approvals already observed by this running board.
    // nil means the source could not be read, so callers must preserve the display state.
    func decisions(for targets: [CodexApprovalTarget], homeDirectory: URL) -> [CodexApprovalDecision]? {
        guard !targets.isEmpty else { return [] }
        let databaseURL = homeDirectory.appendingPathComponent(".codex", isDirectory: true)
            .appendingPathComponent(databaseName)
        var database: OpaquePointer?
        guard sqlite3_open_v2(databaseURL.path, &database, SQLITE_OPEN_READONLY, nil) == SQLITE_OK,
              let database, sqlite3_busy_timeout(database, 40) == SQLITE_OK else {
            if let database { sqlite3_close(database) }
            return nil
        }
        defer { sqlite3_close(database) }

        let sql = """
            SELECT ts, ts_nanos, substr(feedback_log_body, 1, 8193)
            FROM logs
            WHERE target = 'codex_core::session::handlers'
              AND thread_id = ? AND ts >= ?
              AND feedback_log_body LIKE '%op=ExecApproval%'
            ORDER BY ts, ts_nanos, id
            LIMIT 513
            """
        var result: [CodexApprovalDecision] = []
        for target in targets {
            var statement: OpaquePointer?
            guard sqlite3_prepare_v2(database, sql, -1, &statement, nil) == SQLITE_OK,
                  let statement else { return nil }
            defer { sqlite3_finalize(statement) }
            bind(target.key.providerSessionID, to: 1, in: statement)
            sqlite3_bind_int64(statement, 2, Int64(target.requestedAt.timeIntervalSince1970.rounded(.down)))
            var step = sqlite3_step(statement)
            var count = 0
            while step == SQLITE_ROW {
                count += 1
                guard count <= 512, sqlite3_column_bytes(statement, 2) <= 8192 else { return nil }
                guard sqlite3_column_type(statement, 0) == SQLITE_INTEGER,
                      sqlite3_column_type(statement, 1) == SQLITE_INTEGER,
                      let rawBody = sqlite3_column_text(statement, 2) else { return nil }
                let body = String(cString: rawBody)
                guard let decision = Self.parseDecision(body), decision.turnID == target.turnID else {
                    step = sqlite3_step(statement)
                    continue
                }
                let rawSeconds = sqlite3_column_int64(statement, 0)
                let rawNanos = sqlite3_column_int64(statement, 1)
                guard rawSeconds >= 0, (0..<1_000_000_000).contains(rawNanos) else { return nil }
                let seconds = Double(rawSeconds)
                let nanos = Double(rawNanos) / 1_000_000_000
                result.append(CodexApprovalDecision(
                    key: target.key, turnID: decision.turnID, executionID: decision.executionID,
                    decidedAt: Date(timeIntervalSince1970: seconds + nanos)
                ))
                step = sqlite3_step(statement)
            }
            guard step == SQLITE_DONE else { return nil }
        }
        return result
    }

    private func bind(_ value: String, to index: Int32, in statement: OpaquePointer) {
        _ = value.withCString { pointer in
            sqlite3_bind_text(statement, index, pointer, -1, Self.sqliteTransient)
        }
    }

    private static let sqliteTransient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
    private static let decisionPattern = try! NSRegularExpression(pattern:
        #"op=ExecApproval \{ id: "(exec-[A-Za-z0-9-]{1,128})", turn_id: Some\("([A-Za-z0-9-]{1,128})"\), decision: (approved|denied) \}"#)

    private static func parseDecision(_ body: String) -> (turnID: String, executionID: String)? {
        guard let match = decisionPattern.firstMatch(in: body, range: NSRange(body.startIndex..., in: body)),
              let executionRange = Range(match.range(at: 1), in: body),
              let turnRange = Range(match.range(at: 2), in: body) else { return nil }
        return (String(body[turnRange]), String(body[executionRange]))
    }
}
