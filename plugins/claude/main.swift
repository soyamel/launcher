import Foundation

typealias Object = [String: Any]
let fm = FileManager.default
let root = (ProcessInfo.processInfo.environment["CLAUDE_CONFIG_DIR"].map { URL(fileURLWithPath: $0) }
    ?? fm.homeDirectoryForCurrentUser.appendingPathComponent(".claude")).appendingPathComponent("projects")
let operation = CommandLine.arguments.dropFirst().first ?? "list"
guard ["list", "preview", "history", "send", "worker"].contains(operation) else { exit(2) }
let detailed = operation != "list"
var requested = Set<String>()
if detailed {
    struct Request: Decodable { let ids: [String]; let message: String? }
    let data = FileHandle.standardInput.readDataToEndOfFile()
    guard let request = try? JSONDecoder().decode(Request.self, from: data) else { exit(2) }
    requested = Set(request.ids)
    if operation == "send" || operation == "worker" {
        guard request.ids.count == 1, UUID(uuidString: request.ids[0]) != nil,
              let text = request.message, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              text.utf8.count <= 262144 else { exit(2) }
        do {
            if operation == "send" { try Reply.enqueue(data) }
            else {
                guard let log = try logs().first else { exit(2) }
                try Reply.run(log, message: text)
            }
            exit(0)
        } catch { exit(1) }
    }
}

struct Log {
    let file: URL
    let id: String
    let date: Date
}

// Only direct children are interactive logs. Never recurse into subagent or tool data.
func logs() throws -> [Log] {
    guard fm.fileExists(atPath: root.path) else { return [] }
    var files = [String: Log]()
    let folders = try fm.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey], options: .skipsHiddenFiles)
    for folder in folders {
        guard let type = try? folder.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
              type.isDirectory == true, type.isSymbolicLink == false,
              let entries = try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey, .contentModificationDateKey], options: .skipsHiddenFiles) else { continue }
        for file in entries where file.pathExtension == "jsonl" {
            let id = file.deletingPathExtension().lastPathComponent
            guard UUID(uuidString: id) != nil, !detailed || requested.contains(id),
                  let info = try? file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .contentModificationDateKey]),
                  info.isRegularFile == true, info.isSymbolicLink == false, let date = info.contentModificationDate,
                  files[id].map({ $0.date < date }) ?? true else { continue }
            files[id] = Log(file: file, id: id, date: date)
        }
    }
    return files.values.sorted { $0.date == $1.date ? $0.id < $1.id : $0.date > $1.date }
}

func visibleText(_ content: Any?) -> String {
    if let text = content as? String { return text }
    return (content as? [Object] ?? []).compactMap { block in
        block["type"] as? String == "text" ? block["text"] as? String : nil
    }.joined(separator: "\n")
}

func snapshot(_ log: Log) throws -> Object? {
    let file = try FileHandle(forReadingFrom: log.file)
    defer { try? file.close() }
    let end = try file.seekToEnd()
    let budget: UInt64 = operation == "history" ? 8_388_608 : (detailed ? 1_048_576 : 131_072)
    // Bound both I/O and IPC. Read the opening prompt separately for long sessions.
    var chunks = [Data]()
    if end > budget {
        try file.seek(toOffset: 0)
        chunks.append(try file.read(upToCount: 32_768) ?? Data())
    }
    try file.seek(toOffset: end > budget ? end - budget : 0)
    chunks.append(try file.read(upToCount: Int(budget)) ?? Data())
    var title = "", custom = "", reply = "", revision = "", state = "Unknown"
    var messages = [[String: String]]()
    var latest: [String: String]?
    for (part, data) in chunks.enumerated() {
        for line in data.split(separator: 10) {
            guard let row = try? JSONSerialization.jsonObject(with: Data(line)) as? Object,
                  row["isSidechain"] as? Bool != true, row["isMeta"] as? Bool != true,
                  row["isCompactSummary"] as? Bool != true, let kind = row["type"] as? String else { continue }
            if kind == "custom-title", let name = row["customTitle"] as? String { custom = name; continue }
            guard kind == "user" || kind == "assistant", let message = row["message"] as? Object,
                  message["role"] as? String == kind else { continue }
            let text = visibleText(message["content"]).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty, !["<local-command-", "<command-name>", "<system-reminder>", "<task-notification>"].contains(where: { text.hasPrefix($0) }) else { continue }
            if title.isEmpty && kind == "user" { title = text }
            guard part == chunks.count - 1 else { continue }
            let item = ["role":kind, "text":String(text.prefix(16000))]
            latest = item
            if detailed { messages.append(item) }
            state = "Unknown"
            if kind == "assistant" {
                reply = String(text.prefix(1600))
                revision = row["uuid"] as? String ?? message["id"] as? String ?? ""
                if row["isApiErrorMessage"] as? Bool == true { state = "Failed" }
                else if message["stop_reason"] as? String == "end_turn" { state = "Done" }
            }
        }
    }
    guard latest != nil || !title.isEmpty else { return nil }
    let name = custom.isEmpty ? title : custom
    var row: Object = [
        "id": log.id, "title": name.isEmpty ? "Claude · " + String(log.id.prefix(8)) : String(name.prefix(100)).components(separatedBy: .newlines).joined(separator: " "),
        "project": "", "url": "spark-reader://claude/" + log.id, "watchPath": log.file.path,
        "updatedAt": log.date.timeIntervalSince1970, "state": state,
        "endsInQuestion": reply.hasSuffix("?") || reply.hasSuffix("？")
    ]
    if !revision.isEmpty { row["revision"] = revision }
    Reply.annotate(log, row: &row)
    if detailed {
        row["reply"] = reply
        row["latestMessage"] = latest
        var remaining = operation == "history" ? 120000 : 16000
        let recent = messages.reversed().prefix { item in
            guard remaining > 0 else { return false }
            remaining -= item["text"]?.count ?? 0
            return true
        }
        row["messages"] = Array(recent.reversed())
    }
    return row
}

var rows = [Object]()
for log in try logs().prefix(detailed ? 100 : 150) {
    if let snapshot = try? snapshot(log) { rows.append(snapshot) }
    if rows.count >= 100 { break }
}
FileHandle.standardOutput.write(try JSONSerialization.data(withJSONObject: rows))
