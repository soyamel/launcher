
private final class LocalAI: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        precondition(request.url == AppDelegate.geminiURL && request.httpMethod == "POST")
        precondition(request.value(forHTTPHeaderField: "Authorization") == "Bearer fixture")
        DispatchQueue.main.async {
            if Probe.holdReplies { Probe.pending.append(self) }
            else { self.respond("test answer") }
        }
    }
    func respond(_ answer: String) {
        let data = try! JSONSerialization.data(withJSONObject: ["choices":[["message":["content":answer]]]])
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }
}

private enum Probe {
    static var holdReplies = false
    static var pending = [LocalAI]()
    static var duringSearch: (() -> Void)?
    static func tabScript(_ source: String) -> NSAppleScript? {
        NSAppleScript(source: "return \"1\\t1\\tLocal Tab\\thttps://example.org/\"")
    }
    static var action = ""
    static var raised = false, main = false
    static let windows = [(app: NSRunningApplication.current, window: AXUIElementCreateApplication(getpid()),
                           title: "Local Fixture Window")]
    static let files = [(name: "Fixture Document.txt", path: "/tmp/Fixture Document.txt")]
    static func record(_ verb: String, _ app: NSRunningApplication) {
        action = verb + " " + String(app.processIdentifier)
    }
    struct Screen { let frame: CGRect }
    static let screens = [Screen(frame: CGRect(x: 0, y: 0, width: 1200, height: 900)),
                          Screen(frame: CGRect(x: -800, y: 100, width: 800, height: 600))]
    static func warp(_ point: CGPoint) { action = "warp \(Int(point.x)) \(Int(point.y))" }
    static let clipboard = NSPasteboard.withUniqueName()
    static var copied: String? { clipboard.string(forType: .string) }
    static func open(_ url: URL) { action = url.absoluteString }
    static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [LocalAI.self]
        return URLSession(configuration: config)
    }()
}

extension AppDelegate {
    func tile(count: Int) { Probe.action = "tile\(count)" }
    func tileCurrent(_ side: String) { Probe.action = side }
    func tileApp(path: String, side: String) {
        precondition(Probe.action.isEmpty, "Opening the app before tiling can switch Spaces")
        Probe.action = path + side
    }
    func portalCurrent(targetIndex: Int? = nil) { Probe.action = "portal\(targetIndex ?? 0)" }
    func applyLayout(_ template: LayoutTemplate, completion: (([String]) -> Void)? = nil) {
        Probe.action = template.name
        completion?([])
    }
    func runShell(_ path: String, _ args: [String]) { Probe.action = ([path] + args).joined(separator: " ") }
    func appleScript(_ script: String) { Probe.action = script }
    func sendToMuse(_ message: String) { Probe.action = message }

    @discardableResult
    private func enter(_ text: String) -> Item {
        Probe.action = ""
        field.stringValue = text
        update(query: text)
        precondition(!items.isEmpty && table.selectedRow == 0, "Missing selection for \(text)")
        return items[0]
    }

    private func run(_ text: String, _ expected: String) {
        enter(text)
        activateSelected()
        precondition(Probe.action == expected, "Action mismatch for \(text)")
        print("PASS: \(text)")
    }

    private func checkAppHistory() {
        let short = SearchApp(name: "Code", path: "/Code.app", aliases: [], bundleID: "")
        let long = SearchApp(name: "Code Editor", path: "/Editor.app", aliases: [], bundleID: "")
        let candidates = [short, long]
        func first(_ history: AppHistory, _ query: String = "") -> SearchApp? {
            history.ranked(candidates, query: query) { $0 }.first
        }
        let history = AppHistory(defaults: appDefaults, command: "fixture")
        for _ in 0..<10 { history.record(long.path, query: "") }
        precondition(first(history) == long && first(history, "co") == long)
        precondition(first(history, "code") == short && first(history, "ce") == long)
        history.record(short.path, query: "co")
        let restored = AppHistory(defaults: appDefaults, command: "fixture")
        precondition(first(restored) == long && first(restored, "co") == short)
        precondition(first(restored, "missing") == nil)
        precondition(first(appHistory) == short && appHistory.counts.isEmpty)
        print("PASS: persisted app frequency, fuzzy matches, exact names and remembered choices")
    }

    private func checkSearch() throws {
        let commands = "ai bm bt cb cfg coffee gg ggi gh hide j lo mp muse po port pq quit restart rf sa sc ss tm todo tr vc wi wx yt 微信"
        for cmd in commands.split(separator: " ").map(String.init) {
            apps = [SearchApp(name: cmd, path: "/mock.app", aliases: [], bundleID: "test.app")]
            precondition(enter(cmd).opensApp && items.first?.title == cmd, cmd)
        }
        apps = [SearchApp(name: "Spark Test", path: "/demo.app", aliases: ["示例"], bundleID: "demo.app")]
        precondition(enter("spt").title == "Spark Test" && enter("示例").opensApp)
        run("Spark Test /m h", "/demo.appleft")
        precondition(appHistory.counts["/demo.app"] == 1)
        let originalApps = apps
        apps = [SearchApp(name: "Google Chrome", path: "/browser.app", aliases: [], bundleID: "com.google.Chrome")]
        run("chr /l", "/browser.appright")
        run("chr /m l", "/browser.appright")
        run("Google Chrome /L", "/browser.appright")
        run("chr /h", "/browser.appleft")
        run("chr /f", "/browser.appfull")
        run("chr /l3", "/browser.appright3")
        run("chr /c3", "/browser.appcenter3")
        run("chr /h3", "/browser.appleft3")
        run("chr", "file:///browser.app")
        precondition(enter("chr /long").title == "没找到")
        apps = originalApps
        print("PASS: chr /l and chr /m l tile right without activating Chrome first")
        precondition(enter("/help cfg tr").title == "cfg tr")
        enter("/help")
        precondition(items.count > 35)
        moveSelection(100)
        precondition(table.selectedRow == items.count - 1)
        moveSelection(-100)
        precondition(table.selectedRow == 0)

        // The URL stub never sends an activation notification, as can happen while
        // macOS is still switching to a full-screen browser in another Space.
        panel.alphaValue = 0
        panel.orderFront(nil)
        previousApp = .current
        run("gg test", "https://www.google.com/search?q=test")
        precondition(!panel.isVisible && previousApp == nil, "Google search scheduled a return to the previous app")
        panel.alphaValue = 1
        print("PASS: gg test dismisses Spark without scheduling focus restoration")

        for (key, base) in [("gg", "https://www.google.com/search?q="), ("gh", "https://github.com/search?q="),
                            ("yt", "https://www.youtube.com/results?search_query=")] {
            for prefix in [key, "/" + key, key.uppercased()] {
                precondition(enter(prefix + " ").subtitle.contains("关键词"))
                run(prefix + " C++ & #1", base + "C%2B%2B%20%26%20%231")
                precondition(items[0].opensApp)
                precondition(enter(key).title == "没找到")
            }
        }
        run("example.org/a?x=1&x=2#frag", "https://example.org/a?x=1&x=2#frag")
        precondition(items.count == 4 && items[0].opensApp && items[3].title == "x = 2")
        urlEditorComponents = URLComponents(string: "https://example.org/a?x=1&x=2#frag")
        urlParamFields = [("x", NSTextField(string: "a&b")), ("x", NSTextField(string: "two"))]
        precondition(rebuiltURL()?.absoluteString == "https://example.org/a?x=a%26b&x=two#frag")

        let home = URL(fileURLWithPath: CommandLine.arguments[1])
        func write(_ path: String, _ value: String) throws {
            let file = home.appendingPathComponent("Library/Application Support/" + path)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(value.utf8).write(to: file)
        }
        for profile in ["Default", "Profile 1"] {
            try write("Google/Chrome/\(profile)/Bookmarks", #"{"roots":{"bar":{"children":[{"type":"url","name":"Home","url":"https://example.org/"}]}}}"#)
        }
        for prefix in ["bm", "/b", "/bm"] {
            run(prefix + " hm", "https://example.org/")
            precondition(items.count == 1 && items[0].opensApp)
        }
        chromeTabsApp = .current
        chromeTabsCacheAt = Date()
        chromeTabsCache = [(2, 3, "Test Tab", "https://example.org/")]
        for prefix in ["bt", "/bt"] {
            precondition(enter(prefix + " ttb").title == "Test Tab")
            activateSelected()
            precondition(Probe.action.contains("index of window 2 to 3"))
        }
        try write("Code/User/globalStorage/storage.json", #"{"profileAssociations":{"workspaces":{"file:///tmp/Test%20Project":{}}}}"#)
        for cmd in ["vc", "/vc"] {
            precondition(enter(cmd + " tpr").title == "Test Project")
            run(cmd + " tpr", "-a Visual Studio Code /tmp/Test Project")
        }
        for cmd in ["wi", "/wi"] {
            Probe.raised = false
            Probe.main = false
            run(cmd + " lfw", "Local Fixture Window")
            precondition(Probe.raised && Probe.main)
        }
        for cmd in ["rf", "/rf"] {
            run(cmd + " fdoc", "file:///tmp/Fixture%20Document.txt")
        }
        for cmd in ["wi", "/wi", "rf", "/rf", "hide", "quit", "restart", "RESTART"] {
            let row = enter(cmd + " qqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqq")
            precondition(row.title.hasPrefix("没"), cmd)
        }
        precondition(enter("/help restart").title == "restart [app]" && items.count == 1)
        precondition(enter("/help reboot").title.contains("reboot"))
        enter("restart ")
        precondition(commandHistories.values.allSatisfy { $0.counts.isEmpty })
        precondition(items.allSatisfy { $0.title.hasPrefix("Restart ") && $0.opensApp }
                     || items.first?.title == "没有匹配的运行中 app")
        if let app = NSWorkspace.shared.runningApplications.first(where: {
            $0.activationPolicy == .regular && $0.bundleIdentifier != Bundle.main.bundleIdentifier &&
            !$0.isTerminated && $0.bundleURL != nil && $0.processIdentifier > 0 && $0.localizedName != nil
        }), let name = app.localizedName {
            previousApp = app
            precondition(enter("restart  ").title == "Restart " + name)
            activateSelected()
            precondition(Probe.action == "restart " + String(app.processIdentifier))
            let path = app.bundleURL!.path
            precondition(commandHistories["restart"]?.counts[path] == 1)
            previousApp = NSWorkspace.shared.runningApplications.first {
                $0.activationPolicy == .regular && $0.bundleURL != nil && $0.bundleURL != app.bundleURL &&
                $0.bundleIdentifier != Bundle.main.bundleIdentifier
            }
            precondition(enter("restart ").title == "Restart " + name)
            previousApp = nil
            precondition(enter("RESTART  " + name).title == "Restart " + name)
            activateSelected()
            let restored = AppHistory(defaults: appDefaults, command: "restart")
            precondition(restored.counts[path] == 2 && appHistory.counts[path] == nil)
        }
        for verb in ["hide", "quit"] {
            let row = enter(verb + " ")
            if row.title.hasPrefix("没有匹配") { continue }
            activateSelected()
            precondition(Probe.action.hasPrefix(verb + " "))
            precondition(commandHistories[verb]?.counts.values.reduce(0, +) == 1)
        }
        print("PASS: command boundaries, app search, help, quicklinks, URL, bm, bt, vc, wi, rf, hide, quit, restart")
    }

    private func checkSystem() throws {
        apps = []
        let actions = [
            "tile2": "tile2", "tile3": "tile3", "tile4": "tile4", "left": "left", "right": "right",
            "max": "max", "portal": "portal0", "lock": "/usr/bin/pmset displaysleepnow",
            "sleep": "/usr/bin/pmset sleepnow", "reboot": #"tell application "Finder" to restart"#,
            "shutdown": #"tell application "Finder" to shut down"#, "logout": #"tell application "System Events" to log out"#,
            "empty trash": #"tell application "Finder" to empty trash"#, "screensaver": "/usr/bin/open -a ScreenSaverEngine"
        ]
        precondition(systemCommands.count == actions.count)
        for (key, expected) in actions {
            if !key.contains(" ") { precondition(enter(key).title == "没找到") }
            run(key + " ", expected)
        }
        for (key, side) in ["h":"left","l":"right","k":"top","j":"bottom","f":"full",
                            "h3":"left3","c3":"center3","l3":"right3","c":"center"] {
            run("/m " + key, side)
        }
        for shortcut in Self.commandShortcuts {
            enter(shortcut.command)
            activateSelected()
            run(shortcut.alias, Probe.action)
        }
        for width in [1000, 1439, 2560] {
            let area = CGRect(x: -width, y: 21, width: width, height: 991)
            let frames = ["left3", "center3", "right3"].map { WindowTiling.frame($0, in: area) }
            precondition(frames[0].maxX == frames[1].minX && frames[1].maxX == frames[2].minX)
            precondition(frames.reduce(CGRect.null) { $0.union($1) } == area)
            precondition(WindowTiling.flip(WindowTiling.flip(area, primaryTop: 900), primaryTop: 900) == area)
        }
        run("po ", "portal0")
        run("/po 2", "portal2")
        precondition(enter("mp ").title.contains("下一块") && enter("/mp 2").title.contains("第 2 块"))
        run("mp 1", "warp 600 450")
        run("/mp 2", "warp -400 500")
        try JSONEncoder().encode([LayoutTemplate.example]).write(to: URL(fileURLWithPath: dataPath("layouts.json")))
        run("lo DEV", "dev")
        run("/lo de", "dev")
        precondition(enter("lo unknown").title.contains("没有匹配"))
        precondition(enter("coffee ").subtitle == "caffeinate -dim")
        precondition(enter("coffee 30").subtitle == "caffeinate -dim -t 1800")
        for arg in ["0","inf"] { precondition(enter("coffee " + arg).subtitle == "caffeinate -dim") }
        for arg in ["off","stop"] { precondition(enter("coffee " + arg).title == "Coffee 关") }
        for arg in ["30", "inf"] {
            enter("coffee " + arg)
            activateSelected()
            let process = coffeeProcess!
            precondition(process.isRunning && (coffeeUntil == nil) == (arg == "inf"))
            precondition(process.arguments == (arg == "inf" ? ["-dim"] : ["-dim", "-t", "1800"]))
            enter("coffee off")
            activateSelected()
            process.waitUntilExit()
            precondition(coffeeProcess == nil && coffeeUntil == nil)
        }
        for arg in ["-1","oops",String(Int.max)] { precondition(enter("coffee " + arg).title.contains("off")) }
        for arg in ["0","-1","65536","abc",String(Int.max)] { precondition(enter("port " + arg).title == "port + 端口号") }
        precondition(enter("port 1234").subtitle == "空闲")
        run("port 4321", "")
        run("/port 4321 kill", "stop 987654")
        enter("port 4321 kill")
        try Data().write(to: URL(fileURLWithPath: CommandLine.arguments[1] + "/lsof.changed"))
        activateSelected()
        precondition(Probe.action.isEmpty, "Listener changed before Return")
        run("muse hello", "hello")
        print("PASS: all 14 system commands, /m, shortcuts, geometry, lo, po, mp, coffee, port, muse")
    }

    private func checkData() throws {
        clipboardHistory = ["three", "two", "one"]
        for prefix in ["cb", "/c", "/cb"] {
            enter(prefix + " TW")
            activateSelected()
            precondition(Probe.copied == "two")
        }
        enter("")
        precondition(control(field, textView: NSTextView(), doCommandBy: #selector(NSResponder.moveUp(_:))))
        precondition(items.count == 3 && items[0].title == "three")
        precondition(enter("pq -1").title.contains("0 条"))
        enter("/pq 2")
        activateSelected()
        precondition(Probe.copied == "two")
        advancePasteQueue()
        precondition(Probe.copied == "three")
        advancePasteQueue()
        precondition(pasteQueue.isEmpty)
        enter("pq 3")
        moveSelection(2)
        activateSelected()
        precondition(pasteQueue == ["one", "three"])
        startClipboardWatcher()
        copyToClipboard("secret")
        Probe.clipboard.setData(Data(), forType: NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType"))
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.7))
        precondition(pasteQueue.isEmpty && !clipboardHistory.contains("secret"))

        for text in ["j 笔记", "todo 买菜"] { enter(text); activateSelected() }
        enter("j ")
        precondition(items.map(\.title) == ["买菜","笔记"] && loadJNotes()[0].kind == "todo")
        enter("j clear")
        activateSelected()
        precondition(loadJNotes().isEmpty && enter("j trash").title == "买菜")
        activateSelected()
        precondition(Probe.copied == "买菜")
        enter(";;")
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.15))
        precondition(snippetEditor != nil)
        snippetContentView?.string = "first\nsecond"
        persistSnippetEditor()
        precondition(loadSnippets().isEmpty)
        snippetTitleField?.stringValue = "Greeting"
        persistSnippetEditor()
        snippetTitleField?.stringValue = "Hello"
        persistSnippetEditor()
        snippetEditor?.orderOut(nil)
        precondition(loadSnippets().count == 1 && enter(";second").title == "Hello")
        activateSelected()
        precondition(Probe.copied == "first\nsecond")
        saveTrash([TrashedSnippet(name:"restore",content:"ok",deletedAt:Date().timeIntervalSince1970),
                   TrashedSnippet(name:"expired",content:"old",deletedAt:1)])
        precondition(enter(";recovery").title == "restore" && items.count == 1)
        activateSelected()
        precondition(loadSnippets().count == 2 && loadTrash().isEmpty)
        let original = loadSnippets()
        openSnippetEditor(index: nil)
        precondition(finishSnippetEditing() && loadSnippets() == original)
        enter(";second")
        precondition(selectedSnippetIndex == 1)
        openSnippetEditor(index: selectedSnippetIndex)
        precondition(snippetTitleField?.stringValue == "Hello")
        snippetEditor?.orderOut(nil)
        deleteSelectedSnippet()
        precondition(loadSnippets() == [original[0]] && loadTrash().first?.name == "Hello")
        for query in [";not_found", ";recovery"] {
            enter(query)
            precondition(selectedSnippetIndex == nil)
            deleteSelectedSnippet()
            precondition(loadSnippets() == [original[0]])
        }
        activateSelected()
        precondition(loadSnippets().first?.name == "Hello")
        openSnippetEditor(index: 0)
        saveSnippets(original)
        snippetContentView?.string = "stale edit"
        precondition(!persistSnippetEditor() && loadSnippets() == original)
        snippetEditor?.orderOut(nil)
        let file = URL(fileURLWithPath: dataPath("snippets.json"))
        let broken = Data("[{".utf8)
        try broken.write(to: file)
        precondition(!saveSnippets([]))
        let unchanged = try Data(contentsOf: file)
        precondition(unchanged == broken)
        try JSONEncoder().encode(original).write(to: file)
        enter("")
        precondition(!snippetMode)
        print("PASS: clipboard, queue, cancellation, concealed text, notes, todo, snippet editor and recovery")
    }

    private func checkAI() throws {
        try Data("bad json".utf8).write(to: URL(fileURLWithPath: dataPath("config.json")))
        var cfg = loadConfig()
        precondition(cfg.apiKey.isEmpty && cfg.translation.provider == .google)
        enter("ai missing")
        activateSelected()
        waitUntil { !self.aiLoading }
        precondition(items[0].title.contains("API key") && !aiLoading)
        cfg.apiKey = "fixture"
        try saveConfig(cfg)
        enter("ai test")
        activateSelected()
        waitUntil { !self.aiLoading }
        precondition(items[0].preview == "test answer")
        activateSelected()
        precondition(Probe.copied == "test answer")
        precondition(enter("/ai").title == "test")
        enter("ai --clear")
        activateSelected()
        precondition(loadAIHistory().isEmpty)
        enter("/ai slow")
        activateSelected()
        precondition(items[0].keepsPanelOpen)
        activateSelected()
        enter("gg keep")
        waitUntil { !self.aiLoading }
        precondition(items[0].title == "Google 搜索：keep", "A late AI response replaced another command")
        precondition(loadAIHistory().map(\.prompt) == ["slow"])
        enter("ai pending")
        activateSelected()
        enter("/ai --clear")
        activateSelected()
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.2))
        precondition(loadAIHistory().isEmpty && !aiLoading && aiResult.isEmpty)
        for (text, tab) in [("cfg ", "ai"), ("cfg tr", "translation"), ("/cfg lo", "layouts"), ("cfg theme", "theme")] {
            enter(text)
            activateSelected()
            precondition(configTabs?.selectedTabViewItem?.identifier as? String == tab, text)
            precondition(configTabs?.numberOfTabViewItems == 6)
        }
        let tabs = configTabs!
        for tab in ["ai", "translation", "apps", "layouts", "plugins", "theme"] {
            tabs.selectTabViewItem(withIdentifier: tab)
            precondition(tabs.selectedTabViewItem?.identifier as? String == tab, tab)
        }
        let picker = configThemePicker!
        for theme in SparkTheme.allCases {
            picker.selectedTheme = theme
            picker.sendAction(picker.action, to: picker.target)
            precondition(SparkTheme.current == theme && loadConfig().theme == theme)
        }
        print("PASS: all \(SparkTheme.allCases.count) themes apply and persist in the test profile")
        configWindow?.orderOut(nil)
        print("PASS: config fallback, AI generation, stale results, history, copy, six settings tabs")
    }

    private func checkLateResults() {
        var failures = [String]()
        func check(_ ok: Bool, _ name: String) {
            print(ok ? "PASS: " + name : "FAILED: " + name)
            if !ok { failures.append(name) }
        }
        func drain() { RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.15)) }
        drain()
        check(configWindow?.isVisible == false, "dismissed settings stay closed")
        configWindow?.orderOut(nil)
        Probe.holdReplies = true
        copyToClipboard("first")
        explainSelection()
        waitUntil { Probe.pending.count == 1 }
        copyToClipboard("second")
        explainSelection()
        waitUntil { Probe.pending.count == 2 }
        Probe.pending.removeLast().respond("second answer")
        waitUntil { self.explainTextView?.string == "second answer" }
        Probe.pending.removeLast().respond("first answer")
        drain()
        check(explainTextView?.string == "second answer", "late explanation cannot replace the latest text")
        explainWindow?.orderOut(nil)
        explainSelection()
        enter("gg keep")
        drain(); drain()
        check(Probe.pending.isEmpty && explainWindow?.isVisible == false, "superseded selection capture cannot reopen a window")
        captureSelectionAsSnippet()
        enter("gg keep")
        drain(); drain()
        check(snippetEditor?.isVisible == false && !snippetMode, "cancelled capture cannot replace a draft")

        enter("ai one")
        activateSelected()
        activateSelected()
        waitUntil { !Probe.pending.isEmpty }
        drain()
        check(Probe.pending.count == 1, "double Return sends one AI request")
        enter("ai two")
        activateSelected()
        waitUntil { Probe.pending.count == 2 }
        Probe.pending.removeLast().respond("new")
        waitUntil { self.items.first?.preview == "new" }
        Probe.pending.removeLast().respond("old")
        waitUntil { self.loadAIHistory().count == 2 }
        check(items.first?.preview == "new", "late AI reply saved without replacing newer answer")
        enter("ai extra")
        activateSelected()
        waitUntil { Probe.pending.count == 1 }
        enter("ai ")
        moveSelection(1)
        Probe.pending.removeLast().respond("extra")
        waitUntil { self.loadAIHistory().count == 3 }
        deleteSelectedAIEntry()
        check(loadAIHistory().map(\.prompt) == ["extra", "one"], "delete the displayed history entry after a background insert")
        Probe.holdReplies = false

        enter("j duplicate")
        activateSelected()
        activateSelected()
        check(loadJNotes().filter { $0.text == "duplicate" }.count == 1, "one save per result activation")
        enter("j duplicate")
        activateSelected()
        check(loadJNotes().filter { $0.text == "duplicate" }.count == 2, "intentional identical save remains available")
        enter("j stale")
        Probe.duringSearch = { [weak self] in
            self?.activateSelected()
            self?.enter("gg keep")
        }
        enter("rf test")
        Probe.duringSearch = nil
        check(items.first?.title == "Google 搜索：keep", "nested input during recent files search")
        check(!loadJNotes().contains { $0.text == "stale" }, "Return during file loading cannot execute a previous command")
        chromeTabsCacheAt = nil
        enter("bt test")
        enter("gg keep")
        waitUntil { !self.chromeTabsLoading }
        check(items.first?.title == "Google 搜索：keep", "Chrome completion after leaving bt")
        enter(";;")
        enter("gg keep")
        drain()
        check(field.stringValue == "gg keep" && snippetEditor?.isVisible == false, "old snippet shortcut cannot take focus")
        snippetEditor?.orderOut(nil)
        enter("/help cfg tr")
        activateSelected()
        enter("gg keep")
        drain()
        check(field.stringValue == "gg keep" && items.first?.title == "Google 搜索：keep", "superseded help action")
        armPasteQueue(["a","b"])
        schedulePasteAdvance()
        armPasteQueue(["c","d"])
        drain(); drain()
        check(Probe.copied == "c", "old paste callback cannot advance a new queue")
        schedulePasteAdvance()
        copyToClipboard("manual")
        drain(); drain()
        check(Probe.copied == "manual", "delayed paste cannot replace a fresh copy")
        precondition(failures.isEmpty, failures.joined(separator: ", "))
    }

    private func waitUntil(_ condition: () -> Bool) {
        let deadline = Date(timeIntervalSinceNow: 5)
        while !condition() && Date() < deadline {
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.02))
        }
        precondition(condition(), "Timed out")
    }

    private func checkTerminal() {
        precondition(enter("t: ").title == "临时终端")
        precondition(enter("t: a\nb").title == "临时终端")
        precondition(enter("t: printf ok").title == "$ printf ok")
        let view = QuickTerminal(command: TerminalCommand("t: printf spark_test")!, panel: panel)
        let output = view.subviews.compactMap { ($0 as? NSScrollView)?.documentView as? NSTextView }.first!
        waitUntil { output.string.hasSuffix("spark_test") }
        view.removeFromSuperview()
        print("PASS: t: single-line guard, real zsh output")
    }

    func checkCommands(defaults: UserDefaults) throws {
        appDefaults = defaults
        board = SessionBoard(defaults: defaults)
        plugins = []
        buildPanel()
        checkTerminal()
        precondition(enter("123*456").title == "= 56088")
        activateSelected()
        precondition(Probe.copied == "56088")
        for query in ["12+", "12+(", "12+(3*", "12+(3*2)", "12+", "12", "1", ""] { enter(query) }
        checkAppHistory()
        try checkSearch()
        try checkSystem()
        try checkData()
        let home = URL(fileURLWithPath: CommandLine.arguments[1])
        plugins = try ["teams","wechat"].map { try SessionPlugin(folder: home.appendingPathComponent($0 + ".launcherplugin")) }
        UserDefaults.standard.setVolatileDomain(Dictionary(uniqueKeysWithValues: plugins.map { ($0.preference, true) }),
                                                forName: UserDefaults.argumentDomain)
        for cmd in ["wx", "微信", "tm"] {
            enter(cmd + " spark")
            waitUntil { self.items.first?.title == "Spark Test" }
            precondition(items.count == 1)
        }
        precondition(enter("tm /logout").title == "Sign out of Teams")
        enter("")
        plugins = []
        print("PASS: wx, 微信, tm, filtering and logout route with local fixtures")
        aiSession = Probe.session
        translationSession = Probe.session
        try checkAI()
        checkLateResults()
        // Opening Layouts refreshes the app index. Use a deterministic match for bare gg.
        apps = [SearchApp(name: "GG Demo", path: "/fixture.app", aliases: [], bundleID: "local.demo")]
        let queries = ["ai ", "/ai new", "gg c++", "/ggi 🚀", "12+", "1/0", "11*2",
                       "cb ", "pq -1", ";Hello", "", "/m j", "/help", "cfg tr", "lo dev",
                       "port -1", "coffee -1", "j ", "t: printf test", "gg"]
        for _ in 0..<25 {
            for query in queries { enter(query) }
            precondition(!snippetMode && displayedAppQuery == "gg" && items[0].title == "GG Demo")
        }
        enter("gg keep")
        let old = panel!, input = field!, results = table!
        recoverSearchPanel()
        precondition(panel !== old && field === input && table === results)
        precondition(field.window === panel && table.window === panel && field.stringValue == "gg keep")
        precondition(items[0].title == "Google 搜索：keep" && Probe.action.isEmpty)
        hidePanel()
        print("PASS: 500 rapid command switches, forced panel rebuild with query and results intact")
    }
}

@main
enum CommandTests {
    @MainActor static func main() throws {
        setbuf(stdout, nil)
        try BoundaryTests.run()
        NSApplication.shared.setActivationPolicy(.accessory)
        let app = AppDelegate()
        let suite = UUID().uuidString
        defer {
            UserDefaults.standard.removePersistentDomain(forName: suite)
            Probe.clipboard.releaseGlobally()
        }
        try app.checkCommands(defaults: UserDefaults(suiteName: suite)!)
    }
}
