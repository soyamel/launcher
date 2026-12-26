import AppKit
import Carbon
import ApplicationServices

struct Item { var title: String; var subtitle: String; var action: () -> Void }

final class AppDelegate: NSObject, NSApplicationDelegate, NSTextFieldDelegate, NSTableViewDataSource, NSTableViewDelegate {
    var panel: NSPanel!
    var field: NSTextField!
    var table: NSTableView!
    var items: [Item] = []
    var apps: [(name: String, path: String)] = []
    var hotKeyRef: EventHotKeyRef?
    var translateTask: URLSessionDataTask?
    var lastQuery = ""
    var cmdDownTime: Date?
    var lastCmdTap: Date?
    var cmdWasDown = false
    var translateCache: [String: (translated: String, source: String)] = [:]
    var debounceTimer: Timer?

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
        buildPanel()
        registerHotKey()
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
                    apps.append((name, d + "/" + f))
                }
            }
        }
        apps.sort { $0.name.lowercased() < $1.name.lowercased() }
    }

    func buildPanel() {
        panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 640, height: 420),
                        styleMask: [.titled, .fullSizeContentView], backing: .buffered, defer: false)
        panel.titlebarAppearsTransparent = true
        panel.titleVisibility = .hidden
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.backgroundColor = NSColor.windowBackgroundColor.withAlphaComponent(0.97)
        panel.isMovableByWindowBackground = true

        field = NSTextField(frame: NSRect(x: 16, y: 356, width: 608, height: 48))
        field.font = NSFont.systemFont(ofSize: 26)
        field.placeholderString = "搜索 App / 计算 / tr 文字翻译"
        field.delegate = self
        field.focusRingType = .none
        panel.contentView?.addSubview(field)

        let scroll = NSScrollView(frame: NSRect(x: 16, y: 16, width: 608, height: 328))
        table = NSTableView(frame: scroll.bounds)
        let col = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("main"))
        col.width = 600
        table.addTableColumn(col)
        table.headerView = nil
        table.dataSource = self
        table.delegate = self
        table.rowHeight = 44
        table.target = self
        table.doubleAction = #selector(activateSelected)
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        panel.contentView?.addSubview(scroll)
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
                if let down = self.cmdDownTime, Date().timeIntervalSince(down) < 0.3 {
                    if let last = self.lastCmdTap, Date().timeIntervalSince(last) < 0.4 {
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
        // Ask for Accessibility permission if not granted yet
        let opts = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(opts)
        NSEvent.addGlobalMonitorForEvents(matching: .flagsChanged, handler: handler)
        // Fallback hotkey: Control + Option + Space (no permission needed)
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, _, userData -> OSStatus in
            let me = Unmanaged<AppDelegate>.fromOpaque(userData!).takeUnretainedValue()
            DispatchQueue.main.async { me.togglePanel() }
            return noErr
        }, 1, &spec, Unmanaged.passUnretained(self).toOpaque(), nil)
        let hid = EventHotKeyID(signature: OSType(0x4C4E4348), id: 1)
        RegisterEventHotKey(UInt32(kVK_ANSI_L), UInt32(controlKey | optionKey), hid,
                            GetApplicationEventTarget(), 0, &hotKeyRef)
        NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { event in
            handler(event)
            return event
        }
    }

    func togglePanel() { panel.isVisible ? panel.orderOut(nil) : showPanel() }

    func showPanel() {
        if let screen = NSScreen.main {
            let f = screen.visibleFrame
            panel.setFrameOrigin(NSPoint(x: f.midX - 320, y: f.midY - 80))
        }
        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
        panel.makeFirstResponder(field)
        field.selectText(nil)
    }

    func controlTextDidChange(_ obj: Notification) { update(query: field.stringValue) }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy sel: Selector) -> Bool {
        switch sel {
        case #selector(NSResponder.insertNewline(_:)): activateSelected(); return true
        case #selector(NSResponder.cancelOperation(_:)): panel.orderOut(nil); return true
        case #selector(NSResponder.moveDown(_:)): moveSelection(1); return true
        case #selector(NSResponder.moveUp(_:)): moveSelection(-1); return true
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
        items[row].action()
        panel.orderOut(nil)
    }

    func copyToClipboard(_ s: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(s, forType: .string)
    }

    func update(query raw: String) {
        let q = raw.trimmingCharacters(in: .whitespaces)
        lastQuery = q
        translateTask?.cancel()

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
        if let calc = calculate(q) {
            result.append(Item(title: "= \(calc)", subtitle: "回车复制结果") { [weak self] in
                self?.copyToClipboard(calc)
            })
        }
        let lower = q.lowercased()
        let matched: [(name: String, path: String)]
        if lower.isEmpty {
            matched = Array(apps.prefix(30))
        } else {
            matched = apps.compactMap { app -> (app: (name: String, path: String), score: Int)? in
                guard let score = fuzzyScore(query: lower, target: app.name.lowercased()) else { return nil }
                return (app, score)
            }.sorted { $0.score > $1.score }.prefix(30).map { $0.app }
        }
        for app in matched {
            result.append(Item(title: app.name, subtitle: app.path) {
                NSWorkspace.shared.open(URL(fileURLWithPath: app.path))
            })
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

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let id = NSUserInterfaceItemIdentifier("cell")
        var cell = tableView.makeView(withIdentifier: id, owner: self) as? NSTableCellView
        if cell == nil {
            cell = NSTableCellView()
            cell?.identifier = id
            let title = NSTextField(labelWithString: "")
            title.font = NSFont.systemFont(ofSize: 17)
            title.frame = NSRect(x: 8, y: 20, width: 590, height: 22)
            title.tag = 1
            let sub = NSTextField(labelWithString: "")
            sub.font = NSFont.systemFont(ofSize: 12)
            sub.textColor = .secondaryLabelColor
            sub.frame = NSRect(x: 8, y: 2, width: 590, height: 16)
            sub.tag = 2
            cell?.addSubview(title)
            cell?.addSubview(sub)
        }
        (cell?.viewWithTag(1) as? NSTextField)?.stringValue = items[row].title
        (cell?.viewWithTag(2) as? NSTextField)?.stringValue = items[row].subtitle
        return cell
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.run()
