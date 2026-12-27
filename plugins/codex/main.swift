import AppKit

struct CodexThread: Decodable {
    let id: UUID
    let name: String?
    let cwd: String
    let updatedAt: Double
    let preview: String?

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

    // Use the local Codex protocol. List only the current account. Opening a conversation is handled by its URL.
    static func recent(using executable: URL) async throws -> [CodexThread] {
        struct Page: Decodable { let data: [CodexThread]? }
        struct Response: Decodable { let id: Int?; let result: Page? }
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
        func send(_ json: String) throws {
            try input.fileHandleForWriting.write(contentsOf: Data((json + "\n").utf8))
        }
        try send(#"{"id":1,"method":"initialize","params":{"clientInfo":{"name":"launcher","version":"1.1.0"}}}"#)
        let decoder = JSONDecoder()
        for try await line in output.fileHandleForReading.bytes.lines {
            let response = try decoder.decode(Response.self, from: Data(line.utf8))
            guard let id = response.id else { continue }
            guard let result = response.result else { break }
            if id == 1 {
                try send(#"{"method":"initialized"}"#)
                try send(#"{"id":2,"method":"thread/list","params":{"currentAccountOnly":true,"archived":false,"useStateDbOnly":true,"sortKey":"updated_at","limit":100}}"#)
            } else if id == 2, let threads = result.data {
                return threads
            }
        }
        throw CocoaError(.fileReadUnknown)
    }
}

struct Session: Encodable {
    let title: String
    let project: String
    let url: URL
    let updatedAt: Double
}

guard let cli = CodexThread.executable() else { exit(2) }
do {
    let threads = try await CodexThread.recent(using: cli)
    let sessions = threads.map {
        Session(title: $0.title, project: $0.project, url: $0.url, updatedAt: $0.updatedAt)
    }
    try FileHandle.standardOutput.write(contentsOf: JSONEncoder().encode(sessions))
} catch {
    exit(1)
}
