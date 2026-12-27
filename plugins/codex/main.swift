import AppKit

struct CodexThread: Decodable {
    let id: UUID
    let name: String?
    let cwd: String
    let updatedAt: Double
    let preview: String?
    let path: String?
    struct Status: Decodable {
        let type: String
        let activeFlags: [String]?
    }
    let status: Status?

    var url: URL { URL(string: "codex://threads/" + id.uuidString.lowercased())! }
    var project: String { (cwd as NSString).lastPathComponent }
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
    static func snapshots(using executable: URL, ids: [UUID], operation: String) throws -> [Snapshot] {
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
        guard try call(1, "initialize", ["clientInfo": ["name": "launcher", "version": "1.1.0"]]) != nil
        else { throw CocoaError(.fileReadUnknown) }
        try write(["method": "initialized"])
        var params: Object = ["currentAccountOnly": true, "archived": false,
                              "useStateDbOnly": true, "sortKey": "updated_at", "limit": 100]
        if !ids.isEmpty { params["includedThreadIds"] = ids.map { $0.uuidString.lowercased() } }
        guard let entries = try call(2, "thread/list", params)?["data"] as? [Object]
        else { throw CocoaError(.fileReadUnknown) }
        let threads = try JSONDecoder().decode([CodexThread].self, from: JSONSerialization.data(withJSONObject: entries))
        let detailed = operation == "preview"
        var result: [Snapshot] = []
        for (index, thread) in threads.enumerated() {
            var snapshot = Snapshot(thread, detailed: detailed, readEvents: operation != "send")
            if operation != "send" && (snapshot.state == "Unknown" || (detailed && snapshot.reply == nil)) {
                let request: Object = ["threadId": thread.id.uuidString.lowercased(),
                                       "limit": detailed ? 3 : 1, "sortDirection": "desc",
                                       "itemsView": detailed ? "summary" : "notLoaded"]
                if let turns = try call(index + 3, "thread/turns/list", request)?["data"] as? [Object] {
                    snapshot.merge(turns)
                }
            }
            result.append(snapshot)
        }
        return result
    }
}

struct Request: Decodable {
    let ids: [UUID]
    let message: String?
}

struct Snapshot: Encodable {
    let id: UUID
    let title: String
    let project: String
    let url: URL
    let updatedAt: Double
    var state = "Unknown"
    var reply: String?
    var revision: String?
    mutating func merge(_ turns: [[String: Any]]) {
        if state == "Unknown", let status = turns.first?["status"] as? String {
            switch status {
            case "completed": state = "Done"
            case "failed": state = "Failed"
            case "inProgress": state = "Running"
            // A detached server can mark an active desktop turn interrupted.
            default: break
            }
        }
        for turn in turns where reply == nil {
            guard let items = turn["items"] as? [[String: Any]] else { continue }
            for item in items.reversed() where item["type"] as? String == "agentMessage" {
                guard let text = item["text"] as? String, !text.isEmpty else { continue }
                reply = String(text.prefix(1200))
                revision = item["id"] as? String
                break
            }
        }
    }

    init(_ thread: CodexThread, detailed: Bool, readEvents: Bool) {
        id = thread.id
        title = thread.title
        project = thread.project
        url = thread.url
        updatedAt = thread.updatedAt
        if readEvents, let path = thread.path {
            readTail(path, detailed: detailed || Date().timeIntervalSince1970 - updatedAt < 180)
            if !detailed { reply = nil }
        }
        if thread.status?.type == "active" {
            state = thread.status?.activeFlags?.contains(where: {
                $0 == "waitingOnApproval" || $0 == "waitingOnUserInput"
            }) == true ? "Need input" : "Running"
        }
    }

    // A separate app-server can report notLoaded for a live desktop turn.
    // Read only the bounded tail of the account-scoped rollout, newest event first.
    private mutating func readTail(_ path: String, detailed: Bool) {
        guard let file = FileHandle(forReadingAtPath: path) else { return }
        defer { try? file.close() }
        guard let end = try? file.seekToEnd() else { return }
        let budget: UInt64 = detailed ? 2_097_152 : 65_536
        try? file.seek(toOffset: end - min(end, budget))
        guard let bytes = try? file.readToEnd() else { return }
        for line in bytes.split(separator: 10).reversed() {
            guard line.count < 512_000,
                  let event = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
                  event["type"] as? String == "event_msg",
                  let payload = event["payload"] as? [String: Any],
                  let type = payload["type"] as? String else { continue }
            if state == "Unknown" {
                switch type {
                case "task_started", "turn_started": state = "Running"
                case "turn_aborted": state = "Stopped"
                case "task_complete", "turn_complete": state = "Done"
                default: break
                }
            }
            if revision == nil {
                var text: String?
                if type == "task_complete" { text = payload["last_agent_message"] as? String }
                if type == "agent_message" { text = payload["message"] as? String }
                if type == "item_completed", let item = payload["item"] as? [String: Any],
                   item["type"] as? String == "AgentMessage",
                   let parts = item["content"] as? [[String: Any]] {
                    text = parts.compactMap { $0["text"] as? String }.joined(separator: " ")
                }
                if let text, !text.isEmpty {
                    revision = event["timestamp"] as? String
                    if detailed { reply = String(text.prefix(1200)) }
                }
            }
            if state != "Unknown" && revision != nil { break }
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
    let snapshots = try CodexThread.snapshots(using: cli, ids: request.ids, operation: operation)
    if operation == "send" {
        guard request.ids.count == 1, let thread = snapshots.first, thread.id == request.ids.first,
              let message = request.message, !message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { exit(3) }
        try queue(thread, using: cli, message: message)
    } else {
        try FileHandle.standardOutput.write(contentsOf: JSONEncoder().encode(snapshots))
    }
} catch {
    exit(1)
}
