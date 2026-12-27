import AppKit
import Carbon
import ApplicationServices
import CoreServices
import SQLite3

struct Item {
    var title: String
    var subtitle: String
    var preview = ""
    var opensDestination = false
    var action: () -> Void
}

private struct CodexThread {
    let url: URL
    let title: String
    let project: String

    static func active() -> [Self]? {
        let home = ProcessInfo.processInfo.environment["CODEX_HOME"].flatMap { $0.isEmpty ? nil : $0 }
            ?? NSHomeDirectory() + "/.codex"
        guard let files = try? FileManager.default.contentsOfDirectory(atPath: home) else { return nil }

        func database(_ prefix: String) -> URL? {
            let version = files.compactMap { name -> Int? in
                guard name.hasPrefix(prefix), name.hasSuffix(".sqlite") else { return nil }
                return Int(name.dropFirst(prefix.count).dropLast(".sqlite".count))
            }.max()
            return version.map { URL(fileURLWithPath: "\(home)/\(prefix)\($0).sqlite") }
        }

        guard let history = database("thread_history_"), let state = database("state_"),
              let logs = database("logs_") else { return nil }
        var db: OpaquePointer?
        defer { sqlite3_close(db) }
        guard sqlite3_open_v2(history.path, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_URI, nil) == SQLITE_OK else {
            return nil
        }
        sqlite3_busy_timeout(db, 200)

        func attach(_ url: URL, as schema: String) -> Bool {
            let uri = (url.absoluteString + "?mode=ro").replacingOccurrences(of: "'", with: "''")
            return sqlite3_exec(db, "ATTACH DATABASE '\(uri)' AS \(schema)", nil, nil, nil) == SQLITE_OK
        }

        guard attach(state, as: "state"), attach(logs, as: "runtime") else { return nil }
        let sql = """
            SELECT threads.id, coalesce(nullif(threads.name, ''), threads.title), threads.cwd,
                   turns.started_at, owner.process_uuid, owner.ts
            FROM thread_turns AS turns
            JOIN state.threads AS threads ON threads.id = turns.thread_id
            LEFT JOIN runtime.logs AS owner ON owner.id = (
                SELECT l.id FROM runtime.logs AS l
                WHERE l.thread_id = turns.thread_id AND l.ts >= turns.started_at AND l.process_uuid LIKE 'pid:%'
                ORDER BY l.ts DESC, l.ts_nanos DESC, l.id DESC LIMIT 1
            )
            WHERE turns.status = 'inProgress' AND threads.archived = 0
              AND turns.rollout_ordinal = (
                  SELECT max(last.rollout_ordinal) FROM thread_turns AS last WHERE last.thread_id = turns.thread_id
              )
            ORDER BY turns.started_at DESC
            """
        var statement: OpaquePointer?
        defer { sqlite3_finalize(statement) }
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else { return nil }

        func string(at column: Int32) -> String {
            sqlite3_column_text(statement, column).map { String(cString: $0) } ?? ""
        }

        let now = Int64(Date().timeIntervalSince1970)
        var threads: [Self] = []
        var result = sqlite3_step(statement)
        while result == SQLITE_ROW {
            let started = sqlite3_column_int64(statement, 3)
            let lastActivity = sqlite3_column_int64(statement, 5)
            if let url = threadURL(string(at: 0)), isRunning(owner: string(at: 4), started: started,
                                                           lastActivity: lastActivity, now: now) {
                let title = string(at: 1).split(whereSeparator: \.isNewline).first.map(String.init) ?? "Codex 对话"
                let project = (string(at: 2) as NSString).lastPathComponent
                threads.append(Self(url: url, title: title, project: project))
            }
            result = sqlite3_step(statement)
        }
        return result == SQLITE_DONE ? threads : nil
    }

    static func threadURL(_ id: String) -> URL? {
        guard UUID(uuidString: id) != nil else { return nil }
        return URL(string: "codex://threads/\(id.lowercased())")
    }

    static func open(_ thread: URL?) {
        let workspace = NSWorkspace.shared
        let scheme = URL(string: "codex://threads")!
        guard let desktop = workspace.urlForApplication(withBundleIdentifier: "com.openai.codex")
            ?? workspace.urlForApplication(toOpen: scheme) else {
            NSSound.beep()
            return
        }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        if let thread {
            workspace.open([thread], withApplicationAt: desktop, configuration: configuration)
        } else {
            workspace.openApplication(at: desktop, configuration: configuration)
        }
    }

    private static func isRunning(owner: String, started: Int64, lastActivity: Int64, now: Int64) -> Bool {
        guard started > 0 else { return false }
        let parts = owner.split(separator: ":", maxSplits: 2)
        guard parts.count == 3, parts[0] == "pid", let pid = Int32(parts[1]), pid > 0 else {
            return now - started < 15
        }
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        if proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size {
            // A reused PID starts after the turn it originally owned.
            return info.pbi_status != SZOMB && Int64(info.pbi_start_tvsec) <= started
        }
        return (kill(pid, 0) == 0 || errno == EPERM) && now - lastActivity < 120
    }
}

private struct AgentStatus: Decodable {
    let source: String
    let state: String
    let cwd: String
    let at: Double
    let link: String?

    var isCodex: Bool { source.lowercased() == "codex" }

    var destination: URL? {
        guard let link, !link.isEmpty else { return nil }
        guard isCodex else { return URL(string: link) }
        if let url = URL(string: link), url.scheme == "codex", url.host == "threads" {
            return CodexThread.threadURL(url.lastPathComponent)
        }
        let oldCodexPrefix = "https://chatgpt.com/s/cx_"
        guard link.hasPrefix(oldCodexPrefix) else { return CodexThread.threadURL(link) }
        let id = Array(link.dropFirst(oldCodexPrefix.count))
        guard id.count == 32 else { return nil }
        let ranges = [0..<8, 8..<12, 12..<16, 16..<20, 20..<32]
        return CodexThread.threadURL(ranges.map { String(id[$0]) }.joined(separator: "-"))
    }
}

private struct ChromeTab: Codable {
    let id: Int
    let title: String
    let url: String

    struct Snapshot: Codable {
        var tabs: [ChromeTab] = []
        var error = ""
    }

    private struct FocusResult: Codable {
        var title = ""
        var bounds: NSRect?
        var error = ""
    }

    static func workerIfNeeded() {
        let args = CommandLine.arguments
        if args.count == 2, args[1] == "--read-chrome-tabs" {
            writeAndExit(readTabs())
        }
        if args.count == 3, args[1] == "--focus-chrome-tab", let id = Int(args[2]), id > 0 {
            writeAndExit(focusTab(id))
        }
    }

    private static func writeAndExit<T: Encodable>(_ value: T) -> Never {
        guard let data = try? JSONEncoder().encode(value) else { exit(1) }
        FileHandle.standardOutput.write(data)
        exit(0)
    }

    // The signed launcher runs AppleScript on a separate process's main thread.
    private static func request<T: Decodable>(_ arguments: [String]) -> T? {
        let process = Process()
        process.executableURL = Bundle.main.executableURL
        process.arguments = arguments
        let output = Pipe()
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return nil }
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { return nil }
        return try? JSONDecoder().decode(T.self, from: data)
    }

    static func snapshot() -> Snapshot {
        request(["--read-chrome-tabs"]) ?? Snapshot(error: "无法读取 Chrome 标签页")
    }

    private static var application: NSRunningApplication? {
        NSRunningApplication.runningApplications(withBundleIdentifier: "com.google.Chrome").first
    }

    private static var scriptPath: String? {
        application?.bundleURL?.path.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
    }

    private static func readTabs() -> Snapshot {
        guard let scriptPath else { return Snapshot(error: "Chrome 需在运行") }
        let source = """
            with timeout of 4 seconds
                tell application "\(scriptPath)"
                    set tabList to {}
                    repeat with w in windows
                        repeat with tabRecord in (get properties of every tab of w)
                            set currentTab to contents of tabRecord
                            set tabTitle to ""
                            set tabURL to ""
                            try
                                set tabTitle to title of currentTab
                            end try
                            try
                                set tabURL to URL of currentTab
                            end try
                            set end of tabList to {id of currentTab, tabTitle, tabURL}
                        end repeat
                    end repeat
                    return tabList
                end tell
            end timeout
            """
        var error: NSDictionary?
        let result = NSAppleScript(source: source)?.executeAndReturnError(&error)
        if let error { return Snapshot(error: error[NSAppleScript.errorMessage] as? String ?? "无法读取 Chrome 标签页") }
        guard let result, result.numberOfItems > 0 else { return Snapshot() }
        let tabs = (1...result.numberOfItems).compactMap { index -> Self? in
            guard let tab = result.atIndex(index), let idText = tab.atIndex(1)?.stringValue,
                  let id = Int(idText) else { return nil }
            return Self(id: id, title: tab.atIndex(2)?.stringValue ?? "", url: tab.atIndex(3)?.stringValue ?? "")
        }
        return Snapshot(tabs: tabs)
    }

    private static func focusTab(_ id: Int) -> FocusResult {
        guard let scriptPath else { return FocusResult(error: "Chrome 已退出。") }
        let source = """
            with timeout of 4 seconds
                tell application "\(scriptPath)"
                    repeat with browserID in (id of every window)
                        set targetWindow to window id (contents of browserID)
                        set tabIDs to id of every tab of targetWindow
                        repeat with i from 1 to (count of tabIDs)
                            if (item i of tabIDs as text) is "\(id)" then
                                if minimized of targetWindow then set minimized of targetWindow to false
                                set active tab index of targetWindow to i
                                if (id of active tab of targetWindow as text) is not "\(id)" then return {}
                                set index of targetWindow to 1
                                activate
                                set {leftEdge, topEdge, rightEdge, bottomEdge} to (bounds of targetWindow as list)
                                return {name of targetWindow, {leftEdge, topEdge, rightEdge, bottomEdge}}
                            end if
                        end repeat
                    end repeat
                    return {}
                end tell
            end timeout
            """
        var error: NSDictionary?
        let result = NSAppleScript(source: source)?.executeAndReturnError(&error)
        if let error { return FocusResult(error: error[NSAppleScript.errorMessage] as? String ?? "Chrome 未能聚焦。") }
        guard let result, let title = result.atIndex(1)?.stringValue, let bounds = result.atIndex(2),
              bounds.numberOfItems == 4 else { return FocusResult(error: "标签页已关闭或移动，请重新搜索。") }
        let points = (1...4).map { CGFloat(bounds.atIndex($0)?.int32Value ?? 0) }
        let rect = NSRect(x: points[0], y: points[1], width: points[2] - points[0], height: points[3] - points[1])
        return FocusResult(title: title, bounds: rect)
    }

    func focus() {
        guard let chrome = Self.application else { Self.showFocusError("Chrome 已退出。"); return }
        if #available(macOS 14, *) { NSApp.yieldActivation(to: chrome) }
        DispatchQueue.global(qos: .userInitiated).async {
            let result: FocusResult = Self.request(["--focus-chrome-tab", String(id)])
                ?? FocusResult(error: "Chrome 未能响应切换请求。")
            guard result.error.isEmpty else {
                DispatchQueue.main.async { Self.showFocusError(result.error) }
                return
            }
            DispatchQueue.main.async {
                chrome.activate(options: [])
                DispatchQueue.global(qos: .userInitiated).async {
                    Self.raiseWindow(result, pid: chrome.processIdentifier)
                }
            }
        }
    }

    private static func raiseWindow(_ target: FocusResult, pid: pid_t) {
        let chrome = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(chrome, 0.2)
        func attribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
            var value: CFTypeRef?
            return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success ? value : nil
        }
        guard let windows = attribute(chrome, kAXWindowsAttribute) as? [AXUIElement] else { return }
        let geometryMatches = windows.filter { window in
            guard let target = target.bounds,
                  let position = attribute(window, kAXPositionAttribute), CFGetTypeID(position) == AXValueGetTypeID(),
                  let size = attribute(window, kAXSizeAttribute), CFGetTypeID(size) == AXValueGetTypeID() else { return false }
            var origin = CGPoint.zero
            var dimensions = CGSize.zero
            guard AXValueGetValue(position as! AXValue, .cgPoint, &origin),
                  AXValueGetValue(size as! AXValue, .cgSize, &dimensions) else { return false }
            return abs(origin.x - target.minX) <= 3 && abs(origin.y - target.minY) <= 3
                && abs(dimensions.width - target.width) <= 3 && abs(dimensions.height - target.height) <= 3
        }
        let candidates = geometryMatches.isEmpty ? windows : geometryMatches
        let titleMatches = candidates.filter { attribute($0, kAXTitleAttribute) as? String == target.title }
        guard let window = titleMatches.count == 1 ? titleMatches.first
            : (geometryMatches.count == 1 ? geometryMatches.first : nil) else { return }
        AXUIElementPerformAction(window, kAXRaiseAction as CFString)
        AXUIElementSetAttributeValue(window, kAXMainAttribute as CFString, kCFBooleanTrue)
        AXUIElementSetAttributeValue(chrome, kAXFocusedWindowAttribute as CFString, window)
    }

    private static func showFocusError(_ details: String) {
        let alert = NSAlert()
        alert.messageText = "无法切换到 Chrome 标签页"
        alert.informativeText = details
        NSApp.activate(ignoringOtherApps: true)
        alert.runModal()
    }
}

private final class ResultCell: NSTableCellView {
    static let textInset: CGFloat = 10
    private let titleLabel = NSTextField(labelWithString: "")
    private let subtitleLabel = NSTextField(labelWithString: "")

    override var isFlipped: Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        titleLabel.textColor = NSColor(red: 0.922, green: 0.859, blue: 0.698, alpha: 1)
        subtitleLabel.textColor = NSColor(red: 0.659, green: 0.600, blue: 0.518, alpha: 1)
        for label in [titleLabel, subtitleLabel] {
            label.maximumNumberOfLines = 1
            label.lineBreakMode = .byTruncatingTail
            addSubview(label)
        }
    }

    required init?(coder: NSCoder) { fatalError("ResultCell is created in code") }

    func configure(with item: Item, isSelected: Bool) {
        titleLabel.stringValue = item.title
        subtitleLabel.stringValue = item.subtitle
        titleLabel.font = item.title.hasPrefix("= ")
            ? .monospacedSystemFont(ofSize: 16, weight: .medium)
            : .systemFont(ofSize: 15, weight: .medium)
        let isPathOrURL = item.subtitle.hasPrefix("/") || item.subtitle.hasPrefix("http://")
            || item.subtitle.hasPrefix("https://")
        subtitleLabel.font = isPathOrURL
            ? .monospacedSystemFont(ofSize: 12, weight: .regular)
            : .systemFont(ofSize: 12)
        subtitleLabel.lineBreakMode = isPathOrURL ? .byTruncatingMiddle : .byTruncatingTail
        let instruction = item.subtitle.contains("回车") || item.subtitle.contains("Cmd+")
            || item.subtitle.contains("Control+")
        subtitleLabel.isHidden = item.subtitle.isEmpty || (instruction && !isSelected)
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let titleHeight: CGFloat = 20
        let subtitleHeight: CGFloat = 16
        let spacing: CGFloat = 2
        let width = max(0, bounds.width - 2 * Self.textInset)
        let height = titleHeight + (subtitleLabel.isHidden ? 0 : spacing + subtitleHeight)
        let top = floor((bounds.height - height) / 2)
        titleLabel.frame = NSRect(x: Self.textInset, y: top, width: width, height: titleHeight)
        subtitleLabel.frame = NSRect(x: Self.textInset, y: top + titleHeight + spacing,
                                     width: width, height: subtitleHeight)
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate, NSTextFieldDelegate, NSTableViewDataSource, NSTableViewDelegate, NSWindowDelegate, NSTextViewDelegate {
    func windowDidResignKey(_ notification: Notification) {
        if panel.isVisible { hidePanel() }
    }
    var panel: NSPanel!
    var field: NSTextField!
    private let searchBackground = NSView()
    private let panelInset: CGFloat = 16
    private let preferredListWidth: CGFloat = 608
    private let preferredPreviewWidth: CGFloat = 324
    private var compactPanelWidth: CGFloat { preferredListWidth + 2 * panelInset }
    var table: NSTableView!
    var listScroll: NSScrollView!
    var previewScroll: NSScrollView!
    var previewView: NSTextView!
    var items: [Item] = []
    var apps: [(name: String, path: String, keywords: String)] = []
    var hotKeyRef: EventHotKeyRef?
    var translateTask: URLSessionDataTask?
    var lastQuery = ""
    var cmdDownTime: Date?
    var lastCmdTap: Date?
    var cmdWasDown = false
    var translateCache: [String: (translated: String, source: String)] = [:]
    var debounceTimer: Timer?
    private var chromeTabLoad: DispatchWorkItem?
    private var chromeTabSnapshot: ChromeTab.Snapshot?
    private var chromeTabReadInProgress = false
    private var chromeTabReadForSearch = false
    private var chromeTabOpenWhenReady: String?
    private var chromeTabResultIDs: [Int] = []
    private var chromeTabResultQuery: String?
    private var agentStatusRequest: UUID?
    var eventTap: CFMachPort?
    var previousInputSourceID: String?
    var previousApp: NSRunningApplication?
    var snippetHotKeyRef: EventHotKeyRef?
    var captureHotKeyRef: EventHotKeyRef?
    var explainHotKeyRef: EventHotKeyRef?
    var clipboardHistory: [String] = []
    var coffeeProcess: Process?
    var coffeeUntil: Date?
    var urlEditor: NSWindow?
    var urlParamFields: [(key: String, field: NSTextField)] = []
    var urlEditorComponents: URLComponents?
    var pasteQueue: [String] = []
    var usageCounts: [String: Int] {
        get { UserDefaults.standard.dictionary(forKey: "usageCounts") as? [String: Int] ?? [:] }
        set { UserDefaults.standard.set(newValue, forKey: "usageCounts") }
    }
    func recordUse(_ path: String) { var c = usageCounts; c[path, default: 0] += 1; usageCounts = c }
    var pasteQueueIndex = 0
    var lastChangeCount = NSPasteboard.general.changeCount
    var bookmarks: [(title: String, url: String)] = []
    var bookmarksMTime: Date?
    var flagsHandler: ((NSEvent) -> Void)?

    func applicationDidFinishLaunching(_ n: Notification) {
        NSApp.setActivationPolicy(.accessory)
        // Edit menu so Cmd+A/C/V/X work in the search field
        let editMenu = NSMenu(title: "Edit")
        editMenu.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        editMenu.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "Z")
        editMenu.addItem(NSMenuItem.separator())
        editMenu.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        let editItem = NSMenuItem()
        editItem.submenu = editMenu
        let mainMenu = NSMenu()
        mainMenu.addItem(editItem)
        NSApp.mainMenu = mainMenu
        scanApps()
        startClipboardWatcher()
        startAutoUpdateWatcher()
        buildPanel()
        registerHotKey()
        NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self else { return event }
            if self.snippetEditor?.isKeyWindow == true && event.keyCode == 53 {
                let title = (self.snippetTitleField?.stringValue ?? "").trimmingCharacters(in: .whitespaces)
                if title.isEmpty, let idx = self.editingSnippetIndex {
                    var list = self.loadSnippets()
                    if idx < list.count { list.remove(at: idx); self.saveSnippets(list) }
                    self.snippetEditor?.orderOut(nil)
                    self.restorePreviousApp()
                    return nil
                }
                self.persistSnippetEditor()
                // Duplicate title warning: overwrite the old one or go back and rename.
                let list = self.loadSnippets()
                let dupes = list.indices.filter {
                    $0 != self.editingSnippetIndex &&
                    list[$0].name.trimmingCharacters(in: .whitespaces).lowercased() == title.lowercased()
                }
                if !dupes.isEmpty {
                    let alert = NSAlert()
                    alert.messageText = "Snippet 标题重名：「\(title)」"
                    alert.informativeText = "已经有一条同名的 snippet。覆盖旧的，还是回去改标题？"
                    alert.addButton(withTitle: "覆盖旧的")
                    alert.addButton(withTitle: "改标题")
                    NSApp.activate(ignoringOtherApps: true)
                    if alert.runModal() == .alertFirstButtonReturn {
                        var cleaned = list
                        for i in dupes.sorted(by: >) { cleaned.remove(at: i) }
                        self.saveSnippets(cleaned)
                        self.snippetEditor?.orderOut(nil)
                        self.restorePreviousApp()
                    } else {
                        self.snippetEditor?.makeFirstResponder(self.snippetTitleField)
                        self.snippetTitleField?.selectText(nil)
                    }
                    return nil
                }
                self.snippetEditor?.orderOut(nil)
                self.restorePreviousApp()
                return nil
            }
            if event.modifierFlags.contains([.command, .shift]) && event.keyCode == 51
                && (self.field.stringValue == "ai" || self.field.stringValue == "/ai") {
                let row = max(self.table.selectedRow, 0)
                var hist = self.loadAIHistory()
                if row < hist.count {
                    hist.remove(at: row)
                    self.saveAIHistory(hist)
                    self.update(query: self.field.stringValue)
                }
                return nil
            }
            guard self.snippetMode else { return event }
            if event.modifierFlags.contains(.command) && event.charactersIgnoringModifiers == "n" {
                self.openSnippetEditor(index: nil); return nil
            }
            if event.modifierFlags.contains([.command, .shift]) && event.keyCode == 51 { // Cmd+Delete
                let row = max(self.table.selectedRow, 0)
                if row < self.items.count {
                    let name = self.items[row].title
                    var list = self.loadSnippets()
                    let removed = list.filter { $0.name == name }
                    list.removeAll { $0.name == name }
                    self.saveSnippets(list)
                    var trash = self.loadTrash()
                    trash.insert(contentsOf: removed.map {
                        TrashedSnippet(name: $0.name, content: $0.content,
                                       deletedAt: Date().timeIntervalSince1970)
                    }, at: 0)
                    self.saveTrash(trash)
                    self.update(query: self.field.stringValue)
                }
                return nil
            }
            if event.modifierFlags.contains(.command) && event.charactersIgnoringModifiers == "e" {
                let row = max(self.table.selectedRow, 0)
                self.openSnippetEditor(index: row); return nil
            }
            if event.keyCode == 53 { // Esc in editor handled by window close; list Esc hides
                return event
            }
            return event
        }
    }

    func scanApps() {
        let fm = FileManager.default
        let dirs = ["/Applications", "/System/Applications", NSHomeDirectory() + "/Applications",
                    "/System/Applications/Utilities", "/Applications/Utilities"]
        var seen = Set<String>()
        for d in dirs {
            guard let list = try? fm.contentsOfDirectory(atPath: d) else { continue }
            for f in list where f.hasSuffix(".app") {
                let name = String(f.dropLast(4))
                if seen.insert(name.lowercased()).inserted {
                    let path = d + "/" + f
                    var keywords = ""
                    if let item = MDItemCreate(nil, path as CFString) {
                        for attr in [kMDItemKeywords, "kMDItemAlternateNames" as CFString] {
                            if let vals = MDItemCopyAttribute(item, attr) as? [String] {
                                keywords += " " + vals.joined(separator: " ").lowercased()
                            }
                        }
                    }
                    apps.append((name, path, keywords))
                }
            }
        }
        apps.sort { $0.name.lowercased() < $1.name.lowercased() }
    }

    func buildPanel() {
        panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: compactPanelWidth, height: 420),
                        styleMask: [.titled, .fullSizeContentView], backing: .buffered, defer: false)
        panel.titlebarAppearsTransparent = true
        panel.titleVisibility = .hidden
        panel.isFloatingPanel = true
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        panel.hidesOnDeactivate = false
        panel.backgroundColor = NSColor(red: 0.157, green: 0.157, blue: 0.157, alpha: 0.98) // Gruvbox bg #282828
        panel.isMovableByWindowBackground = true
        panel.delegate = self

        searchBackground.frame = NSRect(x: panelInset, y: 356, width: preferredListWidth, height: 48)
        searchBackground.wantsLayer = true
        searchBackground.layer?.backgroundColor = NSColor(red: 0.235, green: 0.220, blue: 0.212, alpha: 1).cgColor
        searchBackground.layer?.cornerRadius = 6
        panel.contentView?.addSubview(searchBackground)

        field = NSTextField(frame: searchBackground.bounds.insetBy(dx: ResultCell.textInset, dy: 0))
        field.autoresizingMask = [.width]
        field.font = NSFont.monospacedSystemFont(ofSize: 24, weight: .regular)
        field.textColor = NSColor(red: 0.922, green: 0.859, blue: 0.698, alpha: 1) // #ebdbb2
        field.isBordered = false
        field.drawsBackground = false
        field.placeholderString = "Search"
        field.delegate = self
        field.focusRingType = .none
        searchBackground.addSubview(field)

        let scroll = NSScrollView(frame: NSRect(x: panelInset, y: panelInset, width: preferredListWidth, height: 328))
        table = NSTableView(frame: scroll.bounds)
        table.autoresizingMask = [.width]
        table.style = .plain
        table.intercellSpacing.width = 0
        let col = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("main"))
        col.width = preferredListWidth
        table.addTableColumn(col)
        table.headerView = nil
        table.dataSource = self
        table.delegate = self
        table.rowHeight = 44
        table.backgroundColor = NSColor(red: 0.157, green: 0.157, blue: 0.157, alpha: 1)
        scroll.backgroundColor = NSColor(red: 0.157, green: 0.157, blue: 0.157, alpha: 1)
        scroll.drawsBackground = true
        table.target = self
        table.doubleAction = #selector(activateSelected)
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        panel.contentView?.addSubview(scroll)
        listScroll = scroll
        previewScroll = NSScrollView(frame: NSRect(x: compactPanelWidth, y: panelInset,
                                                  width: preferredPreviewWidth, height: 328))
        previewView = NSTextView(frame: previewScroll.bounds)
        previewView.isEditable = false
        previewView.font = NSFont.systemFont(ofSize: 14)
        previewView.textColor = NSColor(red: 0.922, green: 0.859, blue: 0.698, alpha: 1)
        previewView.backgroundColor = NSColor(red: 0.114, green: 0.125, blue: 0.122, alpha: 1)
        previewView.textContainerInset = NSSize(width: 14, height: 12)
        previewView.isVerticallyResizable = true
        previewView.isHorizontallyResizable = false
        previewView.autoresizingMask = [.width]
        previewView.textContainer?.widthTracksTextView = true
        previewView.textContainer?.lineFragmentPadding = 0
        let previewParagraph = NSMutableParagraphStyle()
        previewParagraph.lineSpacing = 3
        previewView.defaultParagraphStyle = previewParagraph
        previewScroll.documentView = previewView
        previewScroll.hasVerticalScroller = true
        previewScroll.isHidden = true
        panel.contentView?.addSubview(previewScroll)
        NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, self.panel.isVisible else { return event }
            if event.keyCode == 48, self.previewScroll?.isHidden == false {
                if self.panel.firstResponder === self.previewView {
                    self.panel.makeFirstResponder(self.field)
                } else {
                    self.panel.makeFirstResponder(self.previewView)
                }
                self.refreshFocusHint()
                return nil
            }
            return event
        }
        update(query: "")
    }

    func registerHotKey() {
        // Double-tap Command to toggle. Needs Accessibility permission
        // (System Settings > Privacy & Security > Accessibility) for the
        // global monitor to receive events while other apps are active.
        let handler: (NSEvent) -> Void = { [weak self] event in
            guard let self else { return }
            let cmdDown = event.modifierFlags.contains(.command)
            let otherMods = event.modifierFlags.intersection([.shift, .option, .control])
            if cmdDown && !self.cmdWasDown && otherMods.isEmpty {
                self.cmdDownTime = Date()
            } else if !cmdDown && self.cmdWasDown {
                if let down = self.cmdDownTime, Date().timeIntervalSince(down) < 0.35 {
                    if let last = self.lastCmdTap, Date().timeIntervalSince(last) < 0.5 {
                        self.lastCmdTap = nil
                        DispatchQueue.main.async { self.togglePanel() }
                    } else {
                        self.lastCmdTap = Date()
                    }
                }
                self.cmdDownTime = nil
            }
            self.cmdWasDown = cmdDown
        }
        flagsHandler = handler
        // Ask for Accessibility permission if not granted yet
        let opts = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(opts)
        NSEvent.addGlobalMonitorForEvents(matching: .flagsChanged, handler: handler)
        // CGEventTap as a second, lower-level path for flagsChanged
        let tapCallback: CGEventTapCallBack = { _, _, event, userData in
            let me = Unmanaged<AppDelegate>.fromOpaque(userData!).takeUnretainedValue()
            if let nsEvent = NSEvent(cgEvent: event) {
                DispatchQueue.main.async { me.handleFlags(nsEvent) }
            }
            return Unmanaged.passUnretained(event)
        }
        if let tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap,
                                       options: .listenOnly,
                                       eventsOfInterest: CGEventMask(1 << CGEventType.flagsChanged.rawValue),
                                       callback: tapCallback,
                                       userInfo: Unmanaged.passUnretained(self).toOpaque()) {
            let src = CFMachPortCreateRunLoopSource(nil, tap, 0)
            CFRunLoopAddSource(CFRunLoopGetMain(), src, .commonModes)
            CGEvent.tapEnable(tap: tap, enable: true)
            eventTap = tap
        }
        // Fallback hotkey: Control + Option + Space (no permission needed)
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, event, userData -> OSStatus in
            let me = Unmanaged<AppDelegate>.fromOpaque(userData!).takeUnretainedValue()
            var hkID = EventHotKeyID()
            GetEventParameter(event, EventParamName(kEventParamDirectObject),
                              EventParamType(typeEventHotKeyID), nil,
                              MemoryLayout<EventHotKeyID>.size, nil, &hkID)
            DispatchQueue.main.async {
                if hkID.id == 2 { me.toggleSnippetPanel() } else if hkID.id == 3 { me.captureSelectionAsSnippet() } else if hkID.id == 4 { me.explainSelection() } else { me.togglePanel() }
            }
            return noErr
        }, 1, &spec, Unmanaged.passUnretained(self).toOpaque(), nil)
        let hid = EventHotKeyID(signature: OSType(0x4C4E4348), id: 1)
        RegisterEventHotKey(UInt32(kVK_ANSI_L), UInt32(controlKey | optionKey), hid,
                            GetApplicationEventTarget(), 0, &hotKeyRef)
        // Snippet mode: Control+Y (his SnippetsLab habit)
        let hid2 = EventHotKeyID(signature: OSType(0x4C4E4348), id: 2)
        RegisterEventHotKey(UInt32(kVK_ANSI_Y), UInt32(controlKey), hid2,
                            GetApplicationEventTarget(), 0, &snippetHotKeyRef)
        let hid3 = EventHotKeyID(signature: OSType(0x4C4E4348), id: 3)
        RegisterEventHotKey(UInt32(kVK_ANSI_Y), UInt32(controlKey | shiftKey), hid3,
                            GetApplicationEventTarget(), 0, &captureHotKeyRef)
        let hid4 = EventHotKeyID(signature: OSType(0x4C4E4348), id: 4)
        RegisterEventHotKey(UInt32(kVK_ANSI_E), UInt32(controlKey | shiftKey), hid4,
                            GetApplicationEventTarget(), 0, &explainHotKeyRef)
        NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { event in
            handler(event)
            return event
        }
    }


    // Auto-update: watch the source file; when it changes, rebuild + relaunch
    // so small tweaks need no manual compile/sign/restart.
    var lastSourceMTime: Date?
    func startAutoUpdateWatcher() {
        let src = NSHomeDirectory() + "/Desktop/repo/launcher/Launcher.swift"
        lastSourceMTime = (try? FileManager.default.attributesOfItem(atPath: src))?[.modificationDate] as? Date
        Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
            guard let self else { return }
            let mtime = (try? FileManager.default.attributesOfItem(atPath: src))?[.modificationDate] as? Date
            guard let mtime, let last = self.lastSourceMTime, mtime > last else { return }
            self.lastSourceMTime = mtime
            let script = NSHomeDirectory() + "/Desktop/repo/launcher/install.command"
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/bin/bash")
            p.arguments = [script]
            p.environment = ProcessInfo.processInfo.environment.merging(["LAUNCHER_AUTO_UPDATE": "1"]) { $1 }
            try? p.run()
        }
    }

    func handleFlags(_ event: NSEvent) { flagsHandler?(event) }

    func togglePanel() { panel.isVisible ? hidePanel() : showPanel() }

    // MARK: - Config & AI small functions
    struct LauncherConfig: Codable { var apiKey: String = ""; var model: String = "gemini-3.5-flash-lite"; var systemPrompt: String = "You are a small helper. Output only the requested code or text, no explanation, no markdown fences." }
    func loadConfig() -> LauncherConfig {
        let path = NSHomeDirectory() + "/Desktop/repo/launcher/config.json"
        if let data = try? Data(contentsOf: URL(fileURLWithPath: path)),
           let cfg = try? JSONDecoder().decode(LauncherConfig.self, from: data) { return cfg }
        return LauncherConfig()
    }
    func saveConfig(_ cfg: LauncherConfig) {
        let path = NSHomeDirectory() + "/Desktop/repo/launcher/config.json"
        if let data = try? JSONEncoder().encode(cfg) { try? data.write(to: URL(fileURLWithPath: path)) }
    }
    var configWindow: NSWindow?
    var configKeyField: NSTextField?
    var configModelField: NSTextField?
    var configPromptView: NSTextView?
    func openConfig() {
        let cfg = loadConfig()
        if configWindow == nil {
            let win = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 480, height: 440),
                               styleMask: [.titled, .closable], backing: .buffered, defer: false)
            win.title = "Launcher 设置"
            win.backgroundColor = NSColor(red: 0.157, green: 0.157, blue: 0.157, alpha: 1)
            win.isReleasedWhenClosed = false
            func label(_ text: String, _ y: CGFloat) {
                let l = NSTextField(labelWithString: text)
                l.frame = NSRect(x: 20, y: y, width: 440, height: 18)
                l.textColor = NSColor(red: 0.659, green: 0.600, blue: 0.518, alpha: 1)
                l.font = NSFont.systemFont(ofSize: 12)
                win.contentView?.addSubview(l)
            }
            func field(_ y: CGFloat, secure: Bool) -> NSTextField {
                let f: NSTextField = secure ? NSSecureTextField() : NSTextField()
                f.frame = NSRect(x: 20, y: y, width: 440, height: 32)
                f.font = NSFont.monospacedSystemFont(ofSize: 14, weight: .regular)
                f.textColor = NSColor(red: 0.922, green: 0.859, blue: 0.698, alpha: 1)
                f.backgroundColor = NSColor(red: 0.235, green: 0.220, blue: 0.212, alpha: 1)
                f.isBordered = false; f.drawsBackground = true
                f.delegate = self
                win.contentView?.addSubview(f)
                return f
            }
            label("AI API KEY（Gemini）", 395)
            configKeyField = field(360, secure: true)
            label("模型", 325)
            configModelField = field(290, secure: false)
            label("系统提示（上下文，自己改）", 255)
            let pscroll = NSScrollView(frame: NSRect(x: 20, y: 140, width: 440, height: 112))
            let ptv = NSTextView(frame: pscroll.bounds)
            ptv.font = NSFont.monospacedSystemFont(ofSize: 13, weight: .regular)
            ptv.textColor = NSColor(red: 0.922, green: 0.859, blue: 0.698, alpha: 1)
            ptv.backgroundColor = NSColor(red: 0.114, green: 0.125, blue: 0.122, alpha: 1)
            ptv.textContainerInset = NSSize(width: 8, height: 8)
            ptv.delegate = self
            pscroll.documentView = ptv
            pscroll.hasVerticalScroller = true
            win.contentView?.addSubview(pscroll)
            configPromptView = ptv
            label("主题 Gruvbox · Launcher 双击 Command", 110)
            label("Snippet 输入 ; 或 Control+Y · 存片段 Control+Shift+Y", 90)
            label("自动保存，关窗口即可", 62)
            configWindow = win
        }
        configKeyField?.stringValue = cfg.apiKey
        configModelField?.stringValue = cfg.model
        configPromptView?.string = cfg.systemPrompt
        configWindow?.center()
        configWindow?.makeKeyAndOrderFront(nil)
    }
    func persistConfig() {
        var cfg = loadConfig()
        cfg.apiKey = configKeyField?.stringValue ?? cfg.apiKey
        cfg.model = configModelField?.stringValue ?? cfg.model
        cfg.systemPrompt = configPromptView?.string ?? cfg.systemPrompt
        saveConfig(cfg)
    }
    var aiResult: String = ""
    var aiLoading = false
    var aiPrompt = ""
    struct AIEntry: Codable { var prompt: String; var result: String; var at: Double }
    func aiHistoryPath() -> String { NSHomeDirectory() + "/Desktop/repo/launcher/ai-history.json" }
    func loadAIHistory() -> [AIEntry] {
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: aiHistoryPath())),
              let list = try? JSONDecoder().decode([AIEntry].self, from: data) else { return [] }
        return list
    }
    func saveAIHistory(_ list: [AIEntry]) {
        if let data = try? JSONEncoder().encode(Array(list.prefix(100))) {
            try? data.write(to: URL(fileURLWithPath: aiHistoryPath()))
        }
    }

    func installAgentHooks() {
        let script = NSHomeDirectory() + "/Desktop/repo/launcher/agent-status.py"
        let py = """
        import json, os
        script = os.path.expanduser("~/Desktop/repo/launcher/agent-status.py")
        try:
            p = os.path.expanduser("~/.claude/settings.json")
            os.makedirs(os.path.dirname(p), exist_ok=True)
            cfg = {}
            if os.path.exists(p):
                with open(p) as f: cfg = json.load(f)
            hooks = cfg.setdefault("hooks", {})
            def ensure(event, state):
                cmd = f"python3 {script} claude {state}"
                lst = hooks.setdefault(event, [])
                if not any(cmd in json.dumps(h) for h in lst):
                    lst.append({"hooks": [{"type": "command", "command": cmd}]})
            ensure("Stop", "done"); ensure("Notification", "waiting"); ensure("UserPromptSubmit", "running")
            with open(p, "w") as f: json.dump(cfg, f, indent=2)
        except Exception: pass
        try:
            p = os.path.expanduser("~/.codex/config.toml")
            os.makedirs(os.path.dirname(p), exist_ok=True)
            text = open(p).read() if os.path.exists(p) else ""
            if "agent-status.py" not in text:
                with open(p, "a") as f: f.write(f'\nnotify = ["python3", "{script}", "codex", "done"]\n')
        except Exception: pass
        """
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        proc.arguments = ["-c", py]
        try? proc.run()
        _ = script
    }

    func runAI(prompt: String) {
        let cfg = loadConfig()
        guard !cfg.apiKey.isEmpty else { aiResult = "先 cfg 填 API key"; return }
        aiPrompt = prompt
        aiLoading = true; aiResult = "生成中…"
        items = [Item(title: "生成中…", subtitle: "AI 正在生成", action: {})]
        reload()
        var req = URLRequest(url: URL(string: "https://generativelanguage.googleapis.com/v1beta/openai/chat/completions")!)
        req.httpMethod = "POST"
        req.setValue("Bearer " + cfg.apiKey, forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let body: [String: Any] = ["model": cfg.model, "messages": [
            ["role": "system", "content": cfg.systemPrompt],
            ["role": "user", "content": prompt]]]
        req.httpBody = try? JSONSerialization.data(withJSONObject: body)
        URLSession.shared.dataTask(with: req) { [weak self] data, _, _ in
            var text = "生成失败"
            if let data,
               let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let choices = obj["choices"] as? [[String: Any]],
               let msg = choices.first?["message"] as? [String: Any],
               let content = msg["content"] as? String { text = content }
            DispatchQueue.main.async {
                self?.aiLoading = false
                self?.aiResult = text
                if let self, text != "生成失败" {
                    var hist = self.loadAIHistory()
                    hist.insert(AIEntry(prompt: prompt, result: text,
                                        at: Date().timeIntervalSince1970), at: 0)
                    self.saveAIHistory(hist)
                }
                self?.items = [Item(title: String(text.prefix(80)).replacingOccurrences(of: "\n", with: " "),
                                    subtitle: "回车复制结果", preview: text) { [weak self] in
                    self?.copyToClipboard(text)
                }]
                self?.reload()
            }
        }.resume()
    }
    // MARK: - Snippet mode (separate interface, same app; F2)
    var snippetMode = false
    var snippetViaSemicolon = false
    func toggleSnippetPanel() {
        if panel.isVisible && snippetMode { hidePanel(); snippetMode = false; return }
        snippetMode = true
        snippetViaSemicolon = false
        aiResult = ""
        field.stringValue = ""
        field.placeholderString = "Search snippets (Cmd+N new)"
        showPanel()
        update(query: "")
    }
    struct Snippet: Codable { var name: String; var content: String }
    var snippetEditor: NSWindow?
    var snippetTitleField: NSTextField?
    var snippetContentView: NSTextView?
    var editingSnippetIndex: Int?
    var editingNewSnippet = false
    func saveSnippets(_ list: [Snippet]) {
        let cleaned = list.filter { !$0.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        let path = NSHomeDirectory() + "/Desktop/repo/launcher/snippets.json"
        if let data = try? JSONEncoder().encode(cleaned) {
            try? data.write(to: URL(fileURLWithPath: path))
        }
    }
    func openSnippetEditor(index: Int?) {
        var list = loadSnippets()
        if index == nil {
            list.insert(Snippet(name: "", content: ""), at: 0)
            editingSnippetIndex = 0
            editingNewSnippet = true
        } else {
            editingSnippetIndex = index
            editingNewSnippet = false
        }
        let snip = list[editingSnippetIndex ?? 0]
        if snippetEditor == nil {
            let win = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 560, height: 420),
                               styleMask: [.titled, .closable], backing: .buffered, defer: false)
            win.title = "Snippet"
            win.backgroundColor = NSColor(red: 0.157, green: 0.157, blue: 0.157, alpha: 1)
            win.isReleasedWhenClosed = false
            let title = NSTextField(frame: NSRect(x: 16, y: 360, width: 528, height: 36))
            title.font = NSFont.monospacedSystemFont(ofSize: 18, weight: .bold)
            title.textColor = NSColor(red: 0.922, green: 0.859, blue: 0.698, alpha: 1)
            title.backgroundColor = NSColor(red: 0.235, green: 0.220, blue: 0.212, alpha: 1)
            title.isBordered = false; title.drawsBackground = true
            title.placeholderString = "title（Tab 跳到内容）"
            title.delegate = self
            win.contentView?.addSubview(title)
            snippetTitleField = title
            let scroll = NSScrollView(frame: NSRect(x: 16, y: 16, width: 528, height: 330))
            let tv = NSTextView(frame: scroll.bounds)
            tv.font = NSFont.monospacedSystemFont(ofSize: 14, weight: .regular)
            tv.textColor = NSColor(red: 0.922, green: 0.859, blue: 0.698, alpha: 1)
            tv.backgroundColor = NSColor(red: 0.114, green: 0.125, blue: 0.122, alpha: 1)
            tv.delegate = self
            scroll.documentView = tv
            scroll.hasVerticalScroller = true
            win.contentView?.addSubview(scroll)
            snippetContentView = tv
            title.nextKeyView = tv
            tv.nextKeyView = title
            snippetEditor = win
        }
        snippetTitleField?.stringValue = snip.name
        if let tv = snippetContentView {
            let fg = NSColor(red: 0.922, green: 0.859, blue: 0.698, alpha: 1)
            tv.isRichText = true
            tv.drawsBackground = true
            tv.textStorage?.setAttributedString(NSAttributedString(
                string: snip.content,
                attributes: [.foregroundColor: fg,
                             .font: NSFont.monospacedSystemFont(ofSize: 14, weight: .regular)]))
            tv.textColor = fg
            tv.insertionPointColor = fg
            tv.typingAttributes = [.foregroundColor: fg,
                                   .font: NSFont.monospacedSystemFont(ofSize: 14, weight: .regular)]
            if let storage = tv.textStorage, storage.length > 0 {
                storage.addAttribute(.foregroundColor, value: fg,
                                     range: NSRange(location: 0, length: storage.length))
            }
        }
        snippetEditor?.center()
        snippetEditor?.makeKeyAndOrderFront(nil)
        snippetEditor?.makeFirstResponder(snippetTitleField)
    }
    var explainWindow: NSWindow?
    var explainTextView: NSTextView?
    func explainSelection() {
        let src = CGEventSource(stateID: .combinedSessionState)
        for down in [true, false] {
            if let e = CGEvent(keyboardEventSource: src, virtualKey: 8, keyDown: down) {
                e.flags = .maskCommand
                e.post(tap: .cgSessionEventTap)
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
            guard let self else { return }
            let text = NSPasteboard.general.string(forType: .string) ?? ""
            if self.explainWindow == nil {
                let win = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 520, height: 340),
                                   styleMask: [.titled, .closable], backing: .buffered, defer: false)
                win.title = "AI 解释"
                win.backgroundColor = NSColor(red: 0.157, green: 0.157, blue: 0.157, alpha: 1)
                win.isReleasedWhenClosed = false
                let scroll = NSScrollView(frame: NSRect(x: 16, y: 16, width: 488, height: 292))
                let tv = NSTextView(frame: scroll.bounds)
                tv.isEditable = false
                tv.font = NSFont.systemFont(ofSize: 14)
                tv.textColor = NSColor(red: 0.922, green: 0.859, blue: 0.698, alpha: 1)
                tv.backgroundColor = NSColor(red: 0.114, green: 0.125, blue: 0.122, alpha: 1)
                scroll.documentView = tv
                scroll.hasVerticalScroller = true
                win.contentView?.addSubview(scroll)
                self.explainTextView = tv
                self.explainWindow = win
            }
            self.explainTextView?.string = "解释中…\n\n" + text
            self.explainWindow?.center()
            self.explainWindow?.makeKeyAndOrderFront(nil)
            let cfg = self.loadConfig()
            guard !cfg.apiKey.isEmpty else {
                self.explainTextView?.string = "先在 Launcher 输入 cfg 填 API key"
                return
            }
            var req = URLRequest(url: URL(string: "https://generativelanguage.googleapis.com/v1beta/openai/chat/completions")!)
            req.httpMethod = "POST"
            req.setValue("Bearer " + cfg.apiKey, forHTTPHeaderField: "Authorization")
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            let body: [String: Any] = ["model": cfg.model, "messages": [
                ["role": "system", "content": "解释用户选中的文本。用中文，简洁。英文就翻译并解释，报错就说原因和修法，代码就讲原理。"],
                ["role": "user", "content": text]]]
            req.httpBody = try? JSONSerialization.data(withJSONObject: body)
            URLSession.shared.dataTask(with: req) { [weak self] data, _, _ in
                var out = "解释失败"
                if let data,
                   let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                   let choices = obj["choices"] as? [[String: Any]],
                   let msg = choices.first?["message"] as? [String: Any],
                   let content = msg["content"] as? String { out = content }
                DispatchQueue.main.async { self?.explainTextView?.string = out }
            }.resume()
        }
    }
    func captureSelectionAsSnippet() {
        // Copy current selection via synthetic Cmd+C, then open editor prefilled.
        let src = CGEventSource(stateID: .combinedSessionState)
        for down in [true, false] {
            if let e = CGEvent(keyboardEventSource: src, virtualKey: 8, keyDown: down) { // C
                e.flags = .maskCommand
                e.post(tap: .cgSessionEventTap)
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
            guard let self else { return }
            let text = NSPasteboard.general.string(forType: .string) ?? ""
            self.snippetMode = true
            self.openSnippetEditor(index: nil)
            self.snippetContentView?.string = text
        }
    }
    func persistSnippetEditor() {
        guard let idx = editingSnippetIndex else { return }
        let name = snippetTitleField?.stringValue ?? ""
        guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        var list = loadSnippets()
        let entry = Snippet(name: name, content: snippetContentView?.string ?? "")
        if editingNewSnippet {
            list.insert(entry, at: 0)
            editingNewSnippet = false
            editingSnippetIndex = 0
        } else {
            guard idx < list.count else { return }
            list[idx] = entry
        }
        saveSnippets(list)
    }
    func loadSnippets() -> [Snippet] {
        let path = NSHomeDirectory() + "/Desktop/repo/launcher/snippets.json"
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: path)),
              let list = try? JSONDecoder().decode([Snippet].self, from: data) else { return [] }
        return list.filter { !$0.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }

    struct TrashedSnippet: Codable { var name: String; var content: String; var deletedAt: Double }
    func trashPath() -> String { NSHomeDirectory() + "/Desktop/repo/launcher/snippets-trash.json" }
    func loadTrash() -> [TrashedSnippet] {
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: trashPath())),
              let list = try? JSONDecoder().decode([TrashedSnippet].self, from: data) else { return [] }
        let cutoff = Date().timeIntervalSince1970 - 30 * 86400
        let kept = list.filter { $0.deletedAt > cutoff }
        if kept.count != list.count { saveTrash(kept) }
        return kept
    }
    func saveTrash(_ list: [TrashedSnippet]) {
        if let data = try? JSONEncoder().encode(list) {
            try? data.write(to: URL(fileURLWithPath: trashPath()))
        }
    }

    func restorePreviousApp() {
        if let prev = previousApp, prev.bundleIdentifier != Bundle.main.bundleIdentifier {
            prev.activate(options: [])
        }
    }

    func hidePanel(restoreFocus: Bool = true) {
        clearChromeTabSearch()
        agentStatusRequest = nil
        snippetMode = false
        snippetViaSemicolon = false
        field.placeholderString = "Search"
        panel.orderOut(nil)
        // Return focus to the app that was frontmost before Launcher opened,
        // unless the action itself opened another app (then that app is
        // already frontmost and this is a no-op in practice).
        if restoreFocus, let prev = previousApp, prev.bundleIdentifier != Bundle.main.bundleIdentifier {
            prev.activate(options: [])
        }
        previousApp = nil
        if let prevID = previousInputSourceID {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
                self?.restoreInputSource(prevID)
            }
            previousInputSourceID = nil
        }
    }

    func restoreInputSource(_ prevID: String) {
        guard let current = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue(),
              let idPtr = TISGetInputSourceProperty(current, kTISPropertyInputSourceID) else { return }
        let currentID = Unmanaged<CFString>.fromOpaque(idPtr).takeUnretainedValue() as String
        guard currentID != prevID else { return }
        let src = CGEventSource(stateID: .combinedSessionState)
        for down in [true, false] {
            if let e = CGEvent(keyboardEventSource: src, virtualKey: 49, keyDown: down) {
                e.flags = .maskControl
                e.post(tap: .cgSessionEventTap)
            }
        }
    }






    func showPanel() {
        if let screen = NSScreen.main {
            let f = screen.visibleFrame
            let width = min(compactPanelWidth, f.width)
            panel.setFrameOrigin(NSPoint(x: f.midX - width / 2, y: f.midY - 80))
        }
        if let front = NSWorkspace.shared.frontmostApplication,
           front.bundleIdentifier != Bundle.main.bundleIdentifier {
            previousApp = front
        }
        if previousInputSourceID == nil,
           let current = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue(),
           let idPtr = TISGetInputSourceProperty(current, kTISPropertyInputSourceID) {
            previousInputSourceID = Unmanaged<CFString>.fromOpaque(idPtr).takeUnretainedValue() as String
        }
        for layoutID in ["com.apple.keylayout.ABC", "com.apple.keylayout.US", "com.apple.keylayout.Australian"] {
            let filter = [kTISPropertyInputSourceID: layoutID] as CFDictionary
            if let list = TISCreateInputSourceList(filter, false)?.takeRetainedValue() as? [TISInputSource],
               let layout = list.first {
                TISSelectInputSource(layout)
                break
            }
        }
        // Keep an app search across opens, but always clear clipboard
        // mode so its history is fresh.
        if field.stringValue.lowercased().hasPrefix("/c") {
            field.stringValue = ""
        }
        update(query: field.stringValue)
        layoutPanel(showPreview: !previewScroll.isHidden)
        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
        panel.makeFirstResponder(field)
        field.selectText(nil)
    }

    func controlTextDidChange(_ obj: Notification) {
        if (obj.object as? NSTextField) === snippetTitleField { persistSnippetEditor(); return }
        if (obj.object as? NSTextField) === configKeyField || (obj.object as? NSTextField) === configModelField { persistConfig(); return }
        update(query: field.stringValue)
    }
    func textDidChange(_ notification: Notification) { persistSnippetEditor(); persistConfig() }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy sel: Selector) -> Bool {
        switch sel {
        case #selector(NSResponder.insertNewline(_:)): activateSelected(); return true
        case #selector(NSResponder.cancelOperation(_:)): hidePanel(); return true
        case #selector(NSResponder.moveDown(_:)): moveSelection(1); return true
        case #selector(NSResponder.insertTab(_:)):
            if previewScroll?.isHidden == false {
                panel.makeFirstResponder(previewView)
                return true
            }
            return false
        case #selector(NSResponder.moveUp(_:)):
            if field.stringValue.isEmpty && table.selectedRow <= 0 {
                field.stringValue = "/c "
                update(query: "/c ")
                return true
            }
            moveSelection(-1); return true
        default: return false
        }
    }

    func moveSelection(_ d: Int) {
        guard !items.isEmpty else { return }
        let cur = max(table.selectedRow, 0)
        let next = min(max(cur + d, 0), items.count - 1)
        table.selectRowIndexes(IndexSet(integer: next), byExtendingSelection: false)
        table.scrollRowToVisible(next)
    }

    @objc func activateSelected() {
        let row = table.selectedRow >= 0 ? table.selectedRow : 0
        guard row < items.count else { return }
        let item = items[row]
        if Self.isChromeTabSearch(lastQuery), !item.opensDestination {
            if chromeTabLoad != nil || chromeTabReadInProgress { chromeTabOpenWhenReady = lastQuery }
            return
        }
        if item.opensDestination {
            hidePanel(restoreFocus: false)
            item.action()
            return
        }
        let keepOpen = items[row].subtitle == "回车生成"
        items[row].action()
        if keepOpen { return }
        // Restore focus to the previous app unless the action itself
        // brought another app to the front (e.g. launching an app).
        let front = NSWorkspace.shared.frontmostApplication
        let openedOther = front != nil && front!.bundleIdentifier != Bundle.main.bundleIdentifier
            && front!.bundleIdentifier != previousApp?.bundleIdentifier
        hidePanel(restoreFocus: !openedOther && !items[row].subtitle.contains("回车打开"))
    }

    func copyToClipboard(_ s: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(s, forType: .string)
    }

    func reload() {
        table.reloadData()
        if !items.isEmpty {
            table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
        }
        refreshPreview()
    }

    private func clearChromeTabSearch() {
        chromeTabLoad?.cancel()
        chromeTabLoad = nil
        chromeTabReadForSearch = false
        chromeTabOpenWhenReady = nil
        chromeTabResultIDs = []
        chromeTabResultQuery = nil
    }

    private static func isChromeTabSearch(_ query: String) -> Bool {
        let lower = query.lowercased()
        return lower == "bt" || lower.hasPrefix("bt ")
    }

    private func renderChromeTabs(query: String) {
        guard let snapshot = chromeTabSnapshot else {
            items = [Item(title: "正在读取 Chrome 标签页…", subtitle: "", action: {})]
            reload()
            return
        }
        let row = table.selectedRow
        let oldSelection = chromeTabResultQuery == query && chromeTabResultIDs.indices.contains(row)
            ? chromeTabResultIDs[row] : nil
        let keyword = String(query.dropFirst(2)).trimmingCharacters(in: .whitespaces).lowercased()
        let matches = Array(snapshot.tabs.lazy.filter {
            keyword.isEmpty || self.fuzzyScore(query: keyword, target: ($0.title + " " + $0.url).lowercased()) != nil
        }.prefix(30))
        chromeTabResultQuery = query
        chromeTabResultIDs = matches.map(\.id)
        items = matches.map { tab in
            Item(title: tab.title.isEmpty ? tab.url : tab.title, subtitle: tab.url, opensDestination: true) {
                tab.focus()
            }
        }
        if items.isEmpty {
            let detail = snapshot.error.isEmpty ? "bt + 关键词（Chrome 需在运行）" : snapshot.error
            items = [Item(title: "没找到标签页", subtitle: detail, action: {})]
        }
        table.reloadData()
        let selection = oldSelection.flatMap { chromeTabResultIDs.firstIndex(of: $0) } ?? 0
        table.selectRowIndexes(IndexSet(integer: selection), byExtendingSelection: false)
        refreshPreview()
    }

    private func showChromeTabs(query: String) {
        if chromeTabOpenWhenReady != query { chromeTabOpenWhenReady = nil }
        renderChromeTabs(query: query)
        guard !chromeTabReadForSearch, !chromeTabReadInProgress else { return }
        chromeTabLoad?.cancel()
        let load = DispatchWorkItem { [weak self] in
            guard let self, self.lastQuery == query, self.panel.isVisible else { return }
            self.chromeTabLoad = nil
            self.chromeTabReadInProgress = true
            self.chromeTabReadForSearch = true
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                let snapshot = ChromeTab.snapshot()
                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    self.chromeTabReadInProgress = false
                    self.chromeTabSnapshot = snapshot
                    guard self.panel.isVisible, Self.isChromeTabSearch(self.lastQuery) else { return }
                    self.chromeTabReadForSearch = true
                    self.renderChromeTabs(query: self.lastQuery)
                    let open = self.chromeTabOpenWhenReady == self.lastQuery && !self.chromeTabResultIDs.isEmpty
                    self.chromeTabOpenWhenReady = nil
                    if open { self.activateSelected() }
                }
            }
        }
        chromeTabLoad = load
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(160), execute: load)
    }

    private func showAgentStatus(query: String) {
        let request = UUID()
        agentStatusRequest = request
        items = [Item(title: "正在读取 Codex 线程…", subtitle: "", action: {})]
        reload()
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let active = CodexThread.active()
            let statusURL = URL(fileURLWithPath: NSHomeDirectory() + "/Desktop/repo/launcher/agent-status.json")
            let data = try? Data(contentsOf: statusURL)
            var entries = data.flatMap { try? JSONDecoder().decode([AgentStatus].self, from: $0) } ?? []
            let now = Date().timeIntervalSince1970
            entries = entries.filter { now - $0.at < 86400 && (!$0.isCodex || $0.state != "running") }
                .sorted { $0.at > $1.at }
            if entries.isEmpty {
                let process = Process()
                process.executableURL = URL(fileURLWithPath: "/usr/bin/pgrep")
                process.arguments = ["-x", "claude"]
                process.standardOutput = FileHandle.nullDevice
                process.standardError = FileHandle.nullDevice
                if (try? process.run()) != nil {
                    process.waitUntilExit()
                    if process.terminationStatus == 0 {
                        entries.append(AgentStatus(source: "claude", state: "running", cwd: "process detected", at: now, link: nil))
                    }
                }
            }

            DispatchQueue.main.async { [weak self, entries] in
                guard let self, self.lastQuery == query, self.agentStatusRequest == request else { return }
                let threads = active ?? []
                let runningURLs = Set(threads.map(\.url))
                self.items = threads.map { thread in
                    let project = thread.project.isEmpty ? "" : " · \(thread.project)"
                    return Item(title: thread.title, subtitle: "Codex · 运行中\(project) · ↵ 打开线程",
                                opensDestination: true) {
                        CodexThread.open(thread.url)
                    }
                }
                if threads.isEmpty {
                    let status = active == nil ? "暂时无法读取本机 Codex 线程" : "没有正在运行的本机 Codex 线程"
                    self.items.append(Item(title: status, subtitle: "", action: {}))
                }
                for entry in entries {
                    let destination = entry.destination
                    if let destination, runningURLs.contains(destination) { continue }
                    let mins = max(0, Int((now - entry.at) / 60))
                    let icon = entry.state == "waiting" ? "🟡" : (entry.state == "done" ? "🟢" : "🔵")
                    let hint = destination != nil ? "回车打开对话"
                        : (entry.isCodex ? "回车打开 Codex" : "回车打开 Terminal")
                    self.items.append(Item(title: "\(icon) \(entry.source) · \(entry.state)",
                                           subtitle: "\(entry.cwd) · \(mins) 分钟前 · \(hint)",
                                           opensDestination: true) {
                        if entry.isCodex {
                            CodexThread.open(destination)
                        } else {
                            NSWorkspace.shared.open(destination ?? URL(fileURLWithPath: "/System/Applications/Utilities/Terminal.app"))
                        }
                    })
                }
                if threads.isEmpty && entries.isEmpty && UserDefaults.standard.string(forKey: "agentHooksConsent") == nil {
                    self.items.append(Item(title: "Enable agent status hooks?", subtitle: "回车同意：往 Claude Code / Codex 配置加状态钩子") { [weak self] in
                        UserDefaults.standard.set("yes", forKey: "agentHooksConsent")
                        self?.installAgentHooks()
                    })
                    self.items.append(Item(title: "No, process detection only", subtitle: "回车拒绝：不改任何配置") {
                        UserDefaults.standard.set("no", forKey: "agentHooksConsent")
                    })
                }
                self.reload()
            }
        }
    }

    func update(query raw: String) {
        var q = raw.trimmingCharacters(in: .whitespaces)
        // Command aliases: two-letter form + slash fallback (/bm, /b, /cb, /c, /lo ...).
        let aliasMap = ["/bm": "bm", "/b": "bm", "/cb": "cb", "/c": "cb",
                        "/tr": "tr", "/yt": "yt", "/gh": "gh", "/gg": "gg",
                        "/pq": "pq", "/lo": "lo", "/po": "po", "/mp": "mp",
                        "/wi": "wi", "/rf": "rf", "/port": "port", "/vc": "vc", "/bt": "bt"]
        let lowerQ = q.lowercased()
        for (alias, canon) in aliasMap.sorted(by: { $0.key.count > $1.key.count }) {
            if lowerQ == alias { q = canon; break }
            if lowerQ.hasPrefix(alias + " ") { q = canon + String(q.dropFirst(alias.count)); break }
        }
        if q.lowercased() == "bm" || q.lowercased().hasPrefix("bm ") {
            q = "/b" + String(q.dropFirst(2))
        }
        if q.lowercased() == "cb" || q.lowercased().hasPrefix("cb ") {
            q = "/c" + String(q.dropFirst(2))
        }
        lastQuery = q
        translateTask?.cancel()
        let chromeTabQuery = Self.isChromeTabSearch(q)
        if !chromeTabQuery { clearChromeTabSearch() }

        // Semicolon enters snippet search (same interface/flow as Control+Y):
        // ";" lists snippets, ";title" searches by title/content, Cmd+N new, Cmd+E edit.
        if q == ";;" {
            // Two semicolons: straight into creating a new snippet, no Enter needed.
            snippetMode = true
            snippetViaSemicolon = true
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.field.stringValue = ""
                self.hidePanel(restoreFocus: false)
                self.snippetMode = true
                self.openSnippetEditor(index: nil)
            }
            items = [Item(title: "新建 snippet…", subtitle: "打开编辑器", action: {})]
            reload(); return
        }
        if q.hasPrefix(";") {
            snippetMode = true
            snippetViaSemicolon = true
            q = String(q.dropFirst()).trimmingCharacters(in: .whitespaces)
        } else if snippetViaSemicolon {
            snippetMode = false
            snippetViaSemicolon = false
        }
        if q.lowercased() == "/help" || q.lowercased().hasPrefix("/help ") {
            let kw = String(q.dropFirst(5)).trimmingCharacters(in: .whitespaces).lowercased()
            let commands: [(String, String, String)] = [
                ("tr <text>", "Translate Chinese / English", "tr "),
                ("bm <keyword>", "Chrome bookmarks", "bm "),
                ("bt <keyword>", "Chrome tabs", "bt "),
                ("cb", "Clipboard history", "cb"),
                ("pq [n]", "Paste queue: paste last n items in order", "pq"),
                ("quit [app]", "Quit a running app", "quit "),
                ("; <title>", "Snippets: search by title", ";"),
                (";;", "Snippets: create new", ";;"),
                ("j <note>", "Quick note with timestamp", "j "),
                ("todo <text>", "Todo note", "todo "),
                ("j clear / j trash", "Clear notes to trash (7 days) / view trash", "j "),
                ("coffee [minutes]", "Stay awake: caffeinate -dim [-t seconds]", "coffee "),
                ("coffee off", "Stop caffeinate", "coffee off"),
                ("port <n>", "Who is using port n", "port "),
                ("port <n> kill", "Kill the process on port n", "port "),
                ("lo <name>", "Window layout template", "lo "),
                ("/m h/l/k/j", "Tile window left/right/top/bottom", "/m "),
                ("wi <keyword>", "Switch window", "wi "),
                ("po [n]", "Move window to screen n", "po"),
                ("mp [n]", "Move mouse to screen n", "mp"),
                ("rf <keyword>", "Recent files", "rf "),
                ("vc <keyword>", "VS Code projects", "vc "),
                ("yt / gh / gg <keyword>", "YouTube / GitHub / Google search", "gg "),
                ("ai <prompt>", "AI generate small text/code", "ai "),
                ("cfg", "Settings: API key / model", "cfg"),
                ("<url>?a=1&b=2", "Open URL, edit query params below", ""),
                ("lock / sleep / restart", "System commands", ""),
            ]
            let shown = kw.isEmpty ? commands : commands.filter {
                $0.0.lowercased().contains(kw) || $0.1.lowercased().contains(kw)
            }
            items = shown.map { cmd in
                Item(title: cmd.0, subtitle: cmd.1) { [weak self] in
                    guard !cmd.2.isEmpty else { return }
                    DispatchQueue.main.async {
                        self?.showPanel()
                        self?.field.stringValue = cmd.2
                        self?.update(query: cmd.2)
                    }
                }
            }
            reload(); return
        }
        if q.lowercased() == "j" || q.lowercased().hasPrefix("j ") ||
           q.lowercased() == "todo" || q.lowercased().hasPrefix("todo ") {
            let isTodo = q.lowercased().hasPrefix("todo")
            let rest = String(q.dropFirst(isTodo ? 4 : 1)).trimmingCharacters(in: .whitespaces)
            let matchesKind: (JNote) -> Bool = { ($0.kind == "todo") == isTodo }
            if rest.lowercased() == "clear" && !isTodo {
                let count = loadJNotes().count
                items = [Item(title: "Clear all notes (\(count))", subtitle: "Move to trash, kept for 7 days") { [weak self] in
                    guard let self else { return }
                    let fmt = ISO8601DateFormatter()
                    var trash = self.loadJNotes(trash: true)
                    trash = self.loadJNotes().map { var n = $0; n.deletedAt = fmt.string(from: Date()); return n } + trash
                    self.saveJNotes(trash, trash: true)
                    self.saveJNotes([])
                }]
            } else if rest.lowercased() == "trash" && !isTodo {
                let trash = loadJNotes(trash: true)
                items = trash.isEmpty
                    ? [Item(title: "Trash is empty", subtitle: "Cleared notes stay here for 7 days", action: {})]
                    : trash.prefix(30).map { note in
                        Item(title: note.text, subtitle: "Trash · " + jNoteSubtitle(note)) { [weak self] in
                            self?.copyToClipboard(note.text)
                        }
                    }
            } else if rest.isEmpty {
                let notes = loadJNotes().filter(matchesKind)
                let empty = isTodo
                    ? Item(title: "Type todo <text> to start", subtitle: "e.g. todo review the draft", action: {})
                    : Item(title: "Type j <note> to start", subtitle: "e.g. j login failure may be cookie SameSite config", action: {})
                items = notes.isEmpty
                    ? [empty]
                    : notes.prefix(30).map { note in
                        Item(title: note.text, subtitle: jNoteSubtitle(note)) { [weak self] in
                            self?.copyToClipboard(note.text)
                        }
                    }
            } else {
                let kind = isTodo ? "todo" : "note"
                let appName = previousApp?.localizedName ?? ""
                var rows: [Item] = [Item(title: "Save: \(rest)",
                                         subtitle: "\(kind) · timestamp auto-saved\(appName.isEmpty ? "" : " · " + appName)") { [weak self] in
                    self?.addJNote(text: rest, kind: kind)
                }]
                let kw = rest.lowercased()
                let hits = loadJNotes().filter { matchesKind($0) && $0.text.lowercased().contains(kw) }
                for note in hits.prefix(20) {
                    rows.append(Item(title: note.text, subtitle: jNoteSubtitle(note)) { [weak self] in
                        self?.copyToClipboard(note.text)
                    })
                }
                items = rows
            }
            reload(); return
        }
        if q.lowercased() == "coffee" || q.lowercased().hasPrefix("coffee ") {
            let arg = String(q.dropFirst(6)).trimmingCharacters(in: .whitespaces).lowercased()
            if arg == "off" || arg == "stop" {
                items = [Item(title: "Coffee 关", subtitle: "kill caffeinate") { [weak self] in
                    self?.coffeeProcess?.terminate()
                    self?.coffeeProcess = nil
                    self?.coffeeUntil = nil
                }]
            } else if !arg.isEmpty && arg != "inf" && arg != "0" && Int(arg) == nil {
                items = [Item(title: "coffee 30 / coffee 无限 / coffee off", subtitle: "caffeinate -dim [-t 秒]", action: {})]
            } else {
                let minutes = Int(arg)
                let infinite = arg.isEmpty || arg == "inf" || arg == "0"
                let cmd = infinite ? "caffeinate -dim" : "caffeinate -dim -t \((minutes ?? 30) * 60)"
                let title = infinite ? "Coffee 无限（不休眠）" : "Coffee \(minutes ?? 30) 分钟"
                items = [Item(title: title, subtitle: cmd) { [weak self] in
                    guard let self else { return }
                    self.coffeeProcess?.terminate()
                    let proc = Process()
                    proc.executableURL = URL(fileURLWithPath: "/usr/bin/caffeinate")
                    proc.arguments = infinite ? ["-dim"] : ["-dim", "-t", String((minutes ?? 30) * 60)]
                    try? proc.run()
                    self.coffeeProcess = proc
                    self.coffeeUntil = infinite ? nil : Date().addingTimeInterval(Double((minutes ?? 30) * 60))
                }]
                if let until = coffeeUntil, until > Date(), coffeeProcess?.isRunning == true {
                    let remain = Int(until.timeIntervalSinceNow / 60)
                    items.append(Item(title: "Coffee 还剩约 \(remain) 分钟", subtitle: "coffee off 可关", action: {}))
                } else if coffeeProcess?.isRunning == true {
                    items.append(Item(title: "Coffee 无限运行中", subtitle: "coffee off 可关", action: {}))
                }
            }
            reload(); return
        }
        if q == "cfg" || q == "/cfg" {
            items = [Item(title: "Launcher 设置", subtitle: "回车打开配置（API key / 模型）") { [weak self] in self?.openConfig() }]
            reload(); return
        }
        if q == "ai --clear" || q == "/ai --clear" {
            items = [Item(title: "Clear all AI history", subtitle: "回车清空全部 AI 记录") { [weak self] in
                self?.saveAIHistory([])
            }]
            reload(); return
        }
        if q == "ai" || q == "/ai" {
            let hist = loadAIHistory()
            items = hist.map { e in
                Item(title: e.prompt, subtitle: String(e.result.prefix(80)).replacingOccurrences(of: "\n", with: " "),
                     preview: e.result) { [weak self] in
                    self?.copyToClipboard(e.result)
                }
            }
            if items.isEmpty {
                items = [Item(title: "还没有 AI 记录", subtitle: "ai 后面跟问题生成", action: {})]
            }
            reload(); return
        }
        if q.hasPrefix("ai ") || q.hasPrefix("/ai ") {
            let prompt = String(q.dropFirst(q.hasPrefix("/ai ") ? 4 : 3))
            if (aiResult.isEmpty && !aiLoading) || prompt != aiPrompt {
                items = [Item(title: "AI 生成: " + prompt, subtitle: "回车生成") { [weak self] in self?.runAI(prompt: prompt) }]
            } else {
                let result = aiResult
                items = [Item(title: String(result.prefix(80)).replacingOccurrences(of: "\n", with: " "),
                              subtitle: aiLoading ? "生成中…" : "回车复制结果") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(result, forType: .string)
                }]
            }
            reload(); return
        }
        if snippetMode {
            let kw = q.lowercased()
            if kw == "recovery" || kw.hasPrefix("recovery ") {
                let trash = loadTrash()
                items = trash.map { t in
                    let days = max(0, 30 - Int((Date().timeIntervalSince1970 - t.deletedAt) / 86400))
                    return Item(title: t.name,
                                subtitle: "已删除 · 还可恢复 \(days) 天 · 回车恢复") { [weak self] in
                        guard let self else { return }
                        var list = self.loadSnippets()
                        list.insert(Snippet(name: t.name, content: t.content), at: 0)
                        self.saveSnippets(list)
                        var tr = self.loadTrash()
                        tr.removeAll { $0.name == t.name && $0.deletedAt == t.deletedAt }
                        self.saveTrash(tr)
                    }
                }
                if items.isEmpty {
                    items = [Item(title: "回收站是空的", subtitle: "删除的 snippet 在这里保留 30 天", action: {})]
                }
                table.reloadData()
                table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
                return
            }
            let all = loadSnippets()
            let filtered = kw.isEmpty ? all : all.filter {
                fuzzyScore(query: kw, target: ($0.name + " " + $0.content).lowercased()) != nil
            }
            items = filtered.prefix(30).map { snip in
                Item(title: snip.name, subtitle: String(snip.content.prefix(80)).replacingOccurrences(of: "\n", with: " ") + " · 回车复制") { [weak self] in
                    self?.copyToClipboard(snip.content)
                }
            }
            if items.isEmpty {
                items = [Item(title: "没有 snippet", subtitle: "Cmd+N 新建 · Control+Shift+Y 捕获选中文字", action: {})]
            }
            table.reloadData()
            table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
            return
        }
        if q.lowercased() == "lo" || q.lowercased().hasPrefix("lo ") {
            let kw = String(q.dropFirst(2)).trimmingCharacters(in: .whitespaces).lowercased()
            let templates = loadLayouts().filter { kw.isEmpty || $0.name.lowercased().contains(kw) }
            items = templates.map { t in
                Item(title: "布局 \(t.name)", subtitle: t.layout.map { $0.app }.joined(separator: " | ")) { [weak self] in
                    self?.applyLayout(t)
                }
            }
            if items.isEmpty {
                items = [Item(title: "没有模板", subtitle: "编辑 ~/Desktop/repo/launcher/layouts.json", action: {})]
            }
            table.reloadData()
            table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
            return
        }

        if q.lowercased() == "pq" || q.lowercased().hasPrefix("pq ") {
            let numStr = String(q.dropFirst(2)).trimmingCharacters(in: .whitespaces)
            let n = Int(numStr) ?? 10
            let recent = Array(clipboardHistory.prefix(n).reversed())
            items = [Item(title: "顺序粘贴最近 \(recent.count) 条", subtitle: "回车开始，之后每次 Cmd+V 粘下一条，复制新内容自动取消") { [weak self] in
                self?.armPasteQueue(recent)
            }]
            // Preview rows: Enter on a row removes it from the queue.
            for (i, entry) in recent.enumerated() {
                let preview = String(entry.prefix(60)).replacingOccurrences(of: "\n", with: " ")
                items.append(Item(title: "\(i + 1). \(preview)", subtitle: "回车从队列删除这一条") { [weak self] in
                    guard let self else { return }
                    var q = recent
                    q.remove(at: i)
                    self.armPasteQueue(q)
                })
            }
            table.reloadData()
            table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
            return
        }

        if q.lowercased() == "ss" {
            showAgentStatus(query: q)
            return
        }
        if q.lowercased() == "quit" || q.lowercased().hasPrefix("quit ") {
            let kw = String(q.dropFirst(4)).trimmingCharacters(in: .whitespaces).lowercased()
            let running = NSWorkspace.shared.runningApplications.filter {
                $0.activationPolicy == .regular &&
                $0.bundleIdentifier != Bundle.main.bundleIdentifier &&
                (kw.isEmpty || ($0.localizedName ?? "").lowercased().contains(kw))
            }
            items = running.map { app in
                Item(title: "Quit \(app.localizedName ?? "?")", subtitle: "回车关闭这个 app") {
                    app.terminate()
                }
            }
            if items.isEmpty {
                items = [Item(title: "没有匹配的运行中 app", subtitle: "quit 后面跟 app 名", action: {})]
            }
            reload(); return
        }
        if q.lowercased() == "po" || q.lowercased().hasPrefix("po ") {
            let numStr = String(q.dropFirst(2)).trimmingCharacters(in: .whitespaces)
            let targetIdx = Int(numStr)
            items = [Item(title: targetIdx.map { "传送到第 \($0) 块屏幕" } ?? "传送到下一块屏幕",
                          subtitle: NSScreen.screens.enumerated().map { "\($0.offset + 1): \(Int($0.element.frame.width))x\(Int($0.element.frame.height))" }.joined(separator: "  ")) { [weak self] in
                self?.portalCurrent(targetIndex: targetIdx)
            }]
            table.reloadData()
            table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
            return
        }

        if q.lowercased() == "/m" || q.lowercased().hasPrefix("/m ") {
            let dir = String(q.dropFirst(2)).trimmingCharacters(in: .whitespaces).lowercased()
            let map: [String: (String, String)] = ["h": ("贴左", "left"), "l": ("贴右", "right"),
                                                   "k": ("上半", "top"), "j": ("下半", "bottom"),
                                                   "h3": ("左三分之一", "left3"), "l3": ("右三分之一", "right3"),
                                                   "c3": ("中三分之一", "center3"), "c": ("居中一半", "center"), "f": ("全屏", "full")]
            if let (name, side) = map[dir] {
                items = [Item(title: "窗口\(name)", subtitle: "/m \(dir)") { [weak self] in self?.tileCurrent(side) }]
            } else {
                items = map.sorted { $0.key < $1.key }.map { key, val in
                    Item(title: "/m \(key) 窗口\(val.0)", subtitle: "Vim 方向") { [weak self] in self?.tileCurrent(val.1) }
                }
            }
            table.reloadData()
            table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
            return
        }

        if q.lowercased() == "wi" || q.lowercased().hasPrefix("wi ") {
            let kw = String(q.dropFirst(2)).trimmingCharacters(in: .whitespaces).lowercased()
            var wins: [(app: NSRunningApplication, window: AXUIElement, title: String)] = []
            for app in NSWorkspace.shared.runningApplications where app.activationPolicy == .regular {
                let axApp = AXUIElementCreateApplication(app.processIdentifier)
                var value: CFTypeRef?
                guard AXUIElementCopyAttributeValue(axApp, kAXWindowsAttribute as CFString, &value) == .success,
                      let windows = value as? [AXUIElement] else { continue }
                for w in windows {
                    var t: CFTypeRef?
                    AXUIElementCopyAttributeValue(w, kAXTitleAttribute as CFString, &t)
                    let title = (t as? String) ?? ""
                    if title.isEmpty { continue }
                    wins.append((app, w, title))
                }
            }
            let filtered = kw.isEmpty ? wins : wins.filter {
                fuzzyScore(query: kw, target: ($0.title + " " + ($0.app.localizedName ?? "")).lowercased()) != nil
            }
            items = filtered.prefix(30).map { entry in
                Item(title: "\(entry.app.localizedName ?? "") - \(entry.title)",
                     subtitle: "回车切换到这个窗口", opensDestination: true) {
                    AXUIElementSetAttributeValue(entry.window, kAXMinimizedAttribute as CFString, kCFBooleanFalse)
                    entry.app.activate()
                    AXUIElementPerformAction(entry.window, kAXRaiseAction as CFString)
                    AXUIElementSetAttributeValue(entry.window, kAXMainAttribute as CFString, kCFBooleanTrue)
                }
            }
            if items.isEmpty { items = [Item(title: "没找到窗口", subtitle: "wi + 标题关键词", action: {})] }
            table.reloadData()
            table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
            return
        }

        if q.lowercased() == "rf" || q.lowercased().hasPrefix("rf ") {
            let kw = String(q.dropFirst(2)).trimmingCharacters(in: .whitespaces).lowercased()
            let query = NSMetadataQuery()
            query.predicate = NSPredicate(format: "kMDItemLastUsedDate >= %@", Date(timeIntervalSinceNow: -14*24*3600) as NSDate)
            query.searchScopes = [NSMetadataQueryUserHomeScope]
            query.sortDescriptors = [NSSortDescriptor(key: "kMDItemLastUsedDate", ascending: false)]
            query.start()
            // Wait briefly for results (metadata query is async; poll runloop).
            let deadline = Date(timeIntervalSinceNow: 0.6)
            while query.isGathering && Date() < deadline {
                RunLoop.current.run(mode: .default, before: Date(timeIntervalSinceNow: 0.05))
            }
            query.disableUpdates()
            var files: [(name: String, path: String)] = []
            for i in 0..<min(query.resultCount, 200) {
                guard let item = query.result(at: i) as? NSMetadataItem,
                      let path = item.value(forAttribute: "kMDItemPath") as? String,
                      let name = item.value(forAttribute: "kMDItemDisplayName") as? String else { continue }
                if path.contains("/Library/") || path.contains("/.Trash/") { continue }
                var isDir: ObjCBool = false
                FileManager.default.fileExists(atPath: path, isDirectory: &isDir)
                if isDir.boolValue { continue }
                files.append((name, path))
                if files.count >= 50 { break }
            }
            query.stop()
            let filtered = kw.isEmpty ? files : files.filter {
                fuzzyScore(query: kw, target: $0.name.lowercased()) != nil
            }
            items = filtered.prefix(30).map { f in
                Item(title: f.name, subtitle: f.path) {
                    NSWorkspace.shared.open(URL(fileURLWithPath: f.path))
                }
            }
            if items.isEmpty { items = [Item(title: "没找到最近文件", subtitle: "rf + 关键词", action: {})] }
            table.reloadData()
            table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
            return
        }

        if q.lowercased() == "port" || q.lowercased().hasPrefix("port ") {
            let rest = String(q.dropFirst(4)).trimmingCharacters(in: .whitespaces)
            let wantKill = rest.lowercased().hasSuffix(" kill")
            let numStr = wantKill ? String(rest.dropLast(5)).trimmingCharacters(in: .whitespaces) : rest
            if let port = Int(numStr) {
                let task = Process()
                task.executableURL = URL(fileURLWithPath: "/usr/sbin/lsof")
                task.arguments = ["-nP", "-iTCP:\(port)", "-sTCP:LISTEN"]
                let pipe = Pipe(); task.standardOutput = pipe
                try? task.run(); task.waitUntilExit()
                let out = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
                let lines = out.split(separator: "\n").dropFirst()
                if lines.isEmpty {
                    items = [Item(title: "端口 \(port) 没人占", subtitle: "空闲", action: {})]
                } else {
                    items = lines.map { line in
                        let parts = line.split(separator: " ", omittingEmptySubsequences: true)
                        let proc = parts.first.map(String.init) ?? "?"
                        let pid = parts.count > 1 ? String(parts[1]) : "?"
                        return Item(title: "\(proc) (PID \(pid)) 占着 \(port)",
                                    subtitle: wantKill ? "回车杀掉这个进程" : "要杀在后面加 kill") {
                            if wantKill, let pidInt = Int32(pid) { kill(pidInt, SIGTERM) }
                        }
                    }
                }
            } else {
                items = [Item(title: "port + 端口号", subtitle: "例如 port 3000", action: {})]
            }
            table.reloadData()
            table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
            return
        }

        if q.lowercased() == "mp" || q.lowercased().hasPrefix("mp ") {
            let numStr = String(q.dropFirst(2)).trimmingCharacters(in: .whitespaces)
            let targetIdx = Int(numStr)
            items = [Item(title: targetIdx.map { "鼠标跳到第 \($0) 块屏幕" } ?? "鼠标跳到下一块屏幕",
                          subtitle: NSScreen.screens.enumerated().map { "\($0.offset + 1): \(Int($0.element.frame.width))x\(Int($0.element.frame.height))" }.joined(separator: "  ")) {
                let screens = NSScreen.screens
                guard screens.count > 1 else { return }
                let target: NSScreen
                if let idx = targetIdx, idx >= 1, idx <= screens.count {
                    target = screens[idx - 1]
                } else {
                    let mouse = NSEvent.mouseLocation
                    let cur = screens.firstIndex(where: { $0.frame.contains(mouse) }) ?? 0
                    target = screens[(cur + 1) % screens.count]
                }
                let center = CGPoint(x: target.frame.midX, y: target.frame.midY)
                // CGWarpMouseCursorPosition uses top-left origin of primary screen.
                let primaryH = screens[0].frame.height
                CGWarpMouseCursorPosition(CGPoint(x: center.x, y: primaryH - center.y))
            }]
            table.reloadData()
            table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
            return
        }

        if q.lowercased() == "vc" || q.lowercased().hasPrefix("vc ") {
            let kw = String(q.dropFirst(2)).trimmingCharacters(in: .whitespaces).lowercased()
            // VS Code recent workspaces from storage.json
            let storagePath = NSHomeDirectory() + "/Library/Application Support/Code/User/globalStorage/storage.json"
            var projects: [(name: String, path: String)] = []
            if let data = try? Data(contentsOf: URL(fileURLWithPath: storagePath)),
               let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let profile = json["profileAssociations"] as? [String: Any],
               let workspaces = profile["workspaces"] as? [String: Any] {
                for key in workspaces.keys {
                    var path = key
                    if path.hasPrefix("file://") {
                        path = URL(string: path)?.path ?? path
                    }
                    let name = (path as NSString).lastPathComponent
                    if !name.isEmpty { projects.append((name, path)) }
                }
            }
            // Fallback: scan ~/Desktop/repo
            if projects.isEmpty {
                let repoDir = NSHomeDirectory() + "/Desktop/repo"
                if let dirs = try? FileManager.default.contentsOfDirectory(atPath: repoDir) {
                    projects = dirs.map { ($0, repoDir + "/" + $0) }
                }
            }
            let filtered = kw.isEmpty ? projects : projects.filter {
                fuzzyScore(query: kw, target: $0.name.lowercased()) != nil
            }
            items = filtered.prefix(30).map { proj in
                Item(title: proj.name, subtitle: proj.path) {
                    let task = Process()
                    task.executableURL = URL(fileURLWithPath: "/usr/bin/open")
                    task.arguments = ["-a", "Visual Studio Code", proj.path]
                    try? task.run()
                }
            }
            if items.isEmpty { items = [Item(title: "没找到项目", subtitle: "vc + 项目名", action: {})] }
            table.reloadData()
            table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
            return
        }

        if chromeTabQuery {
            showChromeTabs(query: q)
            return
        }

        // Quicklinks: yt / gh / gg + space + keyword
        let quicklinks: [(String, String, String)] = [
            ("yt", "YouTube 搜索", "https://www.youtube.com/results?search_query="),
            ("gh", "GitHub 搜索", "https://github.com/search?q="),
            ("gg", "Google 搜索", "https://www.google.com/search?q="),
        ]
        for (prefix, name, base) in quicklinks where q.lowercased().hasPrefix(prefix + " ") {
            let kw = String(q.dropFirst(prefix.count + 1))
            if !kw.isEmpty {
                let encoded = kw.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? kw
                items = [Item(title: "\(name)：\(kw)", subtitle: "回车用默认浏览器打开") {
                    if let url = URL(string: base + encoded) { NSWorkspace.shared.open(url) }
                }]
                table.reloadData()
                table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
                return
            }
        }

        if q.lowercased() == "/c" || q.lowercased().hasPrefix("/c ") {
            let kw = String(q.dropFirst(2)).trimmingCharacters(in: .whitespaces).lowercased()
            let matched = kw.isEmpty ? clipboardHistory :
                clipboardHistory.filter { $0.lowercased().contains(kw) }
            items = matched.map { text in
                let oneLine = text.replacingOccurrences(of: "\n", with: " ")
                return Item(title: String(oneLine.prefix(80)),
                            subtitle: "回车复制 · \(text.count) 字符") { [weak self] in
                    self?.copyToClipboard(text)
                }
            }
            if items.isEmpty {
                items = [Item(title: "剪贴板历史是空的", subtitle: "复制点东西再来（Launcher 重启后历史清空）", action: {})]
            }
            table.reloadData()
            table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
            return
        }

        if q.lowercased() == "/b" || q.lowercased().hasPrefix("/b ") {
            let kw = String(q.dropFirst(2)).trimmingCharacters(in: .whitespaces).lowercased()
            loadBookmarks()
            let matched: [(title: String, url: String)]
            if kw.isEmpty {
                matched = Array(bookmarks.prefix(30))
            } else {
                matched = bookmarks.compactMap { bm -> (bm: (title: String, url: String), score: Int)? in
                    let s1 = fuzzyScore(query: kw, target: bm.title.lowercased())
                    let s2 = fuzzyScore(query: kw, target: bm.url.lowercased()).map { $0 - 5 }
                    guard let score = [s1, s2].compactMap({ $0 }).max() else { return nil }
                    return (bm, score)
                }.sorted { $0.score > $1.score }.prefix(30).map { $0.bm }
            }
            items = matched.map { bm in
                Item(title: bm.title.isEmpty ? bm.url : bm.title, subtitle: bm.url) {
                    if let u = URL(string: bm.url) { NSWorkspace.shared.open(u) }
                }
            }
            if items.isEmpty {
                items = [Item(title: "没找到书签", subtitle: bookmarks.isEmpty ? "Chrome 书签文件读不到" : "换个关键词", action: {})]
            }
            table.reloadData()
            table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
            return
        }

        if q.lowercased().hasPrefix("tr ") {
            let text = String(q.dropFirst(3)).trimmingCharacters(in: .whitespaces)
            if let cached = translateCache[text] {
                items = [Item(title: cached.translated, subtitle: "\(cached.source) · 回车复制译文") { [weak self] in
                    self?.copyToClipboard(cached.translated)
                }]
                table.reloadData()
                table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
                return
            }
            items = [Item(title: "翻译中…", subtitle: text, action: {})]
            table.reloadData()
            debounceTimer?.invalidate()
            if !text.isEmpty {
                let querySnapshot = q
                debounceTimer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: false) { [weak self] _ in
                    guard let self, self.lastQuery == querySnapshot else { return }
                    self.translate(text, query: querySnapshot)
                }
            }
            return
        }

        var result: [Item] = []
        if let url = detectURL(q) {
            result.append(Item(title: "打开 \(url.absoluteString)", subtitle: "回车用默认浏览器打开") {
                NSWorkspace.shared.open(url)
            })
            // URL query params expanded below: edit them, then jump to the rebuilt URL.
            if let comps = URLComponents(url: url, resolvingAgainstBaseURL: false),
               let params = comps.queryItems, !params.isEmpty {
                result.append(Item(title: "编辑 query 参数（\(params.count) 个）", subtitle: "改完点 Open 跳转") { [weak self] in
                    DispatchQueue.main.async { self?.openURLEditor(url: url, focusIndex: nil) }
                })
                for (i, param) in params.enumerated() {
                    result.append(Item(title: "\(param.name) = \(param.value ?? "")",
                                       subtitle: "query 参数 · 回车编辑这一项") { [weak self] in
                        DispatchQueue.main.async { self?.openURLEditor(url: url, focusIndex: i) }
                    })
                }
            }
        }
        if let calc = calculate(q) {
            result.append(Item(title: "= \(calc)", subtitle: "回车复制结果") { [weak self] in
                self?.copyToClipboard(calc)
            })
        }
        // "codex /m h" -> open app + tile its window. Known prefixes excluded.
        var moveSide: String? = nil
        var appQuery = q
        let knownPrefixes = ["tr ", "yt ", "gh ", "gg ", "lo ", "pq", "po", "/b", "/c", "/m"]
        if let range = q.lowercased().range(of: " /m "),
           !knownPrefixes.contains(where: { q.lowercased().hasPrefix($0) }) {
            let dir = String(q[range.upperBound...]).trimmingCharacters(in: .whitespaces).lowercased()
            let sideMap = ["h": "left", "l": "right", "k": "top", "j": "bottom",
                           "h3": "left3", "l3": "right3", "c3": "center3", "c": "center", "f": "full"]
            if let side = sideMap[dir] {
                moveSide = side
                appQuery = String(q[..<range.lowerBound])
            }
        }
        let lower = appQuery.lowercased()
        let matched: [(name: String, path: String, keywords: String)]
        if lower.isEmpty {
            let runningPaths = Set(NSWorkspace.shared.runningApplications.compactMap { $0.bundleURL?.path })
            matched = Array(apps.sorted {
                let a = (usageCounts[$0.path] ?? 0) + (runningPaths.contains($0.path) ? 1000 : 0)
                let b = (usageCounts[$1.path] ?? 0) + (runningPaths.contains($1.path) ? 1000 : 0)
                return a != b ? a > b : $0.name.lowercased() < $1.name.lowercased()
            }.prefix(30))
        } else {
            matched = apps.compactMap { app -> (app: (name: String, path: String, keywords: String), score: Int)? in
                let nameScore = fuzzyScore(query: lower, target: app.name.lowercased())
                let kwScore = app.keywords.isEmpty ? nil :
                    fuzzyScore(query: lower, target: app.keywords).map { $0 - 5 }
                guard let score = [nameScore, kwScore].compactMap({ $0 }).max() else { return nil }
                return (app, score)
            }.sorted { ($0.score + min(usageCounts[$0.app.path] ?? 0, 20)) > ($1.score + min(usageCounts[$1.app.path] ?? 0, 20)) }.prefix(30).map { $0.app }
        }
        for app in matched {
            result.append(Item(title: app.name + (moveSide != nil ? " + 移动窗口" : ""), subtitle: app.path) { [weak self] in
                self?.recordUse(app.path)
                NSWorkspace.shared.open(URL(fileURLWithPath: app.path))
                if let side = moveSide { self?.tileApp(path: app.path, side: side) }
            })
        }
        if !lower.isEmpty {
            for cmd in systemCommands {
                if fuzzyScore(query: lower, target: cmd.keywords) != nil {
                    result.append(Item(title: cmd.title, subtitle: cmd.subtitle, action: cmd.action))
                }
            }
        }
        if result.isEmpty {
            result = [Item(title: "没找到", subtitle: "试试 tr + 文字翻译，或输入算式", action: {})]
        }
        items = result
        table.reloadData()
        if !items.isEmpty { table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false) }
    }

    // Subsequence fuzzy match: chars must appear in order.
    // Score: consecutive matches and word-start matches rank higher.
    func fuzzyScore(query: String, target: String) -> Int? {
        let q = Array(query), t = Array(target)
        var qi = 0, score = 0, lastMatch = -2
        for (ti, ch) in t.enumerated() {
            guard qi < q.count else { break }
            if ch == q[qi] {
                score += 10
                if ti == lastMatch + 1 { score += 15 }              // consecutive
                if ti == 0 || t[ti - 1] == " " || t[ti - 1] == "-" { score += 20 }  // word start
                lastMatch = ti
                qi += 1
            }
        }
        guard qi == q.count else { return nil }
        return score - t.count  // shorter names rank higher
    }

    // Clipboard history: poll changeCount every 0.5s, keep last 50 texts
    // in memory only. Skips concealed content (password managers mark it
    // org.nspasteboard.ConcealedType).
    // pq: put first item on clipboard; each Cmd+V advances to the next.
    func armPasteQueue(_ queue: [String]) {
        pasteQueue = queue
        pasteQueueIndex = 0
        advancePasteQueue()
    }
    func advancePasteQueue() {
        guard pasteQueueIndex < pasteQueue.count else { pasteQueue = []; pasteQueueIndex = 0; return }
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(pasteQueue[pasteQueueIndex], forType: .string)
        lastChangeCount = pb.changeCount
        pasteQueueIndex += 1
    }
    func installPasteQueueMonitor() {
        NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, !self.pasteQueue.isEmpty,
                  event.modifierFlags.contains(.command),
                  event.charactersIgnoringModifiers?.lowercased() == "v" else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { self.advancePasteQueue() }
        }
    }

    func startClipboardWatcher() {
        installPasteQueueMonitor()
        Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            guard let self else { return }
            let pb = NSPasteboard.general
            guard pb.changeCount != self.lastChangeCount else { return }
            self.lastChangeCount = pb.changeCount
            if !self.pasteQueue.isEmpty { self.pasteQueue = []; self.pasteQueueIndex = 0 }
            let types = pb.types?.map { $0.rawValue } ?? []
            if types.contains("org.nspasteboard.ConcealedType") { return }
            guard let text = pb.string(forType: .string),
                  !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  text.count <= 10000 else { return }
            self.clipboardHistory.removeAll { $0 == text }
            self.clipboardHistory.insert(text, at: 0)
            if self.clipboardHistory.count > 50 {
                self.clipboardHistory = Array(self.clipboardHistory.prefix(50))
            }
        }
    }

    func visibleWindows() -> [AXUIElement] {
        var result: [AXUIElement] = []
        for app in NSWorkspace.shared.runningApplications where app.activationPolicy == .regular {
            if app.bundleIdentifier == Bundle.main.bundleIdentifier { continue }
            let axApp = AXUIElementCreateApplication(app.processIdentifier)
            var value: CFTypeRef?
            if AXUIElementCopyAttributeValue(axApp, kAXWindowsAttribute as CFString, &value) == .success,
               let windows = value as? [AXUIElement] {
                for w in windows {
                    var minVal: CFTypeRef?
                    AXUIElementCopyAttributeValue(w, kAXMinimizedAttribute as CFString, &minVal)
                    if (minVal as? Bool) != true { result.append(w) }
                }
            }
        }
        return result
    }
    func setWindow(_ w: AXUIElement, frame: NSRect, screen: NSScreen) {
        // AX coords top-left origin
        var pos = CGPoint(x: frame.minX, y: screen.frame.height - frame.maxY)
        var size = CGSize(width: frame.width, height: frame.height)
        if let pv = AXValueCreate(.cgPoint, &pos) {
            AXUIElementSetAttributeValue(w, kAXPositionAttribute as CFString, pv)
        }
        if let sv = AXValueCreate(.cgSize, &size) {
            AXUIElementSetAttributeValue(w, kAXSizeAttribute as CFString, sv)
        }
    }
    func tile(count: Int) {
        guard let screen = NSScreen.main else { return }
        let area = screen.visibleFrame
        let windows = Array(visibleWindows().prefix(count))
        guard !windows.isEmpty else { return }
        let frames: [NSRect]
        switch count {
        case 2:
            frames = [NSRect(x: area.minX, y: area.minY, width: area.width/2, height: area.height),
                      NSRect(x: area.midX, y: area.minY, width: area.width/2, height: area.height)]
        case 3: // 1 left + 2 right stacked
            frames = [NSRect(x: area.minX, y: area.minY, width: area.width/2, height: area.height),
                      NSRect(x: area.midX, y: area.midY, width: area.width/2, height: area.height/2),
                      NSRect(x: area.midX, y: area.minY, width: area.width/2, height: area.height/2)]
        default: // 4 grid
            frames = [NSRect(x: area.minX, y: area.midY, width: area.width/2, height: area.height/2),
                      NSRect(x: area.midX, y: area.midY, width: area.width/2, height: area.height/2),
                      NSRect(x: area.minX, y: area.minY, width: area.width/2, height: area.height/2),
                      NSRect(x: area.midX, y: area.minY, width: area.width/2, height: area.height/2)]
        }
        for (w, f) in zip(windows, frames) { setWindow(w, frame: f, screen: screen) }
    }
    func portalCurrent(targetIndex: Int? = nil) {
        guard NSScreen.screens.count > 1, let prev = previousApp else { return }
        let axApp = AXUIElementCreateApplication(prev.processIdentifier)
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(axApp, kAXFocusedWindowAttribute as CFString, &value) == .success,
              let w = value as! AXUIElement? else { return }
        var posVal: CFTypeRef?; var sizeVal: CFTypeRef?
        AXUIElementCopyAttributeValue(w, kAXPositionAttribute as CFString, &posVal)
        AXUIElementCopyAttributeValue(w, kAXSizeAttribute as CFString, &sizeVal)
        var pos = CGPoint.zero; var size = CGSize.zero
        if let pv = posVal { AXValueGetValue(pv as! AXValue, .cgPoint, &pos) }
        if let sv = sizeVal { AXValueGetValue(sv as! AXValue, .cgSize, &size) }
        // AX top-left -> Cocoa bottom-left (primary screen height)
        let primaryH = NSScreen.screens[0].frame.height
        let cocoaRect = NSRect(x: pos.x, y: primaryH - pos.y - size.height, width: size.width, height: size.height)
        guard let current = NSScreen.screens.first(where: { $0.frame.intersects(cocoaRect) }) else { return }
        let target: NSScreen
        if let idx = targetIndex, idx >= 1, idx <= NSScreen.screens.count {
            target = NSScreen.screens[idx - 1]
        } else if let curIdx = NSScreen.screens.firstIndex(of: current) {
            target = NSScreen.screens[(curIdx + 1) % NSScreen.screens.count]
        } else { return }
        let ca = current.visibleFrame, ta = target.visibleFrame
        let relX = (cocoaRect.minX - ca.minX) / ca.width
        let relY = (cocoaRect.minY - ca.minY) / ca.height
        let relW = cocoaRect.width / ca.width
        let relH = cocoaRect.height / ca.height
        let frame = NSRect(x: ta.minX + relX * ta.width, y: ta.minY + relY * ta.height,
                           width: relW * ta.width, height: relH * ta.height)
        setWindow(w, frame: frame, screen: target)
    }
    func tileApp(path: String, side: String) {
        let name = ((path as NSString).lastPathComponent as NSString).deletingPathExtension
        // Wait for the app's window (up to ~5s), locked to this app only.
        var attempts = 0
        func tryTile() {
            attempts += 1
            if let running = NSWorkspace.shared.runningApplications.first(where: {
                ($0.localizedName ?? "").lowercased() == name.lowercased()
            }) {
                let axApp = AXUIElementCreateApplication(running.processIdentifier)
                var value: CFTypeRef?
                if AXUIElementCopyAttributeValue(axApp, kAXWindowsAttribute as CFString, &value) == .success,
                   let windows = value as? [AXUIElement], let w = windows.first,
                   let screen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? NSScreen.main {
                    let area = screen.visibleFrame
                    let frame: NSRect
                    switch side {
                    case "left": frame = NSRect(x: area.minX, y: area.minY, width: area.width/2, height: area.height)
                    case "right": frame = NSRect(x: area.midX, y: area.minY, width: area.width/2, height: area.height)
                    case "top": frame = NSRect(x: area.minX, y: area.midY, width: area.width, height: area.height/2)
                    case "bottom": frame = NSRect(x: area.minX, y: area.minY, width: area.width, height: area.height/2)
                    case "left3": frame = NSRect(x: area.minX, y: area.minY, width: area.width/3, height: area.height)
                    case "right3": frame = NSRect(x: area.minX + area.width*2/3, y: area.minY, width: area.width/3, height: area.height)
                    case "center3": frame = NSRect(x: area.minX + area.width/3, y: area.minY, width: area.width/3, height: area.height)
                    case "center": frame = NSRect(x: area.minX + area.width/4, y: area.minY, width: area.width/2, height: area.height)
                    default: frame = area
                    }
                    running.activate()
                    setWindow(w, frame: frame, screen: screen)
                    return
                }
            }
            if attempts < 25 { DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { tryTile() } }
        }
        tryTile()
    }
    func tileCurrent(_ side: String) {
        guard let screen = NSScreen.main, let prev = previousApp else { return }
        let area = screen.visibleFrame
        let axApp = AXUIElementCreateApplication(prev.processIdentifier)
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(axApp, kAXFocusedWindowAttribute as CFString, &value) == .success,
              let w = value as! AXUIElement? else { return }
        let frame: NSRect
        switch side {
        case "left": frame = NSRect(x: area.minX, y: area.minY, width: area.width/2, height: area.height)
        case "right": frame = NSRect(x: area.midX, y: area.minY, width: area.width/2, height: area.height)
        case "top": frame = NSRect(x: area.minX, y: area.midY, width: area.width, height: area.height/2)
        case "bottom": frame = NSRect(x: area.minX, y: area.minY, width: area.width, height: area.height/2)
        case "left3": frame = NSRect(x: area.minX, y: area.minY, width: area.width/3, height: area.height)
        case "right3": frame = NSRect(x: area.minX + area.width*2/3, y: area.minY, width: area.width/3, height: area.height)
        case "center3": frame = NSRect(x: area.minX + area.width/3, y: area.minY, width: area.width/3, height: area.height)
        case "center": frame = NSRect(x: area.minX + area.width/4, y: area.minY, width: area.width/2, height: area.height)
        default: frame = area
        }
        setWindow(w, frame: frame, screen: screen)
    }

    struct LayoutSlot: Decodable { let app: String; let x: Double; let y: Double; let w: Double; let h: Double; let screen: Int? }
    struct LayoutTemplate: Decodable { let name: String; let layout: [LayoutSlot] }
    func loadLayouts() -> [LayoutTemplate] {
        let path = NSString(string: "~/Desktop/repo/launcher/layouts.json").expandingTildeInPath
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: path)),
              let templates = try? JSONDecoder().decode([LayoutTemplate].self, from: data) else { return [] }
        return templates
    }
    func applyLayout(_ template: LayoutTemplate) {
        let mouse = NSEvent.mouseLocation
        let mouseScreen = NSScreen.screens.first { $0.frame.contains(mouse) } ?? NSScreen.main
        for slot in template.layout {
            let screen: NSScreen
            if let idx = slot.screen, idx < NSScreen.screens.count { screen = NSScreen.screens[idx] }
            else if let ms = mouseScreen { screen = ms }
            else { continue }
            let area = screen.visibleFrame
            // y in template is from top
            let frame = NSRect(x: area.minX + slot.x * area.width,
                               y: area.maxY - (slot.y + slot.h) * area.height,
                               width: slot.w * area.width, height: slot.h * area.height)
            guard let app = NSWorkspace.shared.runningApplications.first(where: {
                $0.localizedName?.lowercased() == slot.app.lowercased()
            }) else { continue }
            app.activate(options: [])
            let axApp = AXUIElementCreateApplication(app.processIdentifier)
            var value: CFTypeRef?
            if AXUIElementCopyAttributeValue(axApp, kAXWindowsAttribute as CFString, &value) == .success,
               let windows = value as? [AXUIElement], let w = windows.first {
                setWindow(w, frame: frame, screen: screen)
            }
        }
    }

    // System commands: lock / sleep / restart / shutdown / logout / empty trash.
    // Restart, shutdown and logout go through Finder, which prompts to save
    // open documents first, so a stray Enter cannot lose work silently.
    func runShell(_ path: String, _ args: [String]) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = args
        try? p.run()
    }
    func appleScript(_ src: String) {
        runShell("/usr/bin/osascript", ["-e", src])
    }
    var systemCommands: [(title: String, subtitle: String, keywords: String, action: () -> Void)] {
        [
            ("左右分屏 Tile 2", "前两个窗口左右各半", "tile2 fenping 分屏 zuoyou", { [weak self] in self?.tile(count: 2) }),
            ("左一右二 Tile 3", "左边一个，右边上下两个", "tile3 fenping 分屏", { [weak self] in self?.tile(count: 3) }),
            ("四宫格 Tile 4", "四个窗口田字格", "tile4 fenping 分屏 sigongge", { [weak self] in self?.tile(count: 4) }),
            ("窗口贴左 Left Half", "当前窗口占左半屏", "left half zuo 左半", { [weak self] in self?.tileCurrent("left") }),
            ("窗口贴右 Right Half", "当前窗口占右半屏", "right half you 右半", { [weak self] in self?.tileCurrent("right") }),
            ("窗口最大化 Maximize", "当前窗口铺满", "max maximize zuida 最大化", { [weak self] in self?.tileCurrent("max") }),
            ("窗口传送门 Portal", "当前窗口扔到另一块屏幕", "portal chuansong 传送门", { [weak self] in self?.portalCurrent() }),
            ("锁定屏幕 Lock", "立即锁屏", "lock suoping 锁屏 锁定", { [weak self] in
                self?.runShell("/usr/bin/pmset", ["displaysleepnow"])
            }),
            ("睡眠 Sleep", "让 Mac 睡眠", "sleep shuimian 睡眠 休眠", { [weak self] in
                self?.runShell("/usr/bin/pmset", ["sleepnow"])
            }),
            ("重启 Restart", "通过 Finder 重启，会提示保存", "restart reboot chongqi 重启", { [weak self] in
                self?.appleScript("tell application \"Finder\" to restart")
            }),
            ("关机 Shut Down", "通过 Finder 关机，会提示保存", "shutdown poweroff guanji 关机", { [weak self] in
                self?.appleScript("tell application \"Finder\" to shut down")
            }),
            ("注销 Log Out", "退出登录，会提示保存", "logout log out zhuxiao 注销 退出登录", { [weak self] in
                self?.appleScript("tell application \"System Events\" to log out")
            }),
            ("清空废纸篓 Empty Trash", "永久删除废纸篓内容", "empty trash qingkong 清空 废纸篓 垃圾桶", { [weak self] in
                self?.appleScript("tell application \"Finder\" to empty trash")
            }),
            ("屏幕保护 Screen Saver", "启动屏幕保护", "screensaver screen saver pingbao 屏保 屏幕保护", { [weak self] in
                self?.runShell("/usr/bin/open", ["-a", "ScreenSaverEngine"])
            }),
        ]
    }

    // Chrome bookmarks: ~/Library/Application Support/Google/Chrome/Default/Bookmarks
    // Reload only when the file's mtime changes.
    func loadBookmarks() {
        // Scan every Chrome profile (Default, Profile 1, ...) and merge.
        let chromeDir = NSHomeDirectory() + "/Library/Application Support/Google/Chrome"
        let fm = FileManager.default
        let profiles = (try? fm.contentsOfDirectory(atPath: chromeDir)) ?? []
        let paths = profiles.map { chromeDir + "/" + $0 + "/Bookmarks" }
            .filter { fm.fileExists(atPath: $0) }
        let mtime = paths.compactMap {
            (try? fm.attributesOfItem(atPath: $0))?[.modificationDate] as? Date
        }.max()
        if let mtime, let last = bookmarksMTime, mtime == last, !bookmarks.isEmpty { return }
        bookmarksMTime = mtime
        var out: [(title: String, url: String)] = []
        var seen = Set<String>()
        func walk(_ node: Any) {
            guard let dict = node as? [String: Any] else { return }
            if dict["type"] as? String == "url",
               let url = dict["url"] as? String, seen.insert(url).inserted {
                out.append((dict["name"] as? String ?? "", url))
            }
            if let children = dict["children"] as? [Any] {
                children.forEach(walk)
            }
        }
        for path in paths {
            guard let data = try? Data(contentsOf: URL(fileURLWithPath: path)),
                  let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let roots = root["roots"] as? [String: Any] else { continue }
            roots.values.forEach(walk)
        }
        bookmarks = out
    }

    // Detect URLs without needing a prefix: http(s)://..., www....,
    // or a bare domain like github.com/user/repo (no spaces, has a dot,
    // TLD is 2+ letters). Returns URL with https:// added when missing.
    struct JNote: Codable { var text: String; var time: String; var kind: String; var app: String; var deletedAt: String? }
    func jNotesPath(trash: Bool) -> String {
        NSHomeDirectory() + "/Desktop/repo/launcher/" + (trash ? "notes-trash.json" : "notes.json")
    }
    func loadJNotes(trash: Bool = false) -> [JNote] {
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: jNotesPath(trash: trash))),
              let list = try? JSONDecoder().decode([JNote].self, from: data) else { return [] }
        if trash {
            // Trash keeps 7 days, then purge.
            let cutoff = Date().addingTimeInterval(-7 * 24 * 3600)
            let fmt = ISO8601DateFormatter()
            let kept = list.filter { note in
                guard let d = note.deletedAt, let date = fmt.date(from: d) else { return true }
                return date > cutoff
            }
            if kept.count != list.count { saveJNotes(kept, trash: true) }
            return kept
        }
        return list
    }
    func saveJNotes(_ list: [JNote], trash: Bool = false) {
        if let data = try? JSONEncoder().encode(list) {
            try? data.write(to: URL(fileURLWithPath: jNotesPath(trash: trash)))
        }
    }
    func addJNote(text: String, kind: String) {
        var list = loadJNotes()
        let fmt = ISO8601DateFormatter()
        list.insert(JNote(text: text, time: fmt.string(from: Date()), kind: kind,
                          app: previousApp?.localizedName ?? "", deletedAt: nil), at: 0)
        saveJNotes(list)
    }
    func jNoteSubtitle(_ note: JNote) -> String {
        let fmt = ISO8601DateFormatter()
        var when = note.time
        if let date = fmt.date(from: note.time) {
            let df = DateFormatter(); df.dateFormat = "MM-dd HH:mm"
            when = df.string(from: date)
        }
        let tag = note.kind == "todo" ? "todo · " : ""
        let app = note.app.isEmpty ? "" : " · \(note.app)"
        return "\(tag)\(when)\(app) · Enter to copy"
    }

    func openURLEditor(url: URL, focusIndex: Int?) {
        guard let comps = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let params = comps.queryItems else { return }
        urlEditorComponents = comps
        let rowH: CGFloat = 34
        let formHeight = CGFloat(params.count) * rowH
        let maxHeight = min(560, max(110 + rowH, (NSScreen.main?.visibleFrame.height ?? 608) - 48))
        let height = min(formHeight + 110, maxHeight)
        let win = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 620, height: height),
                           styleMask: [.titled, .closable], backing: .buffered, defer: false)
        win.title = "Edit URL Query"
        win.backgroundColor = NSColor(red: 0.157, green: 0.157, blue: 0.157, alpha: 1)
        let content = NSView(frame: NSRect(x: 0, y: 0, width: 620, height: height))
        let base = NSTextField(labelWithString: "\(comps.scheme ?? "https")://\(comps.host ?? "")\(comps.path)")
        base.frame = NSRect(x: 20, y: height - 38, width: 580, height: 22)
        base.textColor = NSColor(red: 0.925, green: 0.859, blue: 0.698, alpha: 1)
        base.font = NSFont.monospacedSystemFont(ofSize: 13, weight: .medium)
        base.lineBreakMode = .byTruncatingMiddle
        content.addSubview(base)

        let formScroll = NSScrollView(frame: NSRect(x: 20, y: 58, width: 580, height: height - 110))
        formScroll.drawsBackground = false
        formScroll.hasVerticalScroller = formHeight > formScroll.frame.height
        formScroll.autohidesScrollers = true
        let form = NSView(frame: NSRect(origin: .zero, size: NSSize(width: formScroll.contentSize.width,
                                                                  height: formHeight)))
        formScroll.documentView = form
        content.addSubview(formScroll)
        urlParamFields = []
        for (i, param) in params.enumerated() {
            let y = formHeight - CGFloat(i + 1) * rowH + 5
            let label = NSTextField(labelWithString: param.name)
            label.frame = NSRect(x: 0, y: y, width: 170, height: 24)
            label.textColor = NSColor(red: 0.659, green: 0.596, blue: 0.518, alpha: 1)
            label.font = NSFont.monospacedSystemFont(ofSize: 13, weight: .regular)
            label.alignment = .right
            label.lineBreakMode = .byTruncatingMiddle
            form.addSubview(label)
            let field = NSTextField(string: param.value ?? "")
            field.frame = NSRect(x: 180, y: y, width: form.bounds.width - 180, height: 24)
            field.font = NSFont.monospacedSystemFont(ofSize: 13, weight: .regular)
            form.addSubview(field)
            urlParamFields.append((key: param.name, field: field))
        }
        let openBtn = NSButton(title: "Open", target: self, action: #selector(urlEditorOpen))
        openBtn.frame = NSRect(x: 500, y: 16, width: 100, height: 30)
        openBtn.keyEquivalent = "\r"
        content.addSubview(openBtn)
        let copyBtn = NSButton(title: "Copy URL", target: self, action: #selector(urlEditorCopy))
        copyBtn.frame = NSRect(x: 390, y: 16, width: 100, height: 30)
        content.addSubview(copyBtn)
        win.contentView = content
        urlEditor = win
        win.center()
        NSApp.activate(ignoringOtherApps: true)
        win.makeKeyAndOrderFront(nil)
        formScroll.contentView.scroll(to: NSPoint(x: 0, y: max(0, formHeight - formScroll.contentSize.height)))
        formScroll.reflectScrolledClipView(formScroll.contentView)
        if let i = focusIndex, i < urlParamFields.count {
            form.scrollToVisible(urlParamFields[i].field.frame)
            win.makeFirstResponder(urlParamFields[i].field)
            urlParamFields[i].field.selectText(nil)
        } else if let first = urlParamFields.first {
            win.makeFirstResponder(first.field)
        }
    }

    func rebuiltURL() -> URL? {
        guard var comps = urlEditorComponents else { return nil }
        comps.queryItems = urlParamFields.map { URLQueryItem(name: $0.key, value: $0.field.stringValue) }
        return comps.url
    }

    @objc func urlEditorOpen() {
        if let url = rebuiltURL() { NSWorkspace.shared.open(url) }
        urlEditor?.orderOut(nil)
    }

    @objc func urlEditorCopy() {
        if let url = rebuiltURL() { copyToClipboard(url.absoluteString) }
        urlEditor?.orderOut(nil)
        restorePreviousApp()
    }

    func detectURL(_ q: String) -> URL? {
        guard !q.isEmpty, !q.contains(" ") else { return nil }
        let lower = q.lowercased()
        if lower.hasPrefix("http://") || lower.hasPrefix("https://") {
            return URL(string: q)
        }
        let hostPart = q.split(separator: "/").first.map(String.init) ?? q
        let hostNoPort = hostPart.split(separator: ":").first.map(String.init) ?? hostPart
        let labels = hostNoPort.split(separator: ".")
        guard labels.count >= 2,
              let tld = labels.last, tld.count >= 2,
              tld.allSatisfy({ $0.isLetter }),
              labels.allSatisfy({ !$0.isEmpty && $0.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" } })
        else { return nil }
        return URL(string: "https://" + q)
    }

    func calculate(_ q: String) -> String? {
        let allowed = CharacterSet(charactersIn: "0123456789.+-*/()% ")
        guard q.count >= 3, q.rangeOfCharacter(from: CharacterSet(charactersIn: "+-*/%")) != nil,
              q.unicodeScalars.allSatisfy({ allowed.contains($0) }) else { return nil }
        let expr = NSExpression(format: q.replacingOccurrences(of: "%", with: "/100.0*"))
        guard let v = expr.expressionValue(with: nil, context: nil) as? NSNumber else { return nil }
        let d = v.doubleValue
        if d == d.rounded() && abs(d) < 1e15 { return String(Int64(d)) }
        return String(format: "%g", d)
    }

    func translate(_ text: String, query: String) {
        let hasCJK = text.unicodeScalars.contains { (0x4E00...0x9FFF).contains(Int($0.value)) }
        let tl = hasCJK ? "en" : "zh-CN"
        var comps = URLComponents(string: "https://translate.googleapis.com/translate_a/single")!
        comps.queryItems = [URLQueryItem(name: "client", value: "gtx"),
                            URLQueryItem(name: "sl", value: "auto"),
                            URLQueryItem(name: "tl", value: tl),
                            URLQueryItem(name: "dt", value: "t"),
                            URLQueryItem(name: "q", value: text)]
        var req = URLRequest(url: comps.url!)
        req.setValue("Mozilla/5.0", forHTTPHeaderField: "User-Agent")
        let queryAtStart = query
        translateTask = URLSession.shared.dataTask(with: req) { [weak self] data, _, _ in
            guard let self, let data,
                  let arr = try? JSONSerialization.jsonObject(with: data) as? [Any],
                  let segs = arr.first as? [[Any]] else { return }
            let translated = segs.compactMap { $0.first as? String }.joined()
            let sourceText = segs.compactMap { $0.count > 1 ? $0[1] as? String : nil }.joined()
            DispatchQueue.main.async {
                self.translateCache[text] = (translated, sourceText)
                guard self.lastQuery == queryAtStart else { return }
                self.items = [Item(title: translated, subtitle: "\(sourceText) · 回车复制译文") { [weak self] in
                    self?.copyToClipboard(translated)
                }]
                self.table.reloadData()
                self.table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
            }
        }
        translateTask?.resume()
    }

    func numberOfRows(in tableView: NSTableView) -> Int { items.count }

    func refreshFocusHint() {
        let inPreview = panel.firstResponder === previewView
        previewScroll?.wantsLayer = true
        previewScroll?.layer?.borderWidth = inPreview ? 2 : 0
        previewScroll?.layer?.borderColor = NSColor(red: 0.922, green: 0.859, blue: 0.698, alpha: 1).cgColor
        searchBackground.layer?.borderWidth = inPreview ? 0 : 2
        searchBackground.layer?.borderColor = NSColor(red: 0.922, green: 0.859, blue: 0.698, alpha: 0.6).cgColor
    }

    func refreshPreview() {
        let row = table.selectedRow
        let text = (row >= 0 && row < items.count) ? items[row].preview : ""
        let show = !text.isEmpty
        previewScroll.isHidden = !show
        if show {
            previewView.string = text
            if let style = previewView.defaultParagraphStyle, let storage = previewView.textStorage {
                storage.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: storage.length))
            }
        }
        layoutPanel(showPreview: show)
    }

    private func layoutPanel(showPreview: Bool) {
        var frame = panel.frame
        let preferredWidth = showPreview ? compactPanelWidth + panelInset + preferredPreviewWidth : compactPanelWidth
        let minimumWidth = showPreview ? compactPanelWidth + panelInset + 240 : compactPanelWidth
        if let visible = (panel.screen ?? NSScreen.main)?.visibleFrame {
            frame.size.width = min(preferredWidth, visible.width, max(minimumWidth, visible.maxX - frame.minX))
            frame.origin.x = min(max(frame.minX, visible.minX), visible.maxX - frame.width)
        } else {
            frame.size.width = preferredWidth
        }
        if frame != panel.frame {
            panel.setFrame(frame, display: true)
        }

        let contentWidth = frame.width - 2 * panelInset
        searchBackground.frame.size.width = contentWidth
        if showPreview {
            let columnsWidth = contentWidth - panelInset
            let previewWidth = max(columnsWidth - preferredListWidth, min(240, floor(columnsWidth * 0.4)))
            listScroll.frame.size.width = columnsWidth - previewWidth
            previewScroll.frame.origin.x = listScroll.frame.maxX + panelInset
            previewScroll.frame.size.width = previewWidth
        } else {
            listScroll.frame.size.width = contentWidth
        }
        table.tableColumns.first?.width = listScroll.contentSize.width
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        refreshPreview()
        let rows = table.rows(in: table.visibleRect)
        if rows.length > 0 {
            table.reloadData(forRowIndexes: IndexSet(integersIn: rows.location..<(rows.location + rows.length)),
                             columnIndexes: IndexSet(integer: 0))
        }
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let id = NSUserInterfaceItemIdentifier("cell")
        let cell = tableView.makeView(withIdentifier: id, owner: self) as? ResultCell ?? ResultCell(frame: .zero)
        cell.identifier = id
        cell.configure(with: items[row], isSelected: row == tableView.selectedRow)
        return cell
    }
}

ChromeTab.workerIfNeeded()
let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.run()

