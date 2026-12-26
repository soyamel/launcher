import AppKit
import Carbon
import ApplicationServices
import CoreServices

struct Item { var title: String; var subtitle: String; var action: () -> Void }

final class AppDelegate: NSObject, NSApplicationDelegate, NSTextFieldDelegate, NSTableViewDataSource, NSTableViewDelegate, NSWindowDelegate {
    func windowDidResignKey(_ notification: Notification) {
        if panel.isVisible { hidePanel() }
    }
    var panel: NSPanel!
    var field: NSTextField!
    var table: NSTableView!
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
    var eventTap: CFMachPort?
    var previousInputSourceID: String?
    var clipboardHistory: [String] = []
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
        panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 640, height: 420),
                        styleMask: [.titled, .fullSizeContentView], backing: .buffered, defer: false)
        panel.titlebarAppearsTransparent = true
        panel.titleVisibility = .hidden
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.backgroundColor = NSColor.windowBackgroundColor.withAlphaComponent(0.97)
        panel.isMovableByWindowBackground = true
        panel.delegate = self

        field = NSTextField(frame: NSRect(x: 16, y: 356, width: 608, height: 48))
        field.font = NSFont.systemFont(ofSize: 26)
        field.placeholderString = "搜索 App / 计算 / tr 翻译 / /b 书签 / 粘贴网址"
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

    func hidePanel() {
        panel.orderOut(nil)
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
            panel.setFrameOrigin(NSPoint(x: f.midX - 320, y: f.midY - 80))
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
        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
        panel.makeFirstResponder(field)
        field.selectText(nil)
    }

    func controlTextDidChange(_ obj: Notification) { update(query: field.stringValue) }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy sel: Selector) -> Bool {
        switch sel {
        case #selector(NSResponder.insertNewline(_:)): activateSelected(); return true
        case #selector(NSResponder.cancelOperation(_:)): hidePanel(); return true
        case #selector(NSResponder.moveDown(_:)): moveSelection(1); return true
        case #selector(NSResponder.moveUp(_:)):
            if field.stringValue.isEmpty {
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
        items[row].action()
        hidePanel()
    }

    func copyToClipboard(_ s: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(s, forType: .string)
    }

    func update(query raw: String) {
        let q = raw.trimmingCharacters(in: .whitespaces)
        lastQuery = q
        translateTask?.cancel()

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
        }
        if let calc = calculate(q) {
            result.append(Item(title: "= \(calc)", subtitle: "回车复制结果") { [weak self] in
                self?.copyToClipboard(calc)
            })
        }
        let lower = q.lowercased()
        let matched: [(name: String, path: String, keywords: String)]
        if lower.isEmpty {
            matched = Array(apps.prefix(30))
        } else {
            matched = apps.compactMap { app -> (app: (name: String, path: String, keywords: String), score: Int)? in
                let nameScore = fuzzyScore(query: lower, target: app.name.lowercased())
                let kwScore = app.keywords.isEmpty ? nil :
                    fuzzyScore(query: lower, target: app.keywords).map { $0 - 5 }
                guard let score = [nameScore, kwScore].compactMap({ $0 }).max() else { return nil }
                return (app, score)
            }.sorted { $0.score > $1.score }.prefix(30).map { $0.app }
        }
        for app in matched {
            result.append(Item(title: app.name, subtitle: app.path) {
                NSWorkspace.shared.open(URL(fileURLWithPath: app.path))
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
    func startClipboardWatcher() {
        Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            guard let self else { return }
            let pb = NSPasteboard.general
            guard pb.changeCount != self.lastChangeCount else { return }
            self.lastChangeCount = pb.changeCount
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
