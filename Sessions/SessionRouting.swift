import AppKit

extension AppDelegate {
    func handleSessionKey(_ event: NSEvent) -> Bool {
        guard panel.isKeyWindow, event.window === panel, board.visible || sessionFilter != nil else { return false }
        if let editor = panel.firstResponder as? NSTextView, editor.hasMarkedText() { return false }
        let context: SessionCommand.Context = board.visible ? (board.editing ? .editor : .board) : .list
        guard let action = board.bindings.command(for: event, in: context) else { return false }
        if event.isARepeat { return true }
        if context == .list && loadingSessions && !previewCommand && action != .back && action != .overview && action != .select {
            pendingSessionCommand = action
            openWhenLoaded = false
        } else {
            performSession(action)
        }
        return true
    }

    func performSession(_ action: SessionCommand) {
        func display() {
            sessionFilter = nil
            openWhenLoaded = false
            board.show(in: panel, plugins: plugins)
        }
        func choose(_ index: Int) {
            board.choose(index)
            field.stringValue = "ss "
            update(query: field.stringValue)
            panel.makeFirstResponder(field)
            field.currentEditor()?.moveToEndOfDocument(nil)
        }
        let key = items.indices.contains(table.selectedRow) ? items[table.selectedRow].session : nil
        switch action {
        case .select:
            activateSelected()
        case .overview:
            display()
        case .choose:
            choose(board.selected)
        case .slot(let index):
            if board.visible {
                if board.slots[index] == nil { choose(index) }
                else { board.focus(index, edit: true) }
            } else if let key {
                board.pin(key, to: index)
                display()
            } else { NSSound.beep() }
        case .reply:
            guard let key else { NSSound.beep(); return }
            guard let index = board.slots.firstIndex(of: key) ?? board.slots.firstIndex(of: nil) else {
                items[table.selectedRow].subtitle = "All slots full · choose a slot with " + board.bindings.label("slot1") + " … " + board.bindings.label("slot4")
                table.reloadData()
                return
            }
            board.pin(key, to: index, reply: true)
            board.markRead(key)
            display()
        case .remove:
            board.remove()
        case .send:
            board.send()
        case .open:
            guard let url = board.destination else { NSSound.beep(); return }
            board.focus(board.selected, edit: false)
            hidePanel(restoreFocus: false)
            NSWorkspace.shared.open(url)
        case .back:
            if board.picking != nil { display() }
            else if board.editing { board.focus(board.selected, edit: false) }
            else { hidePanel() }
        }
    }

    func showSessions(_ keyword: String) {
        let providers = plugins.filter { $0.enabled }
        if providers.isEmpty {
            items = agentStatusItems()
            reload()
            return
        }
        if sessionResults == nil && !loadingSessions { board.bindings = SessionBindings() }
        sessionFilter = keyword
        previewCommand = board.picking == nil && ["p", "pre", "preview"].contains(keyword.lowercased())
        if previewCommand {
            items = [Item(title: "Pinned conversations", subtitle: "Open the four-slot preview · 1–4 select a conversation", action: {})]
            reload()
            return
        }
        guard let results = sessionResults else {
            items = [Item(title: "Loading sessions…", subtitle: "", action: {})]
            reload()
            guard !loadingSessions else { return }
            loadingSessions = true
            Task { @MainActor [weak self] in
                let lists = await withTaskGroup(of: SessionList.self) { group in
                    for plugin in providers {
                        group.addTask { SessionList(plugin: plugin, rows: try? plugin.load()) }
                    }
                    var lists: [SessionList] = []
                    for await list in group { lists.append(list) }
                    return lists
                }
                guard let self else { return }
                self.loadingSessions = false
                guard self.panel.isVisible, let filter = self.sessionFilter else { return }
                self.sessionResults = lists.filter { $0.plugin.enabled }
                self.showSessions(filter)
                if let action = self.pendingSessionCommand {
                    self.pendingSessionCommand = nil
                    self.performSession(action)
                } else if self.openWhenLoaded, self.items.first?.opensApp == true {
                    self.activateSelected()
                }
            }
            return
        }

        let terms = keyword.split(whereSeparator: { $0.isWhitespace })
        let formatter = RelativeDateTimeFormatter()
        let now = Date()
        var matches: [(date: Double, item: Item)] = []
        var errors: [Item] = []
        for list in results {
            let name = list.plugin.manifest.name
            guard let rows = list.rows else {
                errors.append(Item(title: "\(name) unavailable", subtitle: "Check the app and sign in, then retry ss", action: {}))
                continue
            }
            let aliases = list.plugin.manifest.aliases?.joined(separator: " ") ?? ""
            for row in rows {
                let text = "\(name) \(aliases) \(row.project) \(row.title)"
                guard terms.allSatisfy({ text.localizedCaseInsensitiveContains(String($0)) }) else { continue }
                let when = formatter.localizedString(for: Date(timeIntervalSince1970: row.updatedAt), relativeTo: now)
                let key = board.remember(row, from: list.plugin)
                var subtitle = "\(name) · \(row.project) · \(when)"
                if let key {
                    let unread = board.unread(key, revision: row.revision) ? " · Unread" : ""
                    let help = board.picking.map { "\(board.bindings.label("select")) Pin to \($0 + 1)" } ??
                        "\(board.bindings.label("reply")) Reply · \(board.bindings.label("slot1"))…\(board.bindings.label("slot4")) Pin"
                    subtitle = "\(row.state ?? "Unknown")\(unread) · \(subtitle) · \(help)"
                }
                let item = Item(title: row.title, subtitle: subtitle, opensApp: true, session: key) {
                    NSWorkspace.shared.open(row.url)
                }
                matches.append((row.updatedAt, item))
            }
        }
        items = matches.sorted { $0.date > $1.date }.map { $0.item } + errors
        if keyword.isEmpty && board.picking == nil { items += agentStatusItems(includeSetup: false) }
        if items.isEmpty {
            items = [Item(title: "No matching sessions", subtitle: "Search by title, project or plugin", action: {})]
        }
        reload()
    }
}
