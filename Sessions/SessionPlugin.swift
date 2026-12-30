import Foundation

// Optional session providers live outside the app. Only enabled plugins run, on demand.
struct SessionPlugin {
    struct Manifest: Decodable {
        let name: String
        let version: String
        let command: String
        let shortcut: String?
        let emptyHint: String?
        let capabilities: [String]?
        let aliases: [String]?
    }
    struct Message: Decodable, Equatable {
        let role: String
        let text: String
    }
    struct Session: Decodable {
        // Older providers may identify a hosted conversation by state or link alone.
        var isChatGPT: Bool { state?.lowercased() == "chatgpt" || SessionLink.isChatGPT(url) }
        let title: String
        let project: String
        let projectPath: String?
        let projectId: String?
        let url: URL
        let updatedAt: Double
        let id: String?
        let reply: String?
        let revision: String?
        let state: String?
        let endsInQuestion: Bool?
        let watchPath: String?
        let messages: [Message]?
        let latestMessage: Message?
    }

    static let directory = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("Launcher/Plugins", isDirectory: true)
    let folder: URL
    let manifest: Manifest
    var preference: String { "plugin.enabled." + folder.lastPathComponent }
    var enabled: Bool { UserDefaults.standard.bool(forKey: preference) }

    init(folder: URL) throws {
        let info = folder.appendingPathComponent("manifest.json")
        let program = folder.appendingPathComponent("run")
        guard folder.pathExtension == "launcherplugin",
              try folder.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink == false,
              try program.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true,
              FileManager.default.isExecutableFile(atPath: program.path) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        manifest = try JSONDecoder().decode(Manifest.self, from: Data(contentsOf: info))
        guard ["ss", "messages"].contains(manifest.command), !manifest.name.isEmpty else { throw CocoaError(.fileReadUnsupportedScheme) }
        self.folder = folder
    }

    static func installed() -> [SessionPlugin] {
        let folders = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil,
                                                                  options: .skipsHiddenFiles)
        return (folders ?? []).compactMap { try? SessionPlugin(folder: $0) }
            .sorted { $0.manifest.name < $1.manifest.name }
    }

    func install() throws {
        let fm = FileManager.default
        try fm.createDirectory(at: Self.directory, withIntermediateDirectories: true)
        let destination = Self.directory.appendingPathComponent(folder.lastPathComponent)
        let staging = Self.directory.appendingPathComponent("." + UUID().uuidString)
        defer { try? fm.removeItem(at: staging) }
        try fm.copyItem(at: folder, to: staging)
        try fm.moveItem(at: staging, to: destination)
        UserDefaults.standard.removeObject(forKey: preference)
    }

    var key: String { folder.lastPathComponent }
    func supports(_ feature: String) -> Bool { manifest.capabilities?.contains(feature) == true }

    private func sessions(_ data: Data) throws -> [Session] {
        try JSONDecoder().decode([Session].self, from: data).filter { !$0.isChatGPT }
    }

    func load(projectIndex: Bool = false) throws -> [Session] {
        try sessions(invoke(projectIndex ? "projectIndex" : nil))
    }

    // A missing row could simply be outside the provider's recent list.
    func hidden(_ requested: Set<SessionID>, missingPins: Bool = false) -> Set<SessionID> {
        let operation = missingPins && supports("hiddenIDs") ? "hiddenIDs" : "archivedIDs"
        guard supports(operation) else { return [] }
        let keys = requested.filter { $0.provider == key }
        guard !keys.isEmpty, let data = try? invoke(operation, ids: keys.map(\.id)),
              let ids = try? JSONDecoder().decode(Set<String>.self, from: data) else { return [] }
        return keys.filter { ids.contains($0.id) }
    }

    func preview(ids: [String]) throws -> [Session] {
        guard supports("preview"), !ids.isEmpty else { return [] }
        return try sessions(invoke("preview", ids: ids))
    }

    func history(id: String) throws -> Session? {
        guard supports("history") else { return nil }
        let rows = try sessions(invoke("history", ids: [id]))
        return rows.first { $0.id == id }
    }

    func send(id: String, message: String) throws {
        guard supports("send"), enabled else { throw CocoaError(.featureUnsupported) }
        _ = try invoke("send", ids: [id], message: message)
    }

    func create(from source: Session, message: String) throws -> Session {
        guard supports("create"), !source.isChatGPT, let id = source.id, source.projectPath != nil else { throw CocoaError(.featureUnsupported) }
        let data = try invoke("create", ids: [id], message: message, source: source)
        let rows = try sessions(data)
        guard rows.count == 1, let row = rows.first, let created = row.id, !created.isEmpty, created != id,
              row.projectPath == source.projectPath, row.projectId == source.projectId else { throw CocoaError(.fileReadCorruptFile) }
        return row
    }

    func invoke(_ operation: String?, ids: [String] = [], message: String? = nil, source: Session? = nil) throws -> Data {
        guard enabled else { throw CocoaError(.featureUnsupported) }
        let task = Process()
        let output = Pipe()
        task.executableURL = folder.appendingPathComponent("run")
        task.currentDirectoryURL = folder
        let input = Pipe()
        if let operation {
            task.arguments = [operation]
            task.standardInput = input
        } else {
            task.standardInput = FileHandle.nullDevice
        }
        task.standardOutput = output
        task.standardError = FileHandle.nullDevice
        try task.run()
        let timeout = DispatchWorkItem { if task.isRunning { task.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + 10, execute: timeout)
        defer { timeout.cancel() }
        if operation != nil {
            struct Request: Encodable { let ids: [String]; let message: String?; let projectPath: String?; let projectId: String? }
            let writer = input.fileHandleForWriting
            defer { try? writer.close() }
            let request = Request(ids: ids, message: message, projectPath: source?.projectPath, projectId: source?.projectId)
            try writer.write(contentsOf: JSONEncoder().encode(request))
        }
        let data = try output.fileHandleForReading.readToEnd() ?? Data()
        task.waitUntilExit()
        guard task.terminationStatus == 0 else { throw CocoaError(.fileReadUnknown) }
        return data
    }
}
