import AppKit
import SQLite3

// Removing a local chat from a project leaves its execution directory intact.
// Read just the desktop's explicit opt-outs, never the conversation database.
private func projectlessThreads() -> Set<UUID> {
    let path = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex/.codex-global-state.sqlite")
    var db: OpaquePointer?
    defer { sqlite3_close(db) }
    guard sqlite3_open_v2(path.path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else { return [] }
    let query = "SELECT value FROM settings WHERE scope='global' AND key='projectless-thread-ids'"
    var statement: OpaquePointer?
    defer { sqlite3_finalize(statement) }
    guard sqlite3_prepare_v2(db, query, -1, &statement, nil) == SQLITE_OK,
          sqlite3_step(statement) == SQLITE_ROW, let json = sqlite3_column_text(statement, 0),
          let ids = try? JSONDecoder().decode([String].self, from: Data(String(cString: json).utf8)) else { return [] }
    return Set(ids.compactMap(UUID.init(uuidString:)))
}

struct CodexThread: Decodable {
    let id: UUID
    let name: String?
    let cwd: String
    let projectId: String?
    let updatedAt: Double
    let recencyAt: Double?
    let preview: String?
    let path: String?
    struct Status: Decodable {
        let type: String
        let activeFlags: [String]?
    }
    let status: Status?

    var url: URL { URL(string: "codex://threads/" + id.uuidString.lowercased())! }
    var project: String { (cwd as NSString).lastPathComponent }

    // updatedAt includes settings and other bookkeeping. recencyAt tracks the
    // conversation, but can predate the assistant's reply to a long-running turn.
    func activityTime() -> Double {
        let base = recencyAt ?? updatedAt
        guard updatedAt > base, let path, let file = FileHandle(forReadingAtPath: path) else { return base }
        defer { try? file.close() }
        guard let end = try? file.seekToEnd() else { return base }
        var lines = RecentLines(file: file, end: end, budget: 65_536)
        while let line = lines.next() {
            guard let event = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
                  event["type"] as? String == "event_msg",
                  let payload = event["payload"] as? [String: Any],
                  let type = payload["type"] as? String,
                  let stamp = event["timestamp"] as? String else { continue }
            let finished = (type == "task_complete" || type == "turn_complete") &&
                !(payload["last_agent_message"] as? String ?? "").isEmpty
            let item = payload["item"] as? [String: Any]
            guard finished || type == "user_message" || type == "agent_message" ||
                    (type == "item_completed" && item?["type"] as? String == "AgentMessage") else { continue }
            let date = try? Date(stamp, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true))
            return max(base, date?.timeIntervalSince1970 ?? base)
        }
        return base
    }
    var title: String {
        if let name, !name.isEmpty { return name }
        if let line = preview?.split(whereSeparator: { $0.isNewline }).first {
            return String(line.prefix(80))
        }
        return "Untitled · " + String(id.uuidString.prefix(8))
    }

    static func executable() -> URL? {
        let fm = FileManager.default
        guard let app = NSWorkspace.shared.urlForApplication(toOpen: URL(string: "codex://threads/")!) else { return nil }
        guard Bundle(url: app)?.bundleIdentifier == "com.openai.codex" else { return nil }
        let paths = [
            app.appendingPathComponent("Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex").path,
            app.appendingPathComponent("Contents/Resources/codex").path,
            "/opt/homebrew/bin/codex", "/usr/local/bin/codex"
        ]
        return paths.first(where: fm.isExecutableFile(atPath:)).map(URL.init(fileURLWithPath:))
    }

    // One short-lived server per batch, shared by the index and turn lookups.
    static func snapshots(using executable: URL, request: Request, operation: String) throws -> [Snapshot] {
        let ids = request.ids
        let process = Process()
        let input = Pipe(), output = Pipe()
        process.executableURL = executable
        process.arguments = ["app-server", "--listen", "stdio://"]
        process.currentDirectoryURL = FileManager.default.homeDirectoryForCurrentUser
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        try process.run()
        let timeout = DispatchWorkItem { if process.isRunning { process.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + 8, execute: timeout)
        defer {
            timeout.cancel()
            try? input.fileHandleForWriting.close()
            if process.isRunning { process.terminate() }
        }
        typealias Object = [String: Any]
        var buffer = Data()
        func write(_ object: Object) throws {
            var data = try JSONSerialization.data(withJSONObject: object)
            data.append(10)
            try input.fileHandleForWriting.write(contentsOf: data)
        }
        func call(_ id: Int, _ method: String, _ params: Object) throws -> Object? {
            try write(["id": id, "method": method, "params": params])
            while true {
                while let end = buffer.firstIndex(of: 10) {
                    let line = buffer[..<end]
                    buffer.removeSubrange(...end)
                    guard let response = try JSONSerialization.jsonObject(with: line) as? Object,
                          response["id"] as? Int == id else { continue }
                    return response["result"] as? Object
                }
                let chunk = output.fileHandleForReading.availableData
                guard !chunk.isEmpty else { throw CocoaError(.fileReadUnknown) }
                buffer.append(chunk)
            }
        }
        guard try call(1, "initialize", ["clientInfo": ["name": "launcher", "version": "1.6.0"],
                                         "capabilities": ["experimentalApi": true]]) != nil
        else { throw CocoaError(.fileReadUnknown) }
        try write(["method": "initialized"])
        let checkingArchives = operation == "archivedIDs"
        let detached = checkingArchives || operation == "send" ? Set<UUID>() : projectlessThreads()
        if checkingArchives && ids.isEmpty { return [] }
        var params: Object = ["currentAccountOnly": true, "archived": checkingArchives,
                              "useStateDbOnly": true, "sortKey": "recency_at", "limit": 100]
        if !ids.isEmpty { params["includedThreadIds"] = ids.map { $0.uuidString.lowercased() } }
        // Rank before truncating each project, including projects beyond page one.
        let indexOnly = operation == "projectIndex"
        var threads: [CodexThread] = []
        var groups: [String: [(CodexThread, Double)]] = [:]
        var cursors = Set<String>()
        var seen = Set<UUID>()
        repeat {
            var response = try call(2 + cursors.count, "thread/list", params)
            if response == nil && cursors.isEmpty {
                params["sortKey"] = "updated_at"
                response = try call(2, "thread/list", params)
            }
            guard let page = response,
                  let entries = page["data"] as? [Object] else { throw CocoaError(.fileReadUnknown) }
            let local = entries.filter { ($0["source"] as? String)?.lowercased() != "chatgpt" }
            let batch = try JSONDecoder().decode([CodexThread].self, from: JSONSerialization.data(withJSONObject: local))
            for thread in batch where seen.insert(thread.id).inserted {
                guard indexOnly else { threads.append(thread); continue }
                let project = detached.contains(thread.id) ? "" : (thread.projectId ?? thread.cwd)
                var top = groups[project] ?? []
                if top.count == 4 && thread.updatedAt < top[3].1 { continue }
                top.append((thread, thread.activityTime()))
                top.sort { $0.1 > $1.1 }
                if top.count > 4 { top.removeLast() }
                groups[project] = top
            }
            guard indexOnly || checkingArchives, let next = page["nextCursor"] as? String, !next.isEmpty,
                  cursors.insert(next).inserted else { break }
            params["cursor"] = next
        } while true
        let ranked = groups.values.flatMap { $0 }.sorted { $0.1 > $1.1 }
        if indexOnly { threads = ranked.map { $0.0 } }
        if checkingArchives {
            let requested = Set(ids)
            return threads.filter { requested.contains($0.id) }.map { Snapshot($0, detailed: false, readEvents: false) }
        }
        var names: [String: String] = [:]
        if threads.contains(where: { $0.projectId != nil }), operation != "send", operation != "history" {
            let projects = try call(103, "project/list", ["limit": 100])?["data"] as? [Object] ?? []
            for project in projects {
                if let id = project["id"] as? String, let name = project["name"] as? String, !name.isEmpty {
                    names[id] = name
                }
            }
        }
        if operation == "create" {
            // Resolve the source again in the active account. Never take a path from the query.
            var directory: ObjCBool = false
            guard ids.count == 1, !detached.contains(ids[0]),
                  let message = request.message, !message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            else { throw CocoaError(.fileNoSuchFile) }
            guard let source = threads.first(where: { $0.id == ids[0] }),
                  source.cwd == request.projectPath, source.projectId == request.projectId,
                  source.cwd.hasPrefix("/"), FileManager.default.fileExists(atPath: source.cwd, isDirectory: &directory),
                  directory.boolValue else { throw CocoaError(.fileNoSuchFile) }
            let root = source.cwd
            var start: Object = ["cwd": root]
            if let project = source.projectId { start["projectId"] = project }
            guard let raw = try call(104, "thread/start", start)?["thread"] as? Object else {
                throw CocoaError(.fileWriteUnknown)
            }
            let thread = try JSONDecoder().decode(CodexThread.self, from: JSONSerialization.data(withJSONObject: raw))
            guard thread.id != source.id, thread.cwd == root, thread.projectId == source.projectId else {
                throw CocoaError(.fileWriteUnknown)
            }
            let id = thread.id.uuidString.lowercased()
            // Materialize the empty thread. Adding input to this short-lived server
            // would start the turn here and interrupt it as soon as the plugin exits.
            let title = String(message.trimmingCharacters(in: .whitespacesAndNewlines).prefix(80))
            guard try call(105, "thread/name/set", ["threadId": id, "name": title]) != nil else {
                throw CocoaError(.fileWriteUnknown)
            }
            try input.fileHandleForWriting.close()
            process.waitUntilExit()
            var created = Snapshot(thread, detailed: false, readEvents: false)
            created.project = source.projectId.flatMap { names[$0] } ?? source.project
            created.title = title
            created.state = "Queued"
            return [created]
        }
        let history = operation == "history"
        let detailed = operation == "preview" || history
        var result: [Snapshot] = []
        for (index, thread) in threads.enumerated() {
            var snapshot = Snapshot(thread, detailed: detailed, readEvents: !indexOnly && operation != "send",
                                    activity: indexOnly ? ranked[index].1 : nil)
            if let id = thread.projectId, let name = names[id] { snapshot.project = name }
            if detached.contains(thread.id) {
                snapshot.project = ""
                snapshot.projectPath = nil
                snapshot.projectId = nil
            }
            if indexOnly { result.append(snapshot); continue }
            if operation != "send" && (history || snapshot.state == "Unknown" || ((detailed || snapshot.state == "Done") && snapshot.reply == nil)) {
                let request: Object = ["threadId": thread.id.uuidString.lowercased(),
                                       "limit": history ? 8 : (detailed ? 3 : 1), "sortDirection": "desc",
                                       "itemsView": "summary"]
                if let turns = try call(index + 3, "thread/turns/list", request)?["data"] as? [Object] {
                    if history { snapshot.collectMessages(turns) }
                    snapshot.merge(turns)
                }
            }
            if !detailed { snapshot.reply = nil }
            snapshot.latestMessage = detailed ? snapshot.latestMessage?.excerpt : nil
            result.append(snapshot)
        }
        if indexOnly || operation == "list" || operation == "preview" {
            result.sort { $0.updatedAt > $1.updatedAt }
        }
        return result
    }
}

struct Request: Decodable {
    let ids: [UUID]
    let message: String?
    var projectPath: String?
    var projectId: String?
}

struct Snapshot: Encodable {
    let id: UUID
    var title: String
    var project: String
    var projectPath: String?
    var projectId: String?
    let url: URL
    let updatedAt: Double
    var state = "Unknown"
    var reply: String?
    var endsInQuestion: Bool?
    var watchPath: String?
    private mutating func capture(_ text: String) {
        reply = String(text.prefix(1200))
        if state == "Done" {
            endsInQuestion = text.last(where: { !$0.isWhitespace }).map { $0 == "?" || $0 == "？" }
        }
    }
    struct Message: Encodable {
        let role: String
        let text: String
        var id: String? = nil
        var excerpt: Message { Message(role: role, text: String(text.prefix(1200)), id: id) }

        // Only visible messages. In particular, raw user response items can
        // contain injected context that is not a chat message.
        static func visible(_ event: [String: Any], _ payload: [String: Any]) -> Message? {
            let kind = payload["type"] as? String
            if event["type"] as? String == "response_item" {
                guard kind == "message", payload["role"] as? String == "assistant",
                      ["commentary", "final_answer"].contains(payload["phase"] as? String ?? ""),
                      let parts = payload["content"] as? [[String: Any]] else { return nil }
                let text = parts.compactMap { $0["type"] as? String == "output_text" ? $0["text"] as? String : nil }.joined()
                return text.isEmpty ? nil : Message(role: "assistant", text: text, id: payload["id"] as? String)
            }
            guard event["type"] as? String == "event_msg" else { return nil }
            if kind == "item_completed", let item = payload["item"] as? [String: Any],
               let type = item["type"] as? String, type == "AgentMessage" || type == "UserMessage",
               let parts = item["content"] as? [[String: Any]] {
                let text = parts.compactMap { $0["text"] as? String }.joined(separator: "\n")
                return text.isEmpty ? nil : Message(role: type == "UserMessage" ? "user" : "assistant",
                                                    text: text, id: item["id"] as? String)
            }
            if kind == "agent_message" || kind == "user_message", let text = payload["message"] as? String, !text.isEmpty {
                return Message(role: kind == "user_message" ? "user" : "assistant", text: text)
            }
            if kind == "task_complete" || kind == "turn_complete",
               let text = payload["last_agent_message"] as? String, !text.isEmpty {
                return Message(role: "assistant", text: text)
            }
            return nil
        }
    }
    var messages: [Message]?
    var latestMessage: Message?

    // Load visible text only. No tool calls, reasoning or developer context.
    mutating func collectMessages(_ turns: [[String: Any]]) {
        var rows: [Message] = []
        for turn in turns.reversed() {
            guard let items = turn["items"] as? [[String: Any]] else { continue }
            for item in items {
                let text: String
                let role: String
                switch item["type"] as? String {
                case "userMessage":
                    guard let parts = item["content"] as? [[String: Any]] else { continue }
                    text = parts.compactMap { $0["type"] as? String == "text" ? $0["text"] as? String : nil }
                        .joined(separator: "\n")
                    role = "user"
                case "agentMessage":
                    guard let body = item["text"] as? String else { continue }
                    text = body
                    role = "assistant"
                default: continue
                }
                if !text.isEmpty { rows.append(Message(role: role, text: text, id: item["id"] as? String)) }
            }
        }
        // The turn summary may trail the file. Never replay a previous
        // assistant reply after a newer user input, or truncate a longer item.
        if let latest = latestMessage {
            if let id = latest.id, let i = rows.lastIndex(where: { $0.id == id && $0.role == latest.role }) {
                if latest.text.hasPrefix(rows[i].text) { rows[i] = latest }
            } else if !rows.contains(where: { $0.role == latest.role && $0.text == latest.text }) {
                if let last = rows.last, last.role == latest.role, last.id == nil || latest.id == nil,
                   latest.text.hasPrefix(last.text) || last.text.hasPrefix(latest.text) {
                    if latest.text.count > last.text.count { rows[rows.count - 1] = latest }
                } else {
                    rows.append(latest)
                }
            }
        }
        messages = rows
    }

    var revision: String?
    mutating func merge(_ turns: [[String: Any]]) {
        if state == "Unknown", let status = turns.first?["status"] as? String {
            switch status {
            case "completed":
                state = "Done"
                if revision == nil { revision = turns.first?["id"] as? String }
            case "failed": state = "Failed"
            case "inProgress": state = "Running"
            // A detached server can mark an active desktop turn interrupted.
            default: break
            }
        }
        for (offset, turn) in turns.enumerated() where reply == nil {
            guard let items = turn["items"] as? [[String: Any]] else { continue }
            for item in items.reversed() where item["type"] as? String == "agentMessage" {
                guard let text = item["text"] as? String, !text.isEmpty else { continue }
                if offset == 0 { capture(text) }
                else { reply = "上一轮 · " + String(text.prefix(1200)) }
                if revision == nil { revision = item["id"] as? String }
                break
            }
        }
    }

    init(_ thread: CodexThread, detailed: Bool, readEvents: Bool, activity: Double? = nil) {
        id = thread.id
        title = thread.title
        project = thread.project
        projectPath = thread.cwd
        projectId = thread.projectId
        url = thread.url
        updatedAt = activity ?? (readEvents ? thread.activityTime() : thread.updatedAt)
        if readEvents, let path = thread.path {
            if FileManager.default.fileExists(atPath: path) { watchPath = path }
            readTail(path, detailed: detailed || Date().timeIntervalSince1970 - updatedAt < 180)
            if state == "Unknown" && !detailed && Date().timeIntervalSince1970 - updatedAt >= 180 {
                readTail(path, detailed: true)
            }
        }
        if thread.status?.type == "active" {
            let flags = thread.status?.activeFlags ?? []
            if flags.contains("waitingOnApproval") { state = "Need approval" }
            else if flags.contains("waitingOnUserInput") { state = "Need input" }
            else if state != "Need input" { state = "Running" }
        }
    }

    // A separate app-server can report notLoaded for a live desktop turn.
    // Read only the bounded tail of the account-scoped rollout, newest event first.
    private mutating func readTail(_ path: String, detailed: Bool) {
        guard let file = FileHandle(forReadingAtPath: path) else { return }
        defer { try? file.close() }
        guard let end = try? file.seekToEnd() else { return }
        let budget: UInt64 = detailed ? 4_194_304 : 65_536
        var lines = RecentLines(file: file, end: end, budget: budget)
        var questions = PendingQuestions()
        while let line = lines.next() {
            guard let event = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
                  let payload = event["payload"] as? [String: Any],
                  let type = payload["type"] as? String else { continue }
            let response = event["type"] as? String == "response_item"
            if response {
                if state == "Unknown" { questions.visit(payload) }
            } else {
                guard event["type"] as? String == "event_msg" else { continue }
                if state == "Done", ["task_started", "turn_started", "turn_aborted", "task_complete", "turn_complete"].contains(type) { break }
                if state == "Unknown" {
                    switch type {
                    case "task_started", "turn_started": state = "Running"
                    case "turn_aborted": state = "Stopped"
                    case "task_complete", "turn_complete": state = "Done"
                    default: break
                    }
                }
            }
            if latestMessage == nil || reply == nil, let message = Message.visible(event, payload) {
                if latestMessage == nil { latestMessage = message }
                if reply == nil, message.role == "assistant" {
                    if revision == nil { revision = event["timestamp"] as? String }
                    capture(message.text)
                }
            }
            if response { continue }
            // A prompt from an older turn must never leak into the next one.
            if state != "Unknown" {
                if state == "Done", reply == nil {
                    if revision == nil { revision = event["timestamp"] as? String }
                    continue
                }
                break
            }
        }
        if let question = questions.pending, state == "Running" || state == "Unknown" {
            state = "Need input"
            if detailed {
                reply = question
                latestMessage = Message(role: "assistant", text: question)
            }
        }
    }
}

// Queue through the desktop owner, including when a turn is already running.
// Never retry a successful enqueue if the separate wake request fails.
func queue(_ thread: Snapshot, using cli: URL, message: String) throws {
    let id = thread.id.uuidString.lowercased()
    let task = Process()
    task.executableURL = cli
    task.currentDirectoryURL = FileManager.default.homeDirectoryForCurrentUser
    task.arguments = ["queue", "--thread", id, "--message=" + message]
    task.standardInput = FileHandle.nullDevice
    task.standardOutput = FileHandle.nullDevice
    task.standardError = FileHandle.nullDevice
    try task.run()
    task.waitUntilExit()
    guard task.terminationStatus == 0 else { throw CocoaError(.executableRuntimeMismatch) }
    wakeDesktop(id)
}

func wakeDesktop(_ id: String) {
    let wake = Process()
    wake.executableURL = URL(fileURLWithPath: "/usr/bin/open")
    wake.arguments = ["-g", "codex://threads/wake/" + id]
    try? wake.run()
    if wake.isRunning { wake.waitUntilExit() }
}

guard let cli = CodexThread.executable() else { exit(2) }
do {
    let operation = CommandLine.arguments.dropFirst().first ?? "list"
    let request = operation == "list" ? Request(ids: [], message: nil)
        : try JSONDecoder().decode(Request.self, from: FileHandle.standardInput.readDataToEndOfFile())
    if operation == "history" && request.ids.count != 1 { exit(3) }
    if operation == "hiddenIDs" {
        // Only missing pins need the legacy catalog check. Keep archivedIDs archive-only.
        let excluded = ChatCatalog.legacyPins(request.ids)
        let remaining = request.ids.filter { !excluded.contains($0) }
        let archived = remaining.isEmpty ? [] : try CodexThread.snapshots(
            using: cli, request: Request(ids: remaining, message: nil), operation: "archivedIDs")
        try FileHandle.standardOutput.write(contentsOf: JSONEncoder().encode(excluded.union(archived.map(\.id))))
        exit(0)
    }
    let snapshots = try CodexThread.snapshots(using: cli, request: request, operation: operation)
    if operation == "send" || operation == "create" {
        guard request.ids.count == 1, let thread = snapshots.first,
              (operation == "send" ? thread.id == request.ids.first : thread.id != request.ids.first),
              let message = request.message, !message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { exit(3) }
        try queue(thread, using: cli, message: message)
    }
    if operation == "archivedIDs" {
        try FileHandle.standardOutput.write(contentsOf: JSONEncoder().encode(snapshots.map(\.id)))
    } else if operation != "send" {
        try FileHandle.standardOutput.write(contentsOf: JSONEncoder().encode(snapshots))
    }
} catch {
    exit(1)
}
