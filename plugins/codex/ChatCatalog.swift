import Foundation
import SQLite3

// The desktop maintains a catalog of visible ChatGPT chats separately from
// the local app-server index. Only use metadata, never credentials or bodies.
enum ChatCatalog {
    struct Project: Decodable {
        struct Link: Decodable {
            let accountId, userId, projectId: String
            var host: String { "chatgpt:\(accountId):\(userId)" }
        }
        let name: String
        let rootPaths: [String]
        let chatGptBacking: Link?
    }

    private static func read(_ path: URL, _ sql: String, row: (OpaquePointer) -> Void) {
        var db: OpaquePointer?
        defer { sqlite3_close(db) }
        guard sqlite3_open_v2(path.path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else { return }
        var statement: OpaquePointer?
        defer { sqlite3_finalize(statement) }
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK, let statement else { return }
        while sqlite3_step(statement) == SQLITE_ROW { row(statement) }
    }

    static func rows(ids: [UUID], index: Bool,
                     home: URL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex")) -> [Snapshot] {
        var projects: [String: Project] = [:]
        var owners = Set<String>()
        read(home.appendingPathComponent(".codex-global-state.sqlite"), """
            SELECT key, value FROM settings WHERE (scope='global' OR scope LIKE 'electron-owner-atoms:%')
            AND key IN ('local-projects','settings-workspace-owner-v1')
            """) { stmt in
            guard let key = sqlite3_column_text(stmt, 0), let value = sqlite3_column_text(stmt, 1),
                  let dict = try? JSONSerialization.jsonObject(with: Data(String(cString: value).utf8)) as? [String: Any] else { return }
            if String(cString: key) == "local-projects" {
                for item in dict.values {
                    guard let data = try? JSONSerialization.data(withJSONObject: item, options: .fragmentsAllowed),
                          let project = try? JSONDecoder().decode(Project.self, from: data),
                          let link = project.chatGptBacking else { continue }
                    projects[link.host + "/" + link.projectId] = project
                }
            } else {
                for key in dict.keys {
                    if let parts = try? JSONDecoder().decode([String].self, from: Data(key.utf8)),
                       parts.count == 3, parts[2] == "local" {
                        owners.insert("chatgpt:" + parts[0] + ":" + parts[1])
                    }
                }
            }
        }
        guard owners.count == 1, let owner = owners.first else { return [] }
        let wanted = Set(ids)
        var result: [Snapshot] = []
        var counts: [String: Int] = [:]
        read(home.appendingPathComponent("sqlite/codex.db"), """
            SELECT host_id, thread_id, display_title, source_recency_at, project_id
            FROM local_thread_catalog
            WHERE source_kind='chatgpt' AND missing_candidate=0 AND source_recency_at>0
              AND host_id=(SELECT min(host_id) FROM local_thread_catalog_hosts
                           WHERE host_kind='chatgpt' HAVING count(*)=1)
            ORDER BY source_recency_at DESC, thread_id
            """) { stmt in
            func field(_ i: Int32) -> String {
                sqlite3_column_text(stmt, i).map { String(cString: $0) } ?? ""
            }
            guard field(0) == owner, let id = UUID(uuidString: field(1)),
                  wanted.isEmpty || wanted.contains(id) else { return }
            let project = projects[owner + "/" + field(4)]
            let path = project?.rootPaths.first
            if index {
                let group = path ?? ""
                guard counts[group, default: 0] < 4 else { return }
                counts[group, default: 0] += 1
            } else if wanted.isEmpty && result.count >= 100 { return }
            result.append(Snapshot(chat: id, title: field(2), project: project?.name,
                                   path: path, time: sqlite3_column_double(stmt, 3)))
        }
        return result
    }
}
