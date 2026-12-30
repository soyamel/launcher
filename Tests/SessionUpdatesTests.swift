@main
struct SessionUpdatesTests {
    @MainActor static func main() async throws {
        let directory = URL(fileURLWithPath: CommandLine.arguments[1])
        let log = directory.appendingPathComponent("session.jsonl")
        let id = UUID()
        let thread = CodexThread(id: id, name: "test", cwd: "/tmp", projectId: nil, updatedAt: 1,
                                 recencyAt: 1, preview: nil, path: log.path, status: nil)
        func snapshot() -> Snapshot { Snapshot(thread, detailed: true, readEvents: true) }
        typealias Object = [String: Any]
        var sequence = 0
        try Data().write(to: log)
        func append(_ payload: Object, response: Bool = false) throws {
            sequence += 1
            let event: Object = ["type": response ? "response_item" : "event_msg",
                                 "timestamp": String(sequence), "payload": payload]
            let output = try FileHandle(forWritingTo: log)
            defer { try? output.close() }
            try output.seekToEnd()
            try output.write(contentsOf: JSONSerialization.data(withJSONObject: event) + Data([10]))
        }
        try append(["type":"task_started"])
        try append(["type":"item_completed", "item":["type":"AgentMessage", "id":"a", "content":[["text":"progress"]]]])
        let initial = snapshot()
        try append(["type":"item_completed", "item":["type":"UserMessage", "id":"b", "content":[["text":"more"]]]])
        try append(["type":"message", "role":"user", "content":[["text":"injected"]]], response:true)
        var input = snapshot()
        precondition(input.state == "Running" && input.revision == initial.revision && input.reply == initial.reply)
        precondition(input.latestMessage?.role == "user" && input.latestMessage?.text == "more")
        let assistant: Object = ["type":"agentMessage", "id":"a", "text":"progress"]
        let user: Object = ["type":"userMessage", "id":"b", "content":[["type":"text","text":"more"]]]
        input.collectMessages([["items":[assistant]]])
        precondition(input.messages?.map(\.text) == ["progress", "more"])
        input.collectMessages([["items":[assistant, user]]])
        precondition(input.messages?.map(\.text) == ["progress", "more"])
        let partial: Object = ["type":"agentMessage", "id":"c", "text":"hel"]
        for text in ["hel", "hello"] {
            try append(["type":"message", "role":"assistant", "id":"c", "phase":"commentary",
                        "content":[["type":"output_text", "text":text]]], response:true)
            var step = snapshot()
            step.collectMessages([["items":[assistant, user, partial]]])
            precondition(step.state == "Running" && step.messages?.map(\.text) == ["progress", "more", text])
        }
        try append(["type":"task_complete", "last_agent_message":"ready?"])
        precondition(snapshot().state == "Done" && snapshot().endsInQuestion == true)
        print("PASS: follow-up, stale summary, growing reply, completion")

        // Use a real executable provider and a real file notification. All
        // versions below share one state, revision and activity timestamp.
        let folder = directory.appendingPathComponent(UUID().uuidString + ".launcherplugin")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        let manifest: Object = ["name":"test","command":"ss","version":"1","capabilities":["history","liveStatus","preview","projectIndex","hiddenIDs"]]
        try JSONSerialization.data(withJSONObject: manifest).write(to: folder.appendingPathComponent("manifest.json"))
        let script = """
        #!/bin/sh
        cat >/dev/null
        if [ "$1" = hiddenIDs ]; then cat hidden.json; exit; fi
        cat history.json
        if [ ! -f follow ]; then exit; fi
        touch reading
        sleep 0.15
        """
        let run = folder.appendingPathComponent("run")
        try script.write(to: run, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: run.path)
        let plugin = try SessionPlugin(folder: folder)
        UserDefaults.standard.register(defaults:[plugin.preference:true])
        let key = SessionID(provider: plugin.key, id: id.uuidString)
        let data = folder.appendingPathComponent("history.json")

        // A legacy provider mixes hosted chats with local threads in the same project.
        let cloud = UUID()
        let hosted = SessionID(provider: plugin.key, id: cloud.uuidString)
        func entry(_ id: UUID, _ url: String, _ state: String) -> Object {
            ["id": id.uuidString, "url": url, "state": state, "title": "ChatGPT",
             "project": "test", "projectPath": "/tmp", "updatedAt": 1]
        }
        let mixed = [
            entry(cloud, "https://chatgpt.com/c/\(cloud)", "ChatGPT"),
            entry(UUID(), "https://www.chatgpt.com/c/example", "Done"),
            entry(UUID(), "https://chat.openai.com/c/example", "Done"),
            entry(UUID(), "chatgpt://conversation/example", "Done"),
            entry(UUID(), "https://example.com", "ChatGPT"),
            entry(id, thread.url.absoluteString, "Done")
        ]
        try JSONSerialization.data(withJSONObject: mixed).write(to: data)
        let list = try plugin.load()
        let index = try plugin.load(projectIndex: true)
        let preview = try plugin.preview(ids: [key.id, hosted.id])
        for rows in [list, index, preview] {
            precondition(rows.count == 1 && rows.first?.id == key.id)
        }
        let history = try plugin.history(id: hosted.id)
        precondition(history == nil)

        // The migration can identify old pins with just an ID and source, even
        // when the catalog has no titles or other conversation metadata.
        let database = directory.appendingPathComponent("catalog.db")
        precondition(ChatCatalog.legacyPins([cloud], database: database).isEmpty)
        var db: OpaquePointer?
        precondition(sqlite3_open(database.path, &db) == SQLITE_OK)
        let sql = """
        CREATE TABLE local_thread_catalog(thread_id TEXT, source_kind TEXT);
        INSERT INTO local_thread_catalog VALUES ('\(cloud.uuidString.lowercased())','chatgpt'),
            ('\(id)','vscode'), ('\(UUID())','chatgpt');
        """
        precondition(sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK)
        sqlite3_close(db)
        let excluded = ChatCatalog.legacyPins([id, cloud, UUID()], database: database)
        precondition(excluded == [cloud])
        try JSONEncoder().encode(excluded).write(to: folder.appendingPathComponent("hidden.json"))
        precondition(plugin.hidden([key, hosted], missingPins: true) == [hosted])
        print("PASS: local-only list, project index, preview, history and legacy pins")

        try Data().write(to: folder.appendingPathComponent("follow"))
        func publish(_ body: String) throws {
            input.messages = [.init(role:"assistant", text:body)]
            try JSONEncoder().encode([input]).write(to: data, options: .atomic)
        }
        try publish("one")
        let row = try JSONDecoder().decode([SessionPlugin.Session].self, from: Data(contentsOf: data))[0]
        let stream = SessionHistory()
        var seen = [String]()
        stream.follow(key, row:row, provider:plugin) { messages in
            if let text = messages.last?.text { seen.append(text) }
        }
        func waitUntil(_ condition: () -> Bool) async throws {
            for _ in 0..<150 {
                if condition() { return }
                try await Task.sleep(nanoseconds: 10_000_000)
            }
            fatalError("Timed out. Received: \(seen)")
        }
        try await waitUntil { FileManager.default.fileExists(atPath:folder.appendingPathComponent("reading").path) }
        try publish("one two")
        try append(["type":"token_count"])
        try append(["type":"token_count"])
        try await waitUntil { seen.last == "one two" }
        precondition(seen == ["one","one two"])
        try publish("one two three")
        try append(["type":"token_count"])
        try await waitUntil { seen.last == "one two three" }
        // The server can advance without a file event.
        try publish("fallback")
        for _ in 0..<250 {
            if seen.last == "fallback" { break }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        precondition(seen.last == "fallback")
        stream.stop()
        try append(["type":"token_count"])
        try await Task.sleep(nanoseconds: 650_000_000)
        precondition(seen.count == 4)
        print("PASS: writes during load, coalescing, unchanged metadata, fallback, stop")
    }
}
