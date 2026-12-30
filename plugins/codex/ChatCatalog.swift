import Foundation
import SQLite3

enum ChatCatalog {
    // Older versions allowed pinning ChatGPT conversations. Check only the
    // supplied IDs so their slots can be freed without importing any chats.
    static func legacyPins(_ ids: [UUID], database: URL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".codex/sqlite/codex.db")) -> Set<UUID> {
        guard !ids.isEmpty else { return [] }
        var db: OpaquePointer?
        defer { sqlite3_close(db) }
        guard sqlite3_open_v2(database.path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else { return [] }
        let sql = "SELECT 1 FROM local_thread_catalog WHERE source_kind='chatgpt' AND thread_id=? COLLATE NOCASE LIMIT 1"
        var statement: OpaquePointer?
        defer { sqlite3_finalize(statement) }
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK, let statement else { return [] }
        return Set(ids.filter { id in
            id.uuidString.withCString { value in
                defer { sqlite3_reset(statement); sqlite3_clear_bindings(statement) }
                return sqlite3_bind_text(statement, 1, value, -1, nil) == SQLITE_OK && sqlite3_step(statement) == SQLITE_ROW
            }
        })
    }
}
