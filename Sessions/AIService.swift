import Foundation
import Darwin

enum AIProvider: String, Codable, CaseIterable {
    case gemini, codex, claude

    var title: String {
        switch self {
        case .gemini: return "Gemini API"
        case .codex: return "Codex CLI"
        case .claude: return "Claude Code CLI"
        }
    }
}

struct CLIOptions: Codable, Equatable {
    var path = ""
    var model = ""
}

struct AIService: Codable, Equatable {
    var provider: AIProvider = .gemini
    var codex = CLIOptions()
    var claude = CLIOptions()

    var command: AICommand? {
        switch provider {
        case .gemini: return nil
        case .codex: return AICommand(provider: provider, options: codex)
        case .claude: return AICommand(provider: provider, options: claude)
        }
    }
}

struct AIError: LocalizedError {
    let errorDescription: String?
    let needsLogin: Bool
    init(_ message: String, needsLogin: Bool = false) {
        errorDescription = message
        self.needsLogin = needsLogin
    }
}

enum AIResponse {
    static func content(data: Data, status: Int) throws -> String {
        switch status {
        case 200..<300: break
        case 401, 403: throw AIError("请检查 AI 页的 API Key 和模型权限。")
        case 429: throw AIError("AI 请求受限，请稍后重试或检查配额。")
        default: throw AIError("生成失败（HTTP \(status)），请检查 AI 页的模型和 API Key。")
        }
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let choice = (root["choices"] as? [[String: Any]])?.first,
              let message = choice["message"] as? [String: Any],
              let text = message["content"] as? String,
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { throw AIError("AI 没有返回内容，请重试。") }
        return text
    }
}

struct AICommand: Equatable {
    let provider: AIProvider
    let options: CLIOptions

    var loginCommand: String {
        provider == .codex ? "codex login" : "claude auth login"
    }

    // CLI diagnostics can include prompts or account details. Only show fixed messages.
    private func failure(output: Data, diagnostics: Data) -> AIError {
        let markers = ["not logged in", "please run /login", "please run codex login",
                       "login required", "login expired", "login reached its time limit",
                       "authentication required", "sign in again", "token_expired"]
        for data in [output, diagnostics] {
            let message = String(decoding: data.suffix(8192), as: UTF8.self).lowercased()
            if markers.contains(where: { message.contains($0) }) {
                return AIError("请在 Terminal 运行 \(loginCommand)，登录后重试。", needsLogin: true)
            }
        }
        return AIError("\(provider.title) 失败，请在 Terminal 检查登录、模型和 CLI 版本。")
    }

    // Finder launches with a minimal PATH. Never look in the working directory.
    private var directories: [String] {
        [FileManager.default.homeDirectoryForCurrentUser.path + "/.local/bin",
         "/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin"]
    }

    var executable: URL? {
        let fm = FileManager.default
        let path = (options.path as NSString).expandingTildeInPath
        var candidates = directories.map { $0 + "/" + provider.rawValue }
        if provider == .codex {
            for app in ["/Applications/ChatGPT.app", "/Applications/Codex.app"] {
                candidates.append(app + "/Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex")
                candidates.append(app + "/Contents/Resources/codex")
            }
        }
        // An explicit path pins the company-approved binary. Do not substitute another install.
        for file in path.isEmpty ? candidates : [path] {
            var directory: ObjCBool = false
            if file.hasPrefix("/"), fm.fileExists(atPath: file, isDirectory: &directory),
               !directory.boolValue, fm.isExecutableFile(atPath: file) {
                return URL(fileURLWithPath: file)
            }
        }
        return nil
    }

    var arguments: [String] {
        let model = options.model.isEmpty ? [] : ["--model", options.model]
        switch provider {
        case .codex:
            return ["exec", "--skip-git-repo-check", "--ephemeral", "--sandbox", "read-only",
                    "--color", "never", "-c", "web_search=\"disabled\"", "-c", "features.shell_tool=false",
                    "-c", "features.apps=false", "-c", "features.multi_agent=false",
                    "-c", "features.memories=false"] + model + ["-"]
        case .claude:
            return ["-p", "--output-format", "text", "--no-session-persistence", "--safe-mode",
                    "--tools", "", "--permission-mode", "dontAsk"] + model
        case .gemini: preconditionFailure("Gemini uses HTTP")
        }
    }

    func run(system: String, prompt: String, timeout: TimeInterval = 120) async throws -> String {
        try Task.checkCancellation()
        guard let executable else { throw AIError("找不到 \(provider.title)，请在 cfg → AI 检查路径。") }
        let fm = FileManager.default
        let folder = fm.temporaryDirectory.appendingPathComponent("Spark-AI-" + UUID().uuidString)
        try fm.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: folder) }
        let process = Process(), input = Pipe(), output = Pipe(), errors = Pipe()
        process.executableURL = executable
        process.arguments = arguments
        process.currentDirectoryURL = folder
        var environment = ProcessInfo.processInfo.environment
        environment["PATH"] = ([executable.deletingLastPathComponent().path] + directories + [environment["PATH"] ?? "/usr/bin"]).joined(separator: ":")
        process.environment = environment
        process.standardInput = input
        process.standardOutput = output
        process.standardError = errors

        // Pump both pipes without blocking the UI, even if the CLI exits before reading stdin.
        let writer = input.fileHandleForWriting, reader = output.fileHandleForReading
        let w = writer.fileDescriptor, r = reader.fileDescriptor, e = errors.fileHandleForReading.fileDescriptor
        guard fcntl(w, F_SETNOSIGPIPE, 1) != -1, fcntl(w, F_SETFL, O_NONBLOCK) != -1,
              fcntl(e, F_SETFL, O_NONBLOCK) != -1,
              fcntl(r, F_SETFL, O_NONBLOCK) != -1 else { throw AIError("无法连接 \(provider.title)。") }
        let data = Data("""
        \(system)
        这是一次独立的文本请求。仅根据以下输入作答，不要调用工具、访问文件或执行命令。
        <input>
        \(prompt)
        </input>
        """.utf8)
        let deadline = ProcessInfo.processInfo.systemUptime + timeout
        do { try process.run() }
        catch { throw AIError("无法启动 \(provider.title)，请检查可执行文件。") }
        defer {
            if process.isRunning {
                let pid = process.processIdentifier
                if getpgid(pid) == pid { kill(-pid, SIGKILL) } else { process.interrupt() }
            }
        }
        var sent = 0, result = Data(), diagnostics = Data(), buffer = [UInt8](repeating: 0, count: 32768)
        var inputClosed = false
        let failed = AIError("无法与 \(provider.title) 通信。")
        while true {
            try Task.checkCancellation()
            guard ProcessInfo.processInfo.systemUptime < deadline else { throw AIError("\(provider.title) 请求超时。") }
            let finished = !process.isRunning
            if !finished && !inputClosed {
                let count = data.withUnsafeBytes { write(w, $0.baseAddress! + sent, $0.count - sent) }
                if count > 0 {
                    sent += count
                    inputClosed = sent == data.count
                } else if count < 0 && errno == EPIPE {
                    // A CLI can report expired credentials before it reads the request.
                    inputClosed = true
                } else if count < 0 && errno != EAGAIN && errno != EINTR { throw failed }
                if inputClosed { try writer.close() }
            }
            let errorCount = read(e, &buffer, buffer.count)
            if errorCount > 0 {
                diagnostics.append(contentsOf: buffer.prefix(errorCount))
                if diagnostics.count > 8192 { diagnostics.removeFirst(diagnostics.count - 8192) }
            }
            let count = read(r, &buffer, buffer.count)
            if count > 0 {
                result.append(contentsOf: buffer.prefix(count))
                guard result.count <= 4 * 1024 * 1024 else { throw AIError("CLI 回答超过 4 MB。") }
                continue
            }
            if count < 0 && errno == EINTR { continue }
            if count < 0 && errno != EAGAIN { throw failed }
            if errorCount > 0 { continue }
            if finished { break }
            try await Task.sleep(nanoseconds: 15_000_000)
        }
        guard process.terminationStatus == 0, sent == data.count else {
            throw failure(output: result, diagnostics: diagnostics)
        }
        let answer = String(decoding: result, as: UTF8.self).trimmingCharacters(in: .newlines)
        guard !answer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw AIError("\(provider.title) 没有返回内容。")
        }
        return answer
    }
}
