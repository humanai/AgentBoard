import Foundation
import SQLite3

struct CodexLocalSessionCatalog {
    struct Session {
        let title: String
        let rolloutPath: String?
    }

    func contains(_ sessionID: String, homeDirectory: URL) -> Bool {
        guard let id = UUID(uuidString: sessionID)?.uuidString.lowercased(),
              let sessions = read(homeDirectory: homeDirectory, matching: id) else { return false }
        return sessions[id] != nil
    }

    func sessions(homeDirectory: URL) -> [String: Session]? {
        read(homeDirectory: homeDirectory, matching: nil)
    }

    private func read(homeDirectory: URL, matching sessionID: String?) -> [String: Session]? {
        let codex = homeDirectory.appendingPathComponent(".codex", isDirectory: true)
        let desktopURL = codex.appendingPathComponent("sqlite/codex.db")
        let runtimeURL = codex.appendingPathComponent("state_5.sqlite")
        var database: OpaquePointer?
        let flags = SQLITE_OPEN_READONLY | SQLITE_OPEN_URI
        let result = sqlite3_open_v2(readOnlyURI(desktopURL), &database, flags, nil)
        defer { if let database { sqlite3_close(database) } }
        guard result == SQLITE_OK, let database, sqlite3_busy_timeout(database, 40) == SQLITE_OK,
              attachRuntime(runtimeURL, to: database) else { return nil }

        var sql = """
            SELECT c.thread_id, c.display_title, t.rollout_path
            FROM local_thread_catalog c
            JOIN runtime.threads t ON t.id = c.thread_id
            WHERE c.host_id = 'local' AND c.missing_candidate = 0
              AND c.source_kind = 'vscode' AND COALESCE(c.thread_source, 'user') = 'user'
              AND t.source = 'vscode' AND COALESCE(t.thread_source, 'user') = 'user'
              AND t.archived = 0 AND t.attached_thread_parent_id IS NULL
            """
        if sessionID != nil { sql += " AND c.thread_id = ?1" }
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(database, sql, -1, &statement, nil) == SQLITE_OK,
              let statement else { return nil }
        defer { sqlite3_finalize(statement) }
        if let sessionID, sqlite3_bind_text(statement, 1, sessionID, -1, Self.copyText) != SQLITE_OK {
            return nil
        }
        var sessions: [String: Session] = [:]
        var step = sqlite3_step(statement)
        while step == SQLITE_ROW {
            if let id = sqlite3_column_text(statement, 0),
               let uuid = UUID(uuidString: String(cString: id)),
               let title = sqlite3_column_text(statement, 1) {
                let path = sqlite3_column_text(statement, 2).map { String(cString: $0) }
                sessions[uuid.uuidString.lowercased()] = Session(title: String(cString: title), rolloutPath: path)
            }
            step = sqlite3_step(statement)
        }
        return step == SQLITE_DONE ? sessions : nil
    }

    private func attachRuntime(_ url: URL, to database: OpaquePointer) -> Bool {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(database, "ATTACH DATABASE ?1 AS runtime", -1, &statement, nil) == SQLITE_OK,
              let statement else { return false }
        defer { sqlite3_finalize(statement) }
        return sqlite3_bind_text(statement, 1, readOnlyURI(url), -1, Self.copyText) == SQLITE_OK
            && sqlite3_step(statement) == SQLITE_DONE
            && sqlite3_db_readonly(database, "runtime") == 1
    }

    private func readOnlyURI(_ url: URL) -> String {
        url.absoluteString + "?mode=ro"
    }

    private static let copyText = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
}
