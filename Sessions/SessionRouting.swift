import AppKit

extension AppDelegate {
    private var latestProjectQuery: String? {
        guard board.picking == nil, let parts = sessionFilter?.split(maxSplits: 1, whereSeparator: \.isWhitespace),
              parts.first?.lowercased() == "pp" else { return nil }
        return parts.count == 2 ? parts[1].trimmingCharacters(in: .whitespaces) : ""
    }
    var previewingLatest: Bool { latestProjectQuery != nil }

    private func acceptsPreviewMovement(_ event: NSEvent) -> Bool {
        guard previewCommand, board.live.visible else { return false }
        let separator = field.stringValue.last?.isWhitespace == true
        if let project = latestProjectQuery { return project.isEmpty && !separator }
        guard let group = sessionFilter.flatMap(SessionPreview.init) else { return false }
        // A completed number (including an alias such as l2) is navigable. While
        // entering an alias, keep its letters in the field instead.
        if separator {
            guard let letter = event.charactersIgnoringModifiers?.lowercased() else { return false }
            return !board.projects.aliases.values.contains { $0.hasPrefix(letter) }
        }
        return group.arguments.isEmpty || group.arguments.last?.last?.isNumber == true
    }

    private func acceptsGridNavigation(_ event: NSEvent) -> Bool {
        board.visible || (board.live.visible && board.picking != nil && sessionFilter == "") || acceptsPreviewMovement(event)
    }

    func handleSessionKey(_ event: NSEvent) -> Bool {
        // Every intervening key cancels the prefix, including keys handled by an editor.
        let prefix = board.previewPrefix
        board.previewPrefix = nil
        guard panel.isKeyWindow, event.window === panel, board.visible || sessionFilter != nil else { return false }
        // Global key monitors do not receive events consumed by this panel.
        cancelCommandTap()
        if let editor = panel.firstResponder as? NSTextView, editor.hasMarkedText() { return false }
        if let prompt = projectPrompt {
            if event.keyCode == 53 {
                guard !prompt.sending else { return true }
                prompt.dismiss()
                projectPrompt = nil
                resumeSessionUpdates()
                return true
            }
            if [36, 76].contains(event.keyCode) {
                if prompt.composer != nil && event.modifierFlags.contains(.shift) { return prompt.sending }
                if !event.isARepeat { prompt.submit?() }
                return true
            }
            return event.keyCode == 48 || prompt.sending
        }
        if board.reader.visible {
            let writing = board.reader.composing
            if !writing && board.reader.navigate(event) { return true }
            guard let action = board.bindings.command(for: event, in: writing ? .editor : .reader) else { return false }
            if !event.isARepeat { performSession(action) }
            return true
        }
        if board.sidebar.composing {
            let action = board.bindings.command(for: event, in: .editor)
            if action == .newChat { if !event.isARepeat { newProjectChat() }; return true }
            if action == .back { board.sidebar.endReply(); return true }
            if action == .send {
                if !event.isARepeat { board.send() }
                return true
            }
            // The editor owns text, arrow keys and Shift+Return, including IME input.
            return event.keyCode == 48 || action != nil
        }
        if board.sidebar.focused, board.sidebar.handleJump(event) { return true }
        if !board.editing, board.sidebar.key != nil, event.keyCode == 116 || event.keyCode == 121 {
            board.sidebar.page(down: event.keyCode == 121)
            return true
        }
        let context: SessionCommand.Context = board.visible ? (board.editing ? .editor : .board) : .list
        let plain = event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty
        // Only start gd where the grid owns navigation. The reader and sidebar
        // own gg / Shift-G, and a search or reply must keep its text.
        if plain, !board.editing, !board.sidebar.focused, let key = board.sidebar.key,
           let letter = event.charactersIgnoringModifiers?.lowercased(),
           letter == "g" || letter == "d", board.bindings.usesPreviewSequence {
            if letter == "g", acceptsGridNavigation(event) {
                if board.picking != nil && board.projects.aliases.values.contains(where: { $0.hasPrefix("g") }) {
                    return false
                }
                if !event.isARepeat { board.previewPrefix = (event.timestamp, key) }
                return true
            }
            if letter == "d", let prefix, prefix.key == key, !event.isARepeat,
               (0..<0.7).contains(event.timestamp - prefix.time), board.visible || board.live.visible {
                performSession(.focusPreview)
                return true
            }
        }
        if board.live.visible, !board.sidebar.focused, previewCommand,
           board.bindings.command(for: event, in: .board) == .switchProject,
           board.live.projectPicker != nil || (field.stringValue.last?.isWhitespace == false && acceptsPreviewMovement(event)) {
            if !event.isARepeat { performSession(.switchProject) }
            return true
        }
        if plain, !board.editing, board.sidebar.focused || board.live.visible,
           case .move(let direction) = board.bindings.command(for: event, in: .board) {
            if board.sidebar.focused {
                board.sidebar.navigate(direction)
                return true
            }
            if acceptsGridNavigation(event) {
                // Reopening Launcher selects the query. Navigation must not replace it.
                if let editor = field.currentEditor(), editor.selectedRange.length > 0 {
                    editor.moveToEndOfDocument(nil)
                }
                if !event.isARepeat { performSession(.move(direction)) }
                return true
            }
        }
        if !board.editing, plain, (123...126).contains(event.keyCode) {
            let direction = [SessionCommand.Direction.left, .right, .down, .up][Int(event.keyCode - 123)]
            if board.sidebar.focused {
                board.sidebar.navigate(direction)
                return true
            }
            // Preserve normal text navigation inside a query and candidate selection in an open menu.
            if !board.visible, direction == .left || direction == .right, let editor = field.currentEditor() {
                let range = editor.selectedRange
                if range.length > 0 || (range.location != 0 && range.location != editor.string.utf16.count) { return false }
            }
            if board.visible || board.live.visible {
                if board.choosingCandidate && board.live.projectPicker == nil && (direction == .up || direction == .down) { return false }
                if !event.isARepeat { performSession(.move(direction)) }
                return true
            }
            if direction == .left, board.sidebar.key != nil {
                board.sidebar.focus()
                return true
            }
        }
        if board.live.visible, board.bindings.command(for: event, in: .editor) == .open {
            if !previewingLatest && (board.picking != nil || board.previewIndex != nil || previewCommand) {
                if !event.isARepeat { performSession(.overview) }
                return true
            }
            if !event.isARepeat, let url = board.previewDestination {
                if url.scheme == "spark-reader" { performSession(.expand); return true }
                hidePanel(restoreFocus: false)
                SessionLink.open(url)
            }
            return true
        }
        if board.sidebar.focused {
            let action = board.bindings.command(for: event, in: context)
            if action == .reply {
                if !event.isARepeat { board.replyInPreview() }
                return true
            }
            if plain && [36, 76].contains(event.keyCode) || action == .expand {
                if !event.isARepeat { performSession(.expand) }
                return true
            }
            if action == .back { board.sidebar.leave(); return true }
            if action == .newChat { if !event.isARepeat { newProjectChat() }; return true }
            // Do not let board actions (pin, remove, open) act behind the focused transcript.
            return plain || action != nil
        }
        if board.live.visible, case .move(let direction) = board.bindings.command(for: event, in: .editor) {
            if !event.isARepeat { performSession(.move(direction)) }
            return true
        }
        guard let action = board.bindings.command(for: event, in: context) else { return false }
        if action == .toggleDropdown && !board.live.visible { return false }
        if event.isARepeat { return true }
        if context == .list && loadingSessions && (!previewCommand || action == .newChat)
            && ![.back, .overview, .select, .focusPreview].contains(action) {
            pendingSessionCommand = action
            openWhenLoaded = false
        } else {
            performSession(action)
        }
        return true
    }

    func stageSession(_ key: SessionID) {
        guard board.acceptCandidate(key) else { NSSound.beep(); return }
        field.stringValue = sessionScope.rawValue + " "
        showSessions("")
        panel.makeFirstResponder(field)
        field.currentEditor()?.moveToEndOfDocument(nil)
    }

    func performSession(_ action: SessionCommand) {
        guard projectPrompt == nil else { return }
        if let special = selectedProjectAction, action == .reply || action == .select {
            showProjectPrompt(special)
            return
        }
        if board.reader.visible {
            switch action {
            case .newChat: newProjectChat()
            case .reply: board.reader.beginReply()
            case .send: board.send()
            case .slot(let index): board.switchReader(to: index)
            case .move(let direction): board.moveReader(direction)
            case .open:
                if board.readerDestination?.scheme == "spark-reader" { return }
                guard let url = board.readerDestination else { NSSound.beep(); return }
                hidePanel(restoreFocus: false)
                SessionLink.open(url)
            case .expand, .back:
                if action == .back && board.reader.composing {
                    board.reader.read()
                    return
                }
                board.closeReader()
                if !previewCommand && sessionFilter != nil && board.picking == nil {
                    board.stopLive()
                    refreshPreview()
                    if let lists = sessionResults { refreshSessionList(lists) }
                }
            default: break
            }
            return
        }
        func display() {
            sessionFilter = nil
            openWhenLoaded = false
            board.show(in: panel, input: field, plugins: plugins)
        }
        func choose(_ index: Int, group: Bool = false) {
            board.choose(index, group: group)
            field.stringValue = sessionScope.rawValue + (group ? " p " : " ")
            update(query: field.stringValue)
            panel.makeFirstResponder(field)
            field.currentEditor()?.moveToEndOfDocument(nil)
        }
        let key = items.indices.contains(table.selectedRow) ? items[table.selectedRow].session : nil
        if action == .reply && board.live.visible {
            if loadingSessions { pendingSessionCommand = .reply; return }
            board.replyInPreview()
            return
        }
        if previewingLatest {
            // Keep the saved board intact until the user explicitly confirms.
            switch action {
            case .select:
                if loadingSessions { pendingSessionCommand = .select; return }
                guard board.confirmPreview() else { NSSound.beep(); return }
                field.stringValue = sessionScope.rawValue + " p"
                display()
                return
            case .back:
                pendingSessionCommand = nil
                field.stringValue = sessionScope.rawValue + " p"
                if board.hasSavedLayout { display() }
                else { update(query: field.stringValue) }
                return
            case .slot(let slot):
                board.switchReader(to: slot)
                return
            case .overview: return
            default: break
            }
        }
        switch action {
        case .focusPreview:
            // The sidebar already follows the highlighted chat, including the right column.
            board.sidebar.focus()
        case .insertChat:
            guard board.visible, !board.editing, board.slots[board.selected] == nil,
                  let project = board.emptySlotProject() else { NSSound.beep(); return }
            showProjectPrompt(.create(project))
        case .switchProject:
            if sessionScope.sessionOnly { NSSound.beep(); return }
            if board.live.projectPicker != nil {
                if !board.choosingCandidate { board.toggleDropdown() }
                performSession(.move(.down))
                return
            }
            pendingSessionCommand = nil
            openWhenLoaded = false
            board.live.pendingMoves.removeAll()
            field.stringValue = sessionScope.rawValue + " pp"
            showSessions("pp", openingProjects: true)
            panel.makeFirstResponder(field)
            field.currentEditor()?.moveToEndOfDocument(nil)
        case .latest:
            field.stringValue = sessionScope.rawValue + " pp"
            update(query: field.stringValue)
            panel.makeFirstResponder(field)
            field.currentEditor()?.moveToEndOfDocument(nil)
        case .newChat: newProjectChat()
        case .expand:
            if !board.visible && !board.live.visible {
                guard let key else { NSSound.beep(); return }
                board.listRefresh?.cancel()
                board.showLive([key], in: panel, field: field, table: table, plugins: plugins)
                board.live.cursor = 0
            }
            board.expand()
        case .toggleDropdown:
            board.toggleDropdown()
        case .select:
            if loadingSessions && previewCommand { pendingSessionCommand = .select; return }
            activateSelected()
        case .overview:
            let preview = sessionFilter.flatMap(SessionPreview.init)
            if loadingSessions && sessionResults == nil {
                pendingSessionCommand = .overview
                return
            }
            if board.picking != nil {
                board.commitPicks()
            } else if preview != nil {
                // A highlighted row is only a preview until Return accepts it.
                if board.live.originalCursor != nil { board.highlightCandidate(nil) }
                guard board.confirmPreview() else { NSSound.beep(); return }
            } else if !board.hasSavedLayout && !board.live.visible {
                // Command+P from the list confirms the same initial group as Return.
                let first = initialSessions(items)
                if !first.isEmpty { board.pinGroup(first) }
            }
            display()
        case .chooseGroup:
            choose(board.selected, group: true)
        case .choose:
            choose(board.selected)
        case .move(let direction):
            if board.sidebar.composing { return }
            if board.sidebar.focused { board.sidebar.navigate(direction); return }
            if loadingSessions && board.live.visible && board.live.keys.isEmpty {
                board.live.pendingMoves.append(direction)
                return
            }
            if board.live.projectPicker != nil, board.choosingCandidate, direction == .down || direction == .up {
                board.moveProject(direction == .down ? 1 : -1)
                return
            }
            if let slot = board.picking {
                if let next = direction.destination(from: slot) { board.targetSlot(next) }
                return
            }
            if direction == .left, !board.editing, let slot = board.activeSlot,
               slot.isMultiple(of: 2), board.sidebar.key != nil {
                board.sidebar.focus()
                return
            }
            if board.live.visible { board.movePreview(direction); return }
            guard board.visible, let index = direction.destination(from: board.selected) else { return }
            board.focus(index, edit: board.editing)
        case .slot(let index):
            if board.picking != nil, let key {
                board.targetSlot(index)
                stageSession(key)
            } else if board.visible {
                if board.slots[index] == nil { choose(index) }
                else { board.focus(index, edit: true) }
            } else if let key {
                board.pin(key, to: index)
                display()
            } else { NSSound.beep() }
        case .reply:
            if board.visible {
                guard board.slots[board.selected] != nil else { choose(board.selected); return }
                board.focus(board.selected, edit: true)
                return
            }
            guard let key else { NSSound.beep(); return }
            if plugins.contains(where: { $0.key == key.provider && !$0.supports("send") }) {
                performSession(.expand)
                return
            }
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
            if url.scheme == "spark-reader" { performSession(.expand); return }
            if let key = board.slots[board.selected] { board.markRead(key) }
            board.focus(board.selected, edit: false)
            hidePanel(restoreFocus: false)
            SessionLink.open(url)
        case .back:
            if board.picking != nil { display() }
            else if board.editing { board.focus(board.selected, edit: false) }
            else { hidePanel() }
        }
    }

    private static func fetchSessions(_ providers: [SessionPlugin], pins: Set<SessionID>, latest: Bool = false) async -> [SessionList] {
        await withTaskGroup(of: SessionList.self) { group in
            for plugin in providers {
                group.addTask {
                    let indexOnly = latest && plugin.supports("projectIndex")
                    var list = SessionList(plugin: plugin, rows: try? plugin.load(projectIndex: indexOnly), indexOnly: indexOnly)
                    if list.rows != nil { list.hidden = plugin.hidden(pins.subtracting(list.keys), missingPins: true) }
                    return list
                }
            }
            var lists: [SessionList] = []
            for await list in group { lists.append(list) }
            return lists
        }
    }

    private func applySessionLists(_ lists: [SessionList]) {
        sessionResults = lists
        board.reconcileArchives(Set(lists.flatMap(\.hidden)), active: Set(lists.flatMap(\.keys)))
    }

    private func resumeSessionUpdates() {
        guard let lists = sessionResults, sessionFilter != nil else { return }
        if !board.live.visible { refreshSessionList(lists) }
        else if !previewingLatest { watchCandidateArchives(lists) }
    }

    private func removeArchived(_ hidden: Set<SessionID>) {
        guard !hidden.isEmpty else { return }
        sessionResults = sessionResults?.map { list in
            let rows = list.rows?.filter { row in
                guard let id = row.id else { return true }
                return !hidden.contains(SessionID(provider: list.plugin.key, id: id))
            }
            return SessionList(plugin: list.plugin, rows: rows, indexOnly: list.indexOnly)
        }
        guard let query = sessionFilter, sessionResults != nil, projectPrompt == nil else { return }
        let selected = items.indices.contains(table.selectedRow) ? items[table.selectedRow].session : nil
        if board.live.visible && !previewCommand && board.picking == nil && !board.reader.visible {
            board.stopLive()
        }
        showSessions(query, preserving: selected, justFetched: true)
    }

    // The menu keeps its ordering while the user types. Check only archive flags,
    // without reloading messages or changing the selection on each poll.
    private func watchCandidateArchives(_ lists: [SessionList]) {
        board.listRefresh?.cancel()
        let watched = lists.filter { $0.plugin.supports("archivedIDs") && !$0.keys.isEmpty }
        guard !watched.isEmpty else { return }
        board.listRefresh = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(nanoseconds: 5_000_000_000) } catch { return }
                guard let self, self.panel.isVisible, self.board.live.visible,
                      self.sessionFilter != nil, self.projectPrompt == nil else { return }
                let hidden = await Task.detached {
                    Set(watched.flatMap { $0.plugin.hidden($0.keys) })
                }.value
                guard !Task.isCancelled else { return }
                if !hidden.isEmpty {
                    self.board.reconcileArchives(hidden)
                    self.removeArchived(hidden)
                    return
                }
            }
        }
    }

    // Poll only opt-in providers while the list is visible. Keep Return and
    // Tab targeting the selected chat while a background refresh is in flight.
    private func refreshSessionList(_ lists: [SessionList]) {
        board.listRefresh?.cancel()
        let live = lists.map(\.plugin).filter { $0.supports("liveStatus") }
        guard !live.isEmpty, !board.live.visible else { return }
        board.listRefresh = Task { @MainActor [weak self] in
            do { try await Task.sleep(nanoseconds: 5_000_000_000) } catch { return }
            guard let self, self.panel.isVisible, self.sessionFilter != nil,
                  !self.previewCommand, self.sessionResults != nil, !self.loadingSessions else { return }
            let updates = await Self.fetchSessions(live.filter { $0.enabled }, pins: Set(self.board.slots.compactMap { $0 }))
            guard !Task.isCancelled, self.panel.isVisible, let query = self.sessionFilter,
                  !self.previewCommand, self.sessionResults != nil, !self.loadingSessions else { return }
            let selected = self.table.selectedRow
            let key = self.items.indices.contains(selected) ? self.items[selected].session : nil
            self.applySessionLists(lists.filter { $0.plugin.enabled }.map { list in
                updates.first { $0.plugin.key == list.plugin.key } ?? list
            })
            self.showSessions(query, preserving: key)
        }
    }

    func showSessions(_ keyword: String, preserving selected: SessionID? = nil, justFetched: Bool = false,
                      createdLayout: [SessionID?]? = nil, openingProjects: Bool = false) {
        if openingProjects {
            board.live.projectPicker = SessionProjectPicker(current: board.activeProject())
        } else if !justFetched || createdLayout != nil {
            board.live.projectPicker = nil
        }
        board.archiveChanged = { [weak self] hidden in self?.removeArchived(hidden) }
        sessionFilter = keyword
        let providers = plugins.filter { sessionScope.accepts($0, latest: previewingLatest) && $0.enabled }
        // Invalidate pending loads as well as cached rows when switching sources.
        let keys = providers.map { $0.key }
        if sessionProviders != keys {
            sessionProviders = keys
            sessionLoadID = UUID()
            loadingSessions = false
            sessionResults = nil
            board.listRefresh?.cancel()
            board.previewIndex = nil
        }
        if providers.isEmpty {
            board.stopLive()
            sessionFilter = nil
            previewCommand = false
            let name = sessionScope.name
            items = sessionScope == .all ? agentStatusItems() :
                [Item(title: name + " 插件未启用", subtitle: "请在 Spark 设置 → Plugins 中安装并启用", action: {})]
            reload()
            return
        }
        if sessionResults == nil && !loadingSessions { board.bindings = SessionBindings() }
        let preview = board.picking == nil ? SessionPreview(keyword) : nil
        previewCommand = preview != nil || previewingLatest
        if previewingLatest {
            // The board's cached list may be hours old. Only the card contents refresh in place.
            board.listRefresh?.cancel()
            if !justFetched && !board.live.latest { sessionResults = nil }
        } else if sessionResults?.contains(where: \.indexOnly) == true {
            sessionResults = nil
        }
        if !previewCommand && board.picking == nil { board.stopLive() }
        board.selection = .current
        if sessionResults == nil || preview == nil { board.previewIndex = nil }
        guard let results = sessionResults else {
            if previewingLatest {
                board.showLatest([], heading: "正在读取最近更新的对话…", in: panel, field: field, table: table, plugins: providers)
            } else if preview != nil || board.picking != nil {
                board.showLive([], in: panel, field: field, table: table, plugins: providers)
            }
            let title = preview == nil ? "Loading sessions…" : "正在读取对话编号…"
            let hint = preview == nil ? "" : "输入 1–4 个编号，例如 ss p 1 2 3 4 · 回车固定当前预览"
            items = [Item(title: title, subtitle: hint, action: {})]
            reload()
            if board.live.visible && !previewingLatest { board.setCandidates(items, heading: "正在读取对话…") }
            guard !loadingSessions else { return }
            loadingSessions = true
            let loadID = sessionLoadID
            let latest = previewingLatest
            let pins = Set(board.slots.compactMap { $0 })
            Task { @MainActor [weak self] in
                let lists = await Self.fetchSessions(providers, pins: pins, latest: latest)
                guard let self, self.sessionLoadID == loadID else { return }
                self.loadingSessions = false
                guard self.panel.isVisible, let filter = self.sessionFilter else { return }
                // Typing "ss pp" can cross modes while the normal list is in flight.
                if latest != self.previewingLatest && lists.contains(where: {
                    $0.indexOnly || ($0.plugin.supports("projectIndex") && ($0.rows?.count ?? 0) >= 100)
                }) {
                    self.showSessions(filter, openingProjects: self.board.live.projectPicker != nil)
                    return
                }
                self.applySessionLists(lists.filter { $0.plugin.enabled })
                self.showSessions(filter, justFetched: true)
                let moves = self.board.live.pendingMoves
                self.board.live.pendingMoves.removeAll()
                for direction in moves where self.board.live.visible {
                    self.performSession(.move(direction))
                }
                if let action = self.pendingSessionCommand {
                    self.pendingSessionCommand = nil
                    self.performSession(action == .select && self.board.sidebar.focused ? .expand : action)
                } else if self.openWhenLoaded, self.items.first?.opensApp == true || self.items.first?.projectAction != nil {
                    self.activateSelected()
                }
            }
            return
        }

        if let query = latestProjectQuery {
            let projects = board.projects
            var scope: SessionProject?
            var issue: String?
            if !query.isEmpty {
                let sources = results.flatMap { list in
                    (list.rows ?? []).compactMap { SessionProject(list.plugin, $0) }
                }.sorted { $0.source.updatedAt > $1.source.updatedAt }
                let matches = projects.matching(query, in: projects.unique(sources))
                if matches.count == 1 { scope = matches[0] }
                else if matches.isEmpty { issue = "没有匹配的项目" }
                else {
                    let names = matches.prefix(3).map { projects.label($0) }.joined(separator: "、")
                    issue = "请补全项目名或路径 · " + names
                }
            }
            let latest = results.flatMap { list in
                (list.rows ?? []).compactMap { row -> (key: SessionID, date: Double, project: SessionProject?)? in
                    guard issue == nil else { return nil }
                    let project = SessionProject(list.plugin, row)
                    if let scope, project?.key != scope.key { return nil }
                    guard let key = board.remember(row, from: list.plugin, indexOnly: list.indexOnly) else { return nil }
                    return (key, row.updatedAt, project)
                }
            }.sorted {
                if $0.date != $1.date { return $0.date > $1.date }
                return ($0.key.provider, $0.key.id) < ($1.key.provider, $1.key.id)
            }
            var seen = Set<SessionID>()
            let ordered = latest.filter { seen.insert($0.key).inserted }
            let keys = ordered.map(\.key)
            board.numbers.register(keys)
            var ranked = keys
            if let picker = board.live.projectPicker {
                picker.populate(ordered.compactMap { row in row.project.map { (row.key, $0) } })
                let selected = picker.select(picker.index)
                scope = selected?.project
                ranked = selected?.keys ?? []
                if selected == nil { issue = "没有可切换的项目" }
                watchCandidateArchives(results)
            }
            let layout = createdLayout.map { (keys: $0, cursor: board.live.cursor) } ?? board.recentLayout(ranked)
            let ids = board.layoutNumbers(layout.keys)
            let failed = results.contains { $0.rows == nil }
            let label = scope.map {
                projects.label($0) + " · "
            } ?? ""
            let empty = failed ? "读取失败，原布局已保留" : (issue ?? "没有可预览的对话")
            let heading = layout.keys.isEmpty ? empty : label + (createdLayout == nil ? "最近更新   " : "当前预览   ") + ids
            board.showLatest(layout.keys, heading: heading, in: panel, field: field, table: table, plugins: providers,
                             cursor: layout.cursor, project: scope.map { projects.tag($0) })
            items = [Item(title: heading, subtitle: "", action: {})]
            reload()
            return
        }
        if let preview {
            watchCandidateArchives(results)
            // Keep the numbered candidates fixed while typing the group.
            if let index = board.previewIndex {
                showGroup(preview, index: index)
                return
            }
        }
        let filter = board.picking != nil && keyword.hasPrefix("/") ? String(keyword.dropFirst()) : keyword
        var terms = preview == nil ? filter.split(whereSeparator: { $0.isWhitespace }).map(String.init) : []
        let projects = board.projects
        let sources = results.flatMap { list in
            (list.rows ?? []).compactMap { SessionProject(list.plugin, $0) }
        }.sorted { $0.source.updatedAt > $1.source.updatedAt }
        projects.register(sources)
        let unique = projects.unique(sources)
        if terms.first?.lowercased() == "alias", board.picking == nil {
            board.listRefresh?.cancel()
            terms.removeFirst()
            items = unique.compactMap { project in
                let label = projects.label(project)
                guard terms.allSatisfy({ (label + " " + project.location).localizedCaseInsensitiveContains($0) }) else { return nil }
                return Item(title: label, subtitle: "Tab 编辑别名  ·  ⌘N 新对话  ·  \(project.location)",
                            projectAction: .alias(project), action: {})
            }
            if items.isEmpty {
                items = [Item(title: "没有匹配的项目", subtitle: "检查项目名称或启用支持项目目录的插件", action: {})]
            }
            reload()
            return
        }
        if preview == nil { refreshSessionList(results) }
        let word = terms.first?.lowercased() ?? ""
        let named = unique.filter { $0.source.project.lowercased() == word }
        let scoped = unique.first { projects.aliases[$0.key] == word }
        let shortcut = sessionScope.sessionOnly ? nil : projects.shortcut(word)
        if !sessionScope.sessionOnly && shortcut == nil && projects.isShortcut(word) && board.picking == nil {
            items = [Item(title: "当前没有 \(word) 对应的对话", subtitle: "输入 ss 和项目别名查看编号", action: {})]
            reload()
            return
        }
        if scoped != nil || shortcut != nil { terms.removeFirst() }
        let formatter = RelativeDateTimeFormatter()
        let now = Date()
        var matches: [(waiting: Bool, date: Double, item: Item)] = []
        var errors: [Item] = []
        var ordered: [(waiting: Bool, date: Double, key: SessionID)] = []
        let help = board.picking.map { "\(board.bindings.label("select")) 选入第 \($0 + 1) 格并继续" } ??
            "\(board.bindings.label("reply")) 回复 · \(board.bindings.label("slot1"))…\(board.bindings.label("slot4")) 固定"
        for list in results {
            let name = list.plugin.manifest.name
            guard let rows = list.rows else {
                let hint = list.plugin.supports("sessionOnly") ? "请检查本机会话目录的读取权限" : "Check the app and sign in, then retry ss"
                errors.append(Item(title: "\(name) unavailable", subtitle: hint, action: {}))
                continue
            }
            let aliases = list.plugin.manifest.aliases?.joined(separator: " ") ?? ""
            for row in rows {
                let text = "\(name) \(aliases) \(row.project) \(row.title)"
                let key = board.remember(row, from: list.plugin)
                let unread = key.map { board.unread($0, revision: row.revision) } ?? false
                let status = SessionStatus(row, unread: unread)
                if let key, board.numbers[key] == nil { ordered.append((status.waiting, row.updatedAt, key)) }
                if preview != nil && key == nil { continue }
                let project = SessionProject(list.plugin, row)
                if let scoped, project?.key != scoped.key { continue }
                if let shortcut, key != shortcut { continue }
                guard terms.allSatisfy({ status.matches($0, text: text) }) else { continue }
                let when = formatter.localizedString(for: Date(timeIntervalSince1970: row.updatedAt), relativeTo: now)
                let label = project.map { projects.label($0, numbered: true) } ?? row.project
                var title = label.isEmpty ? row.title : "\(label)  ·  \(row.title)"
                var subtitle = "\(name) · \(when)"
                if project != nil && list.plugin.supports("create") { subtitle += " · \(board.bindings.label("newChat")) 新对话" }
                if key != nil || row.state != nil { title = "\(status.icon) \(status.label)   \(title)" }
                if key != nil && preview == nil {
                    subtitle += list.plugin.supports("send") ? " · " + help : " · 回车阅读 · 只读"
                }
                let item = Item(title: title, subtitle: subtitle, opensApp: true, session: key,
                                projectTag: project.map { projects.tag($0, numbered: true) }) {
                    SessionLink.open(row.url)
                }
                matches.append((status.waiting, row.updatedAt, item))
            }
        }
        // Number the full index even when the first query is filtered.
        board.numbers.register(ordered.sorted {
            if $0.waiting != $1.waiting { return $0.waiting }
            if $0.date != $1.date { return $0.date > $1.date }
            return ($0.key.provider, $0.key.id) < ($1.key.provider, $1.key.id)
        }.map { $0.key })
        items = matches.sorted {
            if $0.waiting != $1.waiting { return $0.waiting }
            return $0.date > $1.date
        }.map { $0.item } + errors
        var available: [Int: SessionID] = [:]
        for index in items.indices {
            guard let key = items[index].session, let number = board.numbers[key] else { continue }
            available[number] = key
            items[index].title = "#\(number)  " + items[index].title
        }
        if let preview {
            let index = SessionPreview.Index(rows: items, available: available)
            board.previewIndex = index
            showGroup(preview, index: index, createdLayout: createdLayout)
            if let selected, let row = items.firstIndex(where: { $0.session == selected }) {
                table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
                table.scrollRowToVisible(row)
            }
            return
        }
        if board.picking == nil, shortcut == nil, !word.isEmpty,
           let project = scoped ?? (named.count == 1 ? named.first : nil),
           (scoped != nil ? terms.isEmpty : terms.count == 1), project.plugin.supports("create") {
            items.insert(Item(title: "＋  \(projects.label(project))  ·  新建对话",
                              subtitle: "Enter 输入第一条消息  ·  \(project.location)",
                              projectAction: .create(project), action: {}), at: 0)
        }
        if sessionScope == .all && keyword.isEmpty && board.picking == nil { items += agentStatusItems(includeSetup: false) }
        if items.isEmpty, keyword.isEmpty, let provider = sessionScope.provider,
           let hint = providers.first(where: { $0.key == provider })?.manifest.emptyHint {
            items = [Item(title: "暂无 " + sessionScope.name + " 会话", subtitle: hint, action: {})]
        }
        if items.isEmpty {
            items = [Item(title: "没有匹配的对话", subtitle: "ss wait 待处理 · ss run 运行中 · ss unread 未读 · ss ? 末尾问句", action: {})]
        }
        if board.picking != nil {
            if keyword.isEmpty && board.live.staged != nil {
                // A neutral selection keeps the next slot unchanged until the user moves down.
                items.insert(Item(title: "继续选择", subtitle: "", action: {}), at: 0)
            }
            board.showLive(board.workingSlots, in: panel, field: field, table: table, plugins: providers)
        }
        if let selected, let index = items.firstIndex(where: { $0.session == selected }) {
            table.reloadData()
            table.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
            table.scrollRowToVisible(index)
            refreshPreview()
        } else {
            reload()
        }
        if let slot = board.picking {
            watchCandidateArchives(results)
            let heading = items.first?.session == nil ? (items.first?.title ?? "没有匹配的对话") : "选择第 \(slot + 1) 个位置的对话"
            board.setCandidates(items, heading: heading)
            board.highlightCandidate(items.indices.contains(table.selectedRow) ? items[table.selectedRow].session : nil)
        }
    }

    // Follow the displayed order, not the stable numbers assigned on earlier visits.
    private func initialSessions(_ rows: [Item]) -> [SessionID] {
        var keys: [SessionID] = []
        for row in rows {
            guard let key = row.session, !keys.contains(key) else { continue }
            keys.append(key)
            if keys.count == 4 { break }
        }
        return keys
    }

    private func showGroup(_ preview: SessionPreview, index: SessionPreview.Index, createdLayout: [SessionID?]? = nil) {
        items = index.rows
        let resolved = preview.resolvingAliases { token in
            self.board.projects.shortcut(token).flatMap { self.board.numbers[$0] }
        }
        board.selection = createdLayout.map(SessionPreview.Selection.group) ?? resolved.resolve(index.available)
        if case .current = board.selection, sessionScope != .all {
            let first = initialSessions(items)
            board.selection = first.isEmpty ? .invalid("没有匹配的对话") : .group(first)
        } else if case .current = board.selection, !board.hasSavedLayout {
            let first = initialSessions(items)
            if !first.isEmpty { board.selection = .group(first) }
        }
        let title: String
        let targets: [SessionID?]
        switch board.selection {
        case .current:
            targets = board.slots
            title = targets.allSatisfy { $0 == nil } ? "输入对话编号，实时预览" : "当前预览   " + board.layoutNumbers(targets)
        case .invalid(let reason):
            targets = resolved.partialSelection(index.available)
            title = reason
        case .group(let keys):
            targets = keys
            title = "预览   " + board.layoutNumbers(keys)
            items.removeAll { item in item.session.map { keys.contains($0) } == true }
        }
        board.showLive(targets, in: panel, field: field, table: table, plugins: plugins)
        items.insert(Item(title: title, subtitle: "", action: {}), at: 0)
        reload()
        board.setCandidates(items, heading: title)
        table.scrollRowToVisible(0)
    }
}
