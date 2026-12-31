
@main
struct ScopeTests {
    @MainActor static func checkKeys(in folder: URL) throws {
        let file = folder.appendingPathComponent("keys.json")
        let bindings = SessionBindings(url: file)
        let contexts: [SessionCommand.Context] = [.board, .editor, .list, .reader]
        let special: [String: UInt16] = ["esc": 53, "tab": 48, "return": 36, "backspace": 51]
        let defaults = SessionCommand.defaults
        precondition(Set(defaults.map(\.id)).count == defaults.count)
        for binding in defaults {
            if binding.chord == "gd" {
                precondition(bindings.usesPreviewSequence)
                continue
            }
            let parts = binding.chord.components(separatedBy: "+")
            let key = parts.last!
            var flags: NSEvent.ModifierFlags = []
            if parts.contains("cmd") { flags.insert(.command) }
            if parts.contains("shift") { flags.insert(.shift) }
            if parts.contains("opt") { flags.insert(.option) }
            let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags,
                timestamp: 0, windowNumber: 0, context: nil, characters: key, charactersIgnoringModifiers: key,
                isARepeat: false, keyCode: special[key] ?? 0)!
            for context in contexts {
                let matches = defaults.filter { $0.chord == binding.chord && $0.contexts.contains(context) }
                precondition(matches.count <= 1)
                precondition(bindings.command(for: event, in: context) == matches.first?.command, binding.id)
            }
        }
        for (direction, targets) in [(SessionCommand.Direction.left, [-1,0,-1,2]),
                                     (.right, [1,-1,3,-1]), (.up, [-1,-1,0,1]), (.down, [2,3,-1,-1])] {
            precondition(bindings.movement(for: "cmd+shift+" + direction.rawValue) == direction)
            precondition((0..<4).map { direction.destination(from: $0) ?? -1 } == targets)
        }
        try Data(#"{"latest":"g"}"#.utf8).write(to: file)
        precondition(!SessionBindings(url: file).usesPreviewSequence)
        for invalid in [#"{"latest":"i"}"#, #"{"reply":""}"#, "{"] {
            try Data(invalid.utf8).write(to: file)
            let fallback = SessionBindings(url: file)
            precondition(fallback.label("latest") == "R" && fallback.label("reply") == "TAB")
        }
        print("PASS: \(defaults.count) session bindings, four contexts, grid edges and custom key conflicts")
    }

    @MainActor static func main() async throws {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let delegate = AppDelegate()
        let folder = URL(fileURLWithPath: CommandLine.arguments[1])
        try checkKeys(in: folder)
        let codex = try SessionPlugin(folder: folder.appendingPathComponent("Codex.launcherplugin"))
        let claude = try SessionPlugin(folder: folder.appendingPathComponent("Claude.launcherplugin"))
        let defaults = UserDefaults.standard
        defaults.setVolatileDomain([codex.preference: true, claude.preference: true], forName: UserDefaults.argumentDomain)
        let suite = UUID().uuidString
        defer { defaults.removePersistentDomain(forName: suite) }
        delegate.board = SessionBoard(defaults: UserDefaults(suiteName: suite)!)
        delegate.plugins = [codex, claude]
        func noLookup() -> [SessionPlugin] { fatalError("unrelated command loaded session plugins") }
        for command in ["wi app","WI", "bt", "bt abc", "/bt", "/wi", "sq", "scenery", "safer", "bm", "ai", "cfg", "tr", "lo"] {
            precondition(SessionScope.parse(command, plugins: noLookup()) == nil)
        }
        precondition(SessionScope.parse("ss", plugins: []) == .all)
        precondition(SessionScope.parse("sa", plugins: [codex]) == nil)
        precondition(SessionScope.parse("sc", plugins: [claude]) == nil)
        precondition(SessionScope.parse("sa", plugins: [claude,claude]) == nil)
        precondition(SessionScope.parse("sa", plugins: [claude])?.provider == claude.key)
        precondition(SessionScope.parse("sc", plugins: [codex])?.provider == codex.key)
        let chats = try claude.load()
        precondition(chats.count == 1 && chats[0].title == "Spark 示例 s2" && chats[0].state == "Done")
        precondition(SessionProject(claude, chats[0]) == nil)
        let id = chats[0].id!
        let history = try claude.history(id: id)
        precondition(history?.messages?.map(\.text) == ["Spark 示例 s2", "如何重试？"])
        let preview = try claude.preview(ids: [id])
        precondition(preview.first?.endsInQuestion == true && preview.first?.reply == "如何重试？")
        let project = SessionProject(codex, try codex.load()[0])!
        precondition(SessionProject(claude, project.source) == nil)
        precondition(delegate.board.projects.save("s", for: project) == nil)
        delegate.buildPanel()
        delegate.panel.animationBehavior = .none
        delegate.panel.orderFrontRegardless()
        defer { delegate.panel.orderOut(nil) }
        func enter(_ query: String) {
            delegate.field.stringValue = query
            delegate.update(query: query)
        }
        func waitForResults() async throws {
            for _ in 0..<300 {
                if !delegate.loadingSessions { return }
                try await Task.sleep(nanoseconds: 20_000_000)
            }
            fatalError("Session request timed out")
        }
        func keys() -> [String] { delegate.items.compactMap { $0.session?.provider } }
        enter("sc ")
        precondition(delegate.loadingSessions)
        let previous = delegate.sessionLoadID
        delegate.activateSelected()
        enter("gg keep")
        precondition(!delegate.openWhenLoaded && !delegate.loadingSessions && delegate.sessionLoadID != previous)
        try await Task.sleep(nanoseconds: 400_000_000)
        precondition(delegate.items[0].title == "Google 搜索：keep" && !delegate.board.reader.visible)
        print("PASS: leaving sc invalidates a pending load and Return")
        enter("sc ")
        try await waitForResults()
        precondition(keys() == [codex.key])
        let number = delegate.board.numbers[SessionID(provider: codex.key, id: id)]
        enter("ss ")
        enter("sa s2")
        try await waitForResults()
        try await Task.sleep(nanoseconds: 500_000_000)
        precondition(keys() == [claude.key])
        delegate.activateSelected()
        precondition(delegate.board.reader.visible)
        delegate.performSession(.back)
        enter("ss ")
        try await waitForResults()
        precondition(keys() == [claude.key, codex.key])
        precondition(number != nil && delegate.board.numbers[SessionID(provider: codex.key, id: id)] == number)
        enter("ss Spark")
        precondition(keys() == [claude.key, codex.key])
        enter("ss alias")
        precondition(delegate.items.count == 1 && delegate.items.first?.projectAction != nil)
        enter("ss s1")
        precondition(keys() == [codex.key])
        enter("ss p s1")
        precondition(delegate.board.live.keys.compactMap { $0?.provider } == [codex.key])
        enter("ss p 1 2")
        precondition(delegate.board.live.keys.compactMap { $0?.provider } == [codex.key, claude.key])
        enter("ss pre")
        precondition(delegate.previewCommand && !delegate.previewingLatest)
        enter("ss pp")
        try await waitForResults()
        precondition(delegate.board.live.keys.compactMap { $0?.provider } == [codex.key])
        enter("ss pp Spark")
        try await waitForResults()
        precondition(delegate.board.live.keys.compactMap { $0?.provider } == [codex.key])
        enter("sa ")
        try await waitForResults()
        precondition(keys() == [claude.key])
        func waitForReply(_ text: String) async throws {
            for _ in 0..<60 {
                try await Task.sleep(nanoseconds: 100_000_000)
                if let row = try claude.history(id: id), row.state == "Done", row.reply == "答复 " + text { return }
            }
            fatalError("Reply missing: " + text)
        }
        // Follow the same action paths as Tab, Return and expanded reader.
        delegate.activateSelected()
        precondition(delegate.board.reader.visible)
        delegate.performSession(.reply)
        delegate.board.reader.setDraft("阅读器\n继续")
        delegate.performSession(.send)
        delegate.performSession(.send)
        try await waitForReply("阅读器\n继续")
        let sent = try String(contentsOf: folder.appendingPathComponent("local/sent"), encoding: .utf8)
        let submissions = try sent.split(separator: "\n").map { try JSONDecoder().decode([String].self, from: Data($0.utf8)) }
        precondition(submissions.filter { $0 == [id, "阅读器\n继续"] }.count == 1)
        print("PASS: duplicate send at the reader submits a single local message")
        precondition(delegate.board.reader.draft.isEmpty)
        delegate.board.reader.read()
        delegate.performSession(.back)
        delegate.board.replyInPreview()
        precondition(delegate.board.sidebar.replyKey?.provider == claude.key)
        let mode = folder.appendingPathComponent("local/mode")
        try "logout".write(to: mode, atomically: true, encoding: .utf8)
        delegate.board.sidebar.setDraft("侧边栏")
        delegate.performSession(.send)
        try await Task.sleep(nanoseconds: 800_000_000)
        precondition(delegate.board.sidebar.draft == "侧边栏")
        try "".write(to: mode, atomically: true, encoding: .utf8)
        delegate.performSession(.send)
        try await waitForReply("侧边栏")
        delegate.board.sidebar.endReply()
        delegate.performSession(.reply)
        precondition(delegate.board.visible && delegate.board.editing)
        precondition(delegate.board.slots[delegate.board.selected]?.provider == claude.key)
        delegate.field.stringValue = "卡片"
        delegate.performSession(.send)
        try await waitForReply("卡片")
        delegate.board.hide()
        print("PASS: unrelated commands bypassed, three editors, failed draft restored, retry")
        defaults.setVolatileDomain([codex.preference: true, claude.preference: false], forName: UserDefaults.argumentDomain)
        enter("sa ")
        precondition(keys().isEmpty && delegate.items[0].title.contains("未启用"))
        enter("ss ")
        try await waitForResults()
        precondition(keys() == [codex.key])
        print("PASS: plugin isolation, history, reader, rapid switching, aliases, numbering, pp, disabled plugin")
    }
}
