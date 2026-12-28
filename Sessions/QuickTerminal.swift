import AppKit

struct TerminalCommand {
    let command: String

    init?(_ query: String) {
        let text = query.drop(while: { $0 == " " || $0 == "\t" })
        guard text.hasPrefix("t:") else { return nil }
        command = String(text.dropFirst(2).drop(while: { $0 == " " || $0 == "\t" }))
    }

    var runnable: Bool {
        !command.isEmpty && !command.unicodeScalars.contains { CharacterSet.newlines.contains($0) || $0.value == 0 }
    }
}

// One non-interactive login shell per explicit submission. Keep the output
// in memory independently of the process, so a finished shell can be released.
final class QuickTerminal: NSView {
    private let status = NSTextField(labelWithString: "")
    private let output = NSTextView()
    private let scroll = NSScrollView()
    private var task: Process?
    private var reader: FileHandle?
    private var timer: Timer?
    private var tail = Data()
    private var truncated = false
    private var stopping = false
    private let limit = 96 * 1024

    init(command: TerminalCommand, panel: NSPanel) {
        precondition(command.runnable)
        super.init(frame: panel.contentView!.bounds)
        autoresizingMask = [.width, .height]
        wantsLayer = true
        layer?.backgroundColor = SparkTheme.colors.background.cgColor
        let title = NSTextField(labelWithString: "$ " + command.command)
        title.font = .monospacedSystemFont(ofSize: 16, weight: .medium)
        title.lineBreakMode = .byTruncatingTail
        title.frame = NSRect(x: 18, y: bounds.height-44, width: bounds.width-36, height: 23)
        title.textColor = SparkTheme.colors.text
        status.frame = NSRect(x: 18, y: 10, width: bounds.width-36, height: 20)
        status.textColor = .systemOrange
        status.stringValue = "zsh  ·  ~  ·  运行中    Esc 停止"
        scroll.frame = NSRect(x: 14, y: 38, width: bounds.width-28, height: bounds.height-94)
        scroll.hasVerticalScroller = true
        output.frame = scroll.contentView.bounds
        output.isEditable = false
        output.isRichText = false
        output.isVerticallyResizable = true
        output.autoresizingMask = .width
        output.textContainer?.widthTracksTextView = true
        output.textContainerInset = NSSize(width: 10, height: 10)
        output.font = .monospacedSystemFont(ofSize: 14, weight: .regular)
        output.textColor = SparkTheme.colors.text
        output.backgroundColor = SparkTheme.colors.inset
        scroll.documentView = output
        for view in [title, scroll, status] as [NSView] { addSubview(view) }
        panel.contentView?.addSubview(self)
        focus()
        run(command.command)
    }

    required init?(coder: NSCoder) { fatalError() }
    func focus() { window?.makeFirstResponder(output) }

    private func run(_ command: String) {
        let process = Process(), pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: "/bin/zsh")
        process.arguments = ["-lc", command]
        process.currentDirectoryURL = FileManager.default.homeDirectoryForCurrentUser
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = pipe
        process.standardError = pipe
        let fd = pipe.fileHandleForReading.fileDescriptor
        guard fcntl(fd, F_SETFL, O_NONBLOCK) != -1 else {
            status.stringValue = "无法读取输出    Esc 关闭"
            return
        }
        do { try process.run() } catch {
            status.stringValue = "启动失败    Esc 关闭"
            output.string = error.localizedDescription
            return
        }
        reader = pipe.fileHandleForReading
        task = process
        timer = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { [weak self] _ in self?.drain() }
    }

    private func drain() {
        guard let task, let reader else { return }
        let finished = !task.isRunning
        var buffer = [UInt8](repeating: 0, count: 16384)
        var changed = false
        // Bound UI work even when a command produces unlimited output.
        for _ in 0..<32 {
            let count = read(reader.fileDescriptor, &buffer, buffer.count)
            if count <= 0 { break }
            tail.append(contentsOf: buffer.prefix(count))
            changed = true
        }
        if changed {
            if tail.count > limit { tail = Data(tail.suffix(limit)); truncated = true }
            let follow = scroll.documentVisibleRect.maxY >= output.bounds.maxY - 4
            output.string = (truncated ? "… 仅显示最后 96 KiB …\n" : "") + String(decoding: tail, as: UTF8.self)
            if follow { output.scrollToEndOfDocument(nil) }
        }
        guard finished else { return }
        timer?.invalidate()
        timer = nil
        try? reader.close()
        self.reader = nil
        self.task = nil
        tail = Data()
        let code = task.terminationStatus
        let result = stopping ? "已停止" : (task.terminationReason == .exit ? "退出码 \(code)" : "信号 \(code)")
        status.stringValue = "zsh  ·  " + result + "    ⌘C 复制所选内容    Esc 关闭"
        status.textColor = code == 0 ? .systemGreen : .systemOrange
    }

    func handle(_ event: NSEvent, close: () -> Void) -> Bool {
        if event.modifierFlags.contains(.command) {
            switch event.charactersIgnoringModifiers?.lowercased() {
            case "a": output.selectAll(nil); return true
            case "c": output.copy(nil); return true
            default: break
            }
        }
        guard event.keyCode == 53 else { return [36, 48, 76].contains(event.keyCode) }
        if event.isARepeat { return true }
        guard let task, task.isRunning else { close(); return true }
        let pid = task.processIdentifier
        let signal = stopping ? SIGKILL : SIGTERM
        // Never signal the Launcher's own process group.
        if getpgid(pid) == pid { kill(-pid, signal) } else { kill(pid, signal) }
        stopping = true
        status.stringValue = "正在停止    再按 Esc 强制结束"
        return true
    }

    deinit { timer?.invalidate() }
}
