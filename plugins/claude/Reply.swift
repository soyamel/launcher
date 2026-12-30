import Foundation
import Darwin

// The host waits at most ten seconds for queue acceptance. Claude may take
// much longer to respond. Only acknowledge once the CLI accepted stdin.
enum Reply {
    enum Failure: String, Error {
        case busy = "会话已打开，请先退出原会话"
        case missing = "未找到 Claude Code"
        case login = "请在终端登录 Claude Code"
        case location = "原工作目录不可用"
        case unavailable = "无法确认会话状态"
        case failed = "Failed"
    }

    static var executable: URL? {
        #if SPARK_FIXTURES
        return root.deletingLastPathComponent().appendingPathComponent("mock-cli")
        #else
        let paths = [fm.homeDirectoryForCurrentUser.path + "/.local/bin/claude", "/opt/homebrew/bin/claude", "/usr/local/bin/claude"]
        return paths.first(where: fm.isExecutableFile(atPath:)).map { URL(fileURLWithPath: $0) }
        #endif
    }

    static func enqueue(_ request: Data) throws {
        let task = Process(), input = Pipe(), reply = Pipe()
        task.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
        task.arguments = ["worker"]
        task.standardInput = input
        task.standardOutput = reply
        task.standardError = FileHandle.nullDevice
        try task.run()
        try input.fileHandleForWriting.write(contentsOf: request)
        try input.fileHandleForWriting.close()
        guard try reply.fileHandleForReading.read(upToCount: 1) == Data([1]) else { throw Failure.failed }
    }

    // Do not persist prompts, responses or credentials in Spark's queue state.
    static func marker(_ log: Log) -> URL {
        #if SPARK_FIXTURES
        let folder = root.deletingLastPathComponent()
        #else
        let folder = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Launcher")
        #endif
        return folder.appendingPathComponent("ClaudeReplies").appendingPathComponent(log.id)
    }

    static func annotate(_ log: Log, row: inout Object) {
        let url = marker(log)
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { return }
        defer { close(fd) }
        if flock(fd, LOCK_SH | LOCK_NB) != 0 {
            row["state"] = "Running"
        } else if let date = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
                  date >= log.date, let status = try? String(contentsOf: url, encoding: .utf8),
                  let failure = Failure(rawValue: status) {
            row["state"] = failure.rawValue
            row["revision"] = "error-" + String(date.timeIntervalSince1970)
        }
    }

    static func directory(_ log: Log) throws -> URL {
        let file = try FileHandle(forReadingFrom: log.file)
        defer { try? file.close() }
        let end = try file.seekToEnd()
        for start in [end > 524288 ? end - 524288 : 0, 0] {
            try file.seek(toOffset: start)
            let data = try file.read(upToCount: 524288) ?? Data()
            for line in data.split(separator: 10).reversed() {
                guard let event = try? JSONSerialization.jsonObject(with: Data(line)) as? Object,
                      event["isSidechain"] as? Bool != true,
                      let path = event["cwd"] as? String, path.hasPrefix("/") else { continue }
                if let id = event["sessionId"] as? String, id != log.id { throw Failure.unavailable }
                let folder = URL(fileURLWithPath: path, isDirectory: true)
                guard try folder.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true else { throw Failure.location }
                return folder
            }
            if start == 0 { break }
        }
        throw Failure.location
    }

    static func inspect(_ cli: URL, _ args: [String]) throws -> Any {
        let task = Process(), output = Pipe()
        task.executableURL = cli
        task.arguments = args
        task.standardInput = FileHandle.nullDevice
        task.standardOutput = output
        task.standardError = FileHandle.nullDevice
        try task.run()
        let timeout = DispatchWorkItem { if task.isRunning { task.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + 3, execute: timeout)
        defer { timeout.cancel() }
        let data = output.fileHandleForReading.readDataToEndOfFile()
        task.waitUntilExit()
        return try JSONSerialization.jsonObject(with: data)
    }

    static func run(_ log: Log, message: String) throws {
        let url = marker(log)
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true,
                               attributes: [.posixPermissions: 0o700])
        let lock = open(url.path, O_RDWR | O_CREAT | O_NOFOLLOW | O_CLOEXEC | O_EXLOCK | O_NONBLOCK, 0o600)
        guard lock >= 0 else { throw Failure.busy }
        defer { close(lock) }
        func record(_ failure: Failure?) {
            ftruncate(lock, 0)
            if let failure {
                let data = Data(failure.rawValue.utf8)
                _ = data.withUnsafeBytes { pwrite(lock, $0.baseAddress, $0.count, 0) }
            }
        }
        do {
            guard let cli = executable else { throw Failure.missing }
            let cwd = try directory(log)
            guard let auth = try? inspect(cli, ["auth", "status", "--json"]) as? Object,
                  auth["loggedIn"] as? Bool == true else { throw Failure.login }
            guard let active = try? inspect(cli, ["agents", "--json"]) as? [Object] else { throw Failure.unavailable }
            guard !active.contains(where: { $0["sessionId"] as? String == log.id }) else { throw Failure.busy }
            guard try log.file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate == log.date else {
                throw Failure.unavailable
            }
            let task = Process(), input = Pipe()
            task.executableURL = cli
            task.currentDirectoryURL = cwd
            task.arguments = ["-p", "--resume", log.id, "--safe-mode", "--permission-mode", "dontAsk"]
            task.standardInput = input
            task.standardOutput = FileHandle.nullDevice
            task.standardError = FileHandle.nullDevice
            record(.failed)
            try task.run()
            let timeout = DispatchWorkItem { if task.isRunning { task.terminate() } }
            DispatchQueue.global().asyncAfter(deadline: .now() + 900, execute: timeout)
            defer { timeout.cancel() }
            try input.fileHandleForWriting.write(contentsOf: Data(message.utf8))
            try input.fileHandleForWriting.close()
            try FileHandle.standardOutput.write(contentsOf: Data([1]))
            try FileHandle.standardOutput.close()
            task.waitUntilExit()
            guard task.terminationStatus == 0 else { throw Failure.failed }
            record(nil)
        } catch {
            record(error as? Failure ?? .failed)
            throw error
        }
    }
}
