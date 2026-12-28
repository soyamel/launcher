import AppKit

struct SessionID: Codable, Hashable {
    let provider: String
    let id: String
    var readKey: String { "sessions.read." + provider + "." + id }
}

final class SessionBoard {
    private let defaults: UserDefaults
    private let view = SessionBoardView()
    var sidebar: SessionSidebar { view.sidebar }
    let reader = SessionReader()
    private let movementShortcuts = SessionMovementShortcuts()
    private(set) lazy var live = SessionLivePreview(cards: view.cards)
    private var liveRequest: Task<Void, Never>?
    private weak var panel: NSPanel?
    private let updates = SessionUpdates()
    var listRefresh: Task<Void, Never>?
    private var refreshID: UUID?
    let numbers: SessionNumbers
    let projects: SessionProjects
    var selection: SessionPreview.Selection = .current
    var previewIndex: SessionPreview.Index?
    private var providers: [String: SessionPlugin] = [:]
    private var cache: [SessionID: SessionPlugin.Session] = [:]
    private var unavailable = Set<SessionID>()
    private var drafts: [SessionID: String] = [:]
    private var sending = Set<SessionID>()
    private var notices: [SessionID: String] = [:]
    private var creatingChat = false
    // An intentionally cleared board is a saved layout, even with four empty slots.
    private var hasStoredLayout = false
    private var savedSlots: [SessionID?]
    private var archived = Set<SessionID>()
    var slots: [SessionID?] {
        savedSlots.map { $0.flatMap { archived.contains($0) ? nil : $0 } }
    }
    var hasSavedLayout: Bool {
        hasStoredLayout && (savedSlots.allSatisfy { $0 == nil } || slots.contains { $0 != nil })
    }
    var archiveChanged: ((Set<SessionID>) -> Void)?
    private(set) var selected = 0
    private(set) var editing = false
    private(set) var picking: Int?
    var visible: Bool { view.superview != nil && !live.visible }
    var choosingCandidate: Bool { live.visible && !view.dropdown.isHidden }
    var bindings = SessionBindings()
    var previewPrefix: (time: TimeInterval, key: SessionID)?
    var dispatch: ((SessionCommand) -> Void)?

    func applyTheme() {
        view.applyTheme()
        reader.applyTheme()
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        numbers = SessionNumbers(defaults: defaults)
        projects = SessionProjects(defaults: defaults)
        let saved = defaults.data(forKey: "sessions.pins").flatMap {
            try? JSONDecoder().decode([SessionID?].self, from: $0)
        }
        if let saved, saved.count == 4 {
            savedSlots = saved
            hasStoredLayout = true
        } else {
            savedSlots = Array(repeating: nil, count: 4)
        }
        updates.reload = { [weak self] in self?.refresh() }
        sidebar.saveDraft = { [weak self] key, text in self?.drafts[key] = text }
        sidebar.submit = { [weak self] in self?.send() }
        reader.perform = { [weak self] action in self?.dispatch?(action) }
        view.perform = { [weak self] action in
            guard let self else { return }
            if self.live.visible, case .slot(let index) = action {
                if self.picking != nil {
                    self.targetSlot(index)
                    return
                }
                self.live.cursor = index
                self.drawCards(self.view.cards, keys: self.live.keys, preview: true)
            } else { self.dispatch?(action) }
        }
        view.dropdown.choose = { [weak self] row in
            if self?.live.projectPicker != nil { self?.previewProject(row); return }
            guard let table = self?.live.table, row < table.numberOfRows else { return }
            table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        }
    }

    // Mask archived pins without changing the stored layout or reusing chat numbers.
    func reconcileArchives(_ hidden: Set<SessionID>, active: Set<SessionID> = []) {
        let restored = !archived.isDisjoint(with: active)
        archived.subtract(active)
        let removed = hidden.subtracting(archived)
        guard restored || !removed.isEmpty else { return }
        let closing = reader.key.map(removed.contains) == true
        let stopEditing = editing && slots[selected].map(removed.contains) == true
        if closing { closeReader() }
        if stopEditing { saveDraft(); editing = false }
        archived.formUnion(removed)
        for key in removed { cache[key] = nil }
        if let key = sidebar.key, removed.contains(key) { sidebar.clear() }
        if slots[selected] == nil { selected = slots.firstIndex { $0 != nil } ?? 0 }
        if live.visible {
            live.staged = live.staged?.map { $0.flatMap { removed.contains($0) ? nil : $0 } }
            live.keys = live.keys.map { $0.flatMap { removed.contains($0) ? nil : $0 } }
            previewIndex = nil
        }
        if visible { draw(focus: stopEditing) }
        if reader.visible { drawReader() }
    }

    func remember(_ row: SessionPlugin.Session, from plugin: SessionPlugin, indexOnly: Bool = false) -> SessionID? {
        guard let id = row.id, !id.isEmpty, plugin.supports("preview") else { return nil }
        let key = SessionID(provider: plugin.key, id: id)
        if indexOnly {
            if cache[key]?.updatedAt != row.updatedAt { cache[key] = row }
            return key
        }
        if cache[key]?.reply == nil || cache[key]?.updatedAt != row.updatedAt ||
            cache[key]?.revision != row.revision || cache[key]?.state != row.state {
            cache[key] = row
        }
        if defaults.string(forKey: key.readKey) == nil {
            // The first index is a baseline, not a backlog of unread replies.
            defaults.set(row.revision ?? "", forKey: key.readKey)
        }
        return key
    }

    func unread(_ key: SessionID, revision: String?) -> Bool {
        guard let revision, let seen = defaults.string(forKey: key.readKey) else { return false }
        return seen != revision
    }

    var activeSlot: Int? {
        if let key = reader.key { return readerKeys.firstIndex(of: key) }
        return live.visible ? live.cursor : (visible ? selected : nil)
    }

    func activeProject() -> SessionProject? {
        guard let slot = activeSlot else { return nil }
        func project(_ key: SessionID) -> SessionProject? {
            guard let row = cache[key], let plugin = providers[key.provider] else { return nil }
            return SessionProject(plugin, row)
        }
        let choices = readerKeys.compactMap { $0 }.compactMap(project)
        if readerKeys.indices.contains(slot), let key = readerKeys[slot] {
            guard let active = project(key) else { return nil }
            if !active.source.isCloudChat && active.source.state != "Queued" { return active }
            return choices.first { $0.key == active.key && !$0.source.isCloudChat && $0.source.state != "Queued" } ?? active
        }
        // A blank card is unambiguous only when the group belongs to one project.
        return projectForEmptySlot(in: readerKeys)
    }

    func emptySlotProject() -> SessionProject? { projectForEmptySlot(in: slots) }

    private func projectForEmptySlot(in keys: [SessionID?]) -> SessionProject? {
        let occupied = keys.compactMap { $0 }
        let choices = occupied.compactMap { key -> SessionProject? in
            guard let row = cache[key], let plugin = providers[key.provider], plugin.enabled else { return nil }
            return SessionProject(plugin, row)
        }
        guard choices.count == occupied.count, projects.unique(choices).count == 1 else { return nil }
        return choices.first { !$0.source.isCloudChat && $0.canCreate } ?? choices.first { $0.canCreate }
    }

    func prepareNewChat() -> (slot: Int, replacing: Bool) {
        let keys = picking == nil ? readerKeys : workingSlots
        let empty = (0..<4).first { !keys.indices.contains($0) || keys[$0] == nil }
        let preferred = activeSlot.flatMap { keys.indices.contains($0) && keys[$0] == nil ? $0 : nil }
        let slot = preferred ?? empty ?? activeSlot ?? 0
        if reader.visible { closeReader() }
        if sidebar.composing { sidebar.endReply() }
        if sidebar.focused { sidebar.leave() }
        if editing { focus(selected, edit: false) }
        creatingChat = true
        view.showShortcuts(false)
        view.cards.forEach { $0.highlight(false) }
        return (slot, empty == nil)
    }

    func finishNewChat() {
        creatingChat = false
        view.showShortcuts(true)
        if let index = activeSlot { view.cards[index].highlight(true) }
    }

    func insertCreatedPin(_ key: SessionID, at slot: Int) {
        pin(key, to: slot)
        stopRefreshing()
        draw(focus: true)
        refresh()
    }

    func projectTag(_ key: SessionID, numbered: Bool = false) -> SessionProjectTag? {
        guard let row = cache[key], let plugin = providers[key.provider],
              let project = SessionProject(plugin, row) else { return nil }
        return projects.tag(project, numbered: numbered)
    }

    func previewSelection(_ key: SessionID?, plugin: SessionPlugin? = nil) {
        guard !reader.visible else { return }
        guard let key, let row = cache[key], let provider = plugin ?? providers[key.provider],
              provider.enabled else { sidebar.clear(); return }
        providers[key.provider] = provider
        let tag = projectTag(key)
        let label = [numbers[key].map { "#\($0)" }, tag?.name ?? row.project,
                     SessionStatus(row, unread: unread(key, revision: row.revision)).label]
            .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "  ·  ")
        sidebar.show(key, row: row, provider: provider, label: label, bindings: bindings, project: tag)
    }

    func movePreview(_ direction: SessionCommand.Direction) {
        if live.latest, let next = direction.destination(from: live.cursor),
           !live.keys.indices.contains(next) { return }
        live.move(direction)
        previewSelection(live.keys.indices.contains(live.cursor) ? live.keys[live.cursor] : nil)
    }

    func hover(at point: NSPoint) {
        guard !editing, !reader.visible, !sidebar.focused else { return }
        if live.visible, let row = view.dropdown.row(at: point), let table = live.table {
            if let picker = live.projectPicker {
                if picker.index != row { previewProject(row) }
                return
            }
            if row != table.selectedRow { table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false) }
            return
        }
        let local = view.convert(point, from: nil)
        if !view.dropdown.isHidden && view.dropdown.frame.contains(local) { return }
        guard let index = view.cards.firstIndex(where: { $0.frame.contains(local) }),
              readerKeys.indices.contains(index), (!live.visible || readerKeys[index] != nil), index != activeSlot else { return }
        if live.visible {
            if picking != nil { return }
            live.cursor = index
            drawCards(view.cards, keys: live.keys, preview: true)
        } else { focus(index, edit: false) }
    }

    func markRead(_ key: SessionID) {
        if let revision = cache[key]?.revision { defaults.set(revision, forKey: key.readKey) }
    }

    func forget(_ plugin: SessionPlugin) {
        sidebar.resetCache()
        cache = cache.filter { $0.key.provider != plugin.key }
        drafts = drafts.filter { $0.key.provider != plugin.key }
        notices = notices.filter { $0.key.provider != plugin.key }
        providers[plugin.key] = nil
    }

    func pin(_ key: SessionID, to index: Int, reply: Bool = false) {
        if let old = slots.firstIndex(of: key) {
            savedSlots.swapAt(old, index)
        } else {
            savedSlots[index] = key
        }
        selected = index
        editing = reply
        picking = nil
        persist()
    }

    func remove() {
        savedSlots[selected] = nil
        stopRefreshing()
        refresh()
        persist()
        draw()
    }

    private func persist() {
        guard let data = try? JSONEncoder().encode(savedSlots) else { return }
        defaults.set(data, forKey: "sessions.pins")
        hasStoredLayout = true
    }

    func pinGroup(_ keys: [SessionID?]) {
        guard keys.count <= 4 else { return }
        savedSlots = keys + Array(repeating: nil, count: 4 - keys.count)
        persist()
    }

    func confirmPreview() -> Bool {
        switch selection {
        case .invalid: return false
        case .current, .group:
            // Commit the exact layout on screen, including any empty slots.
            if live.visible && (live.originalCursor != nil || live.keys != slots) {
                guard live.keys.count <= 4 else { return false }
                pinGroup(live.keys)
            }
        }
        if live.visible && !editing && slots[live.cursor] != nil && live.keys.indices.contains(live.cursor)
            && live.keys[live.cursor] == slots[live.cursor] {
            selected = live.cursor
        }
        return true
    }

    func show(in window: NSPanel, input: NSTextField, plugins: [SessionPlugin]) {
        guard !visible else { return }
        let reuse = live.visible && live.keys.compactMap({ $0 }) == slots.compactMap({ $0 })
        if !reuse { stopRefreshing() }
        live.reset()
        listRefresh?.cancel()
        previewIndex = nil
        providers = Dictionary(uniqueKeysWithValues: plugins.filter { $0.enabled }.map { ($0.key, $0) })
        picking = nil
        panel = window
        view.mount(in: window, input: input)
        if slots[selected] == nil { selected = slots.firstIndex(where: { $0 != nil }) ?? 0 }
        if editing, let key = slots[selected] { markRead(key) }
        draw(focus: true)
        enableMovementShortcuts(in: window)
        if !reuse || liveRequest != nil {
            liveRequest?.cancel()
            liveRequest = nil
            refresh()
        }
    }

    private func enableMovementShortcuts(in window: NSPanel) {
        movementShortcuts.attach(to: window, bindings: bindings) { [weak self] direction in
            self?.dispatch?(.move(direction))
        }
    }

    private func saveDraft() {
        if let key = reader.key {
            drafts[key] = reader.draft
            if editing && slots[selected] == key { view.field.stringValue = reader.draft }
        } else if editing, let key = slots[selected] { drafts[key] = view.field.stringValue }
    }

    private func stopRefreshing() {
        liveRequest?.cancel()
        liveRequest = nil
        refreshID = nil
        updates.clear()
    }

    func hide() {
        previewPrefix = nil
        if sidebar.inList { sidebar.unmount() }
        saveDraft()
        reader.dismiss(returningTo: nil)
        listRefresh?.cancel()
        previewIndex = nil
        picking = nil
        guard view.superview != nil else { return }
        movementShortcuts.detach()
        editing = false
        stopRefreshing()
        live.reset()
        view.unmount()
        panel = nil
    }

    var workingSlots: [SessionID?] { live.staged ?? slots }

    func targetSlot(_ index: Int) {
        guard picking != nil, slots.indices.contains(index) else { return }
        picking = index
        live.cursor = index
        view.previewHeading("选择第 \(index + 1) 格 · HJKL 换格")
        highlightCandidate(live.candidate)
    }

    func acceptCandidate(_ key: SessionID) -> Bool {
        guard live.visible, !archived.contains(key), cache[key] != nil else { return false }
        if case .invalid = selection { return false }
        let slot = picking ?? live.cursor
        guard slots.indices.contains(slot) else { return false }
        var draft = picking == nil ? live.keys : workingSlots
        guard draft.count <= 4 else { return false }
        draft += Array(repeating: nil, count: 4 - draft.count)
        if let old = draft.firstIndex(of: key) { draft.swapAt(old, slot) }
        else { draft[slot] = key }
        live.staged = draft
        live.lastPick = slot
        live.candidate = nil
        live.originalCursor = nil
        previewIndex = nil
        selection = .current
        live.cursor = (slot + 1) % 4
        picking = live.cursor
        return true
    }

    func commitPicks() {
        if let draft = live.staged {
            pinGroup(draft)
            selected = live.lastPick ?? selected
        }
    }

    func choose(_ index: Int, group: Bool = false) {
        saveDraft()
        editing = false
        picking = group ? nil : index
        stopRefreshing()
        view.beginSearch()
    }

    func expand() {
        switchReader(to: live.visible ? live.cursor : selected)
    }

    private var readerKeys: [SessionID?] { live.visible ? live.keys : slots }

    func moveReader(_ direction: SessionCommand.Direction) {
        let keys = readerKeys
        guard let key = reader.key, let index = keys.firstIndex(of: key) else { return }
        // Vertical movement follows the visible sidebar, including gaps in the pins.
        let next: Int?
        switch direction {
        case .down: next = keys.indices.first { $0 > index && keys[$0] != nil }
        case .up: next = keys.indices.last { $0 < index && keys[$0] != nil }
        case .left, .right: next = direction.destination(from: index)
        }
        guard let next, keys.indices.contains(next), keys[next] != nil else { return }
        switchReader(to: next)
    }

    func switchReader(to index: Int) {
        let keys = readerKeys
        guard let panel, keys.indices.contains(index), let key = keys[index],
              let provider = providers[key.provider], provider.enabled, let row = cache[key] else {
            NSSound.beep()
            return
        }
        guard reader.key != key else { return }
        let writing = reader.visible ? reader.composing : editing
        saveDraft()
        markRead(key)
        let preview = sidebar.key == key ? sidebar.messages : []
        sidebar.clear()
        reader.present(key, row: row, in: panel, bindings: bindings, keys: keys, draft: drafts[key] ?? "",
                       preview: preview)
        drawReader()
        if writing { reader.beginReply() }
        reader.refresh(row, from: provider)
    }

    func closeReader() {
        saveDraft()
        if editing || live.visible { reader.dismiss(returningTo: view.field) }
        else { reader.dismiss(returningTo: view) }
        if let index = activeSlot, readerKeys.indices.contains(index) { previewSelection(readerKeys[index]) }
    }

    func focus(_ index: Int, edit: Bool) {
        saveDraft()
        selected = index
        editing = edit && slots[index].flatMap { cache[$0]?.isCloudChat } != true
        if edit, let key = slots[index] { markRead(key) }
        draw(focus: true)
    }

    var previewDestination: URL? { destination(for: sidebar.key) }

    var destination: URL? { destination(for: slots[selected]) }
    var readerDestination: URL? { destination(for: reader.key) }

    private func destination(for key: SessionID?) -> URL? {
        guard let key, providers[key.provider]?.enabled == true,
              !unavailable.contains(key) else { return nil }
        return cache[key]?.url
    }

    func replyInPreview() {
        guard let key = sidebar.key, cache[key]?.state != "Queued", cache[key]?.isCloudChat != true,
              providers[key.provider]?.supports("send") == true,
              destination(for: key) != nil else { NSSound.beep(); return }
        markRead(key)
        sidebar.beginReply(drafts[key] ?? "", bindings: bindings)
        if sending.contains(key) { sidebar.sendingReply(key) }
    }

    func send() {
        // Both readers can show an unpinned chat. Bind the text to its own editor's ID.
        let key: SessionID
        let text: String
        let inline = sidebar.replyKey != nil
        if let preview = sidebar.replyKey {
            guard sidebar.key == preview else { return }
            key = preview
            text = sidebar.draft
        } else if let expanded = reader.key {
            key = expanded
            text = reader.draft
        } else if editing, let slot = slots[selected] {
            key = slot
            text = view.field.stringValue
        } else { return }
        guard let provider = providers[key.provider], cache[key]?.isCloudChat != true,
              provider.supports("send"), !sending.contains(key), destination(for: key) != nil else { return }
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        drafts[key] = inline ? nil : text
        if inline { sidebar.setDraft("") }
        sending.insert(key)
        notices[key] = "Sending…"
        sidebar.sendingReply(key)
        drawReader()
        draw()
        Task { @MainActor [weak self] in
            let result = await Task.detached { Result { try provider.send(id: key.id, message: text) } }.value
            guard let self else { return }
            self.sending.remove(key)
            if case .success = result {
                self.notices[key] = "Queued"
                self.sidebar.finishReply(key, accepted: true)
                if !inline && self.drafts[key] == text { self.drafts[key] = nil }
                if !inline, self.sidebar.replyKey == key, self.sidebar.draft == text { self.sidebar.setDraft("") }
                if !inline, self.reader.key == key, self.reader.draft == text {
                    self.reader.setDraft("")
                }
                if !inline, self.visible, self.editing, self.slots[self.selected] == key, self.view.field.stringValue == text {
                    self.view.field.stringValue = ""
                }
                self.refresh()
            } else {
                self.notices[key] = "Unconfirmed · check chat before retrying"
                if inline { self.restoreUnsent(text, for: key) }
                self.sidebar.finishReply(key, accepted: false)
            }
            self.drawReader()
            self.draw()
        }
    }

    private func restoreUnsent(_ text: String, for key: SessionID) {
        // A new draft may have started or moved into another editor during the request.
        func restored(_ draft: String) -> String { draft.isEmpty ? text : text + "\n" + draft }
        if sidebar.replyKey == key { sidebar.setDraft(restored(sidebar.draft)) }
        else if reader.key == key { reader.setDraft(restored(reader.draft)) }
        else if visible && editing && slots[selected] == key { view.field.stringValue = restored(view.field.stringValue) }
        else { drafts[key] = restored(drafts[key] ?? "") }
    }

    func showLive(_ keys: [SessionID?], in window: NSPanel, field: NSTextField,
                  table: NSTableView, plugins: [SessionPlugin], latest: Bool = false) {
        panel = window
        view.mount(in: window, input: field)
        guard view.superview != nil else { return }
        view.beginSearch()
        live.visible = true
        live.latest = latest
        live.table = table
        enableMovementShortcuts(in: window)
        providers = Dictionary(uniqueKeysWithValues: plugins.filter { $0.enabled }.map { ($0.key, $0) })
        if let cursor = live.originalCursor { live.cursor = cursor }
        live.originalCursor = nil
        if case .current = selection {
            if live.keys != keys || !keys.indices.contains(live.cursor) || keys[live.cursor] == nil {
                live.cursor = keys.indices.contains(selected) && keys[selected] != nil
                    ? selected : (keys.firstIndex { $0 != nil } ?? selected)
            }
        }
        else if !keys.indices.contains(live.cursor) || keys[live.cursor] == nil { live.cursor = 0 }
        renderLive(keys)
    }

    func toggleDropdown() {
        if live.visible { view.toggleDropdown() }
    }

    // Recency determines membership and initial focus. Only newcomers need a slot.
    func recentLayout(_ ranked: [SessionID]) -> (keys: [SessionID?], cursor: Int) {
        guard let newest = ranked.first else { return ([], 0) }
        let recent = ranked.prefix(4)
        var layout = slots.map { key in key.flatMap { recent.contains($0) ? $0 : nil } }
        for key in recent where !layout.contains(key) {
            if let empty = layout.firstIndex(of: nil) { layout[empty] = key }
        }
        // Keep internal gaps, but don't extend keyboard navigation past the last card.
        while layout.last == .some(nil) { layout.removeLast() }
        return (layout, layout.firstIndex(of: newest) ?? 0)
    }

    func layoutNumbers(_ keys: [SessionID?]) -> String {
        keys.map { key in key.flatMap { numbers[$0] }.map { "#\($0)" } ?? "—" }.joined(separator: "   ")
    }

    func showLatest(_ keys: [SessionID?], heading: String, in window: NSPanel, field: NSTextField,
                    table: NSTableView, plugins: [SessionPlugin], cursor: Int = 0, project: SessionProjectTag? = nil) {
        if visible { stopRefreshing() }
        picking = nil
        previewIndex = nil
        live.originalCursor = nil
        live.cursor = cursor
        selection = keys.isEmpty ? .invalid(heading) : .group(keys)
        showLive(keys, in: window, field: field, table: table, plugins: plugins, latest: true)
        if let picker = live.projectPicker, !picker.groups.isEmpty {
            let choices = picker.groups.enumerated().map { index, group in
                SessionDropdown.Choice(row: index, number: nil, title: projects.label(group.project),
                    project: group.project.location, status: group.project.plugin.manifest.name, state: "", unread: false,
                    projectColor: projects.tag(group.project).color)
            }
            let detail = bindings.label("switchProject") + " 下一个    J/K ↑↓ 切项目    ↵ 固定"
            view.configureSearch(title: heading, detail: detail, choices: choices, selected: picker.index,
                                 valid: true, bindings: bindings, projectMenu: true, project: project)
            return
        }
        view.configureSearch(title: heading, detail: "预览中 · 原布局已保留", choices: [], selected: -1,
                             valid: !keys.isEmpty, bindings: bindings, latest: true, project: project)
    }

    func moveProject(_ delta: Int) {
        guard let picker = live.projectPicker, !picker.groups.isEmpty else { return }
        previewProject((picker.index + delta + picker.groups.count) % picker.groups.count)
    }

    private func previewProject(_ row: Int) {
        guard let group = live.projectPicker?.select(row) else { return }
        let layout = recentLayout(group.keys)
        selection = .group(layout.keys)
        live.cursor = layout.cursor
        view.dropdown.select(row)
        let tag = projects.tag(group.project)
        view.previewHeading(tag.name + " · 最近更新   " + layoutNumbers(layout.keys), project: tag)
        renderLive(layout.keys)
    }

    func setCandidates(_ items: [Item], heading: String) {
        let choices = items.enumerated().compactMap { i, item -> SessionDropdown.Choice? in
            guard let key = item.session, let number = numbers[key], let row = cache[key] else { return nil }
            let status = SessionStatus(row, unread: unread(key, revision: row.revision))
            let tag = projectTag(key)
            return .init(row: i, number: number, title: row.title, project: tag?.name ?? row.project,
                         status: status.label, state: status.state, unread: status.unread, projectColor: tag?.color)
        }
        let valid: Bool
        if case .invalid = selection { valid = false } else { valid = true }
        if picking != nil || previewIndex != nil {
            let title = picking.map { "选择第 \($0 + 1) 格 · HJKL 换格" } ?? heading
            view.configureSearch(title: title, detail: "↑↓ 试选    " + bindings.label("select") + " 选入并继续", choices: choices,
                                 selected: live.table?.selectedRow ?? -1, valid: valid, bindings: bindings, batch: true)
            return
        }
        let navigation = bindings.label("switchProject") + " 切项目    HJKL 移动    "
        let detail = navigation + (choices.isEmpty ? "" : "↑↓ 试选    ") +
            bindings.label("reply") + " 回复    " + bindings.label("dropdown") + " 菜单"
        view.configureSearch(title: heading, detail: detail, choices: choices,
                             selected: live.table?.selectedRow ?? -1, valid: valid, bindings: bindings)
    }

    // Start from the typed numbers on every row change. Moving down the
    // list auditions one candidate at a time without pinning the rows passed.
    func highlightCandidate(_ candidate: SessionID?) {
        guard live.visible, live.projectPicker == nil else { return }
        view.dropdown.select(live.table?.selectedRow ?? -1)
        if previewIndex == nil, let slot = picking {
            live.candidate = candidate
            var keys = workingSlots
            if let candidate {
                if let old = keys.firstIndex(of: candidate) { keys.swapAt(old, slot) }
                else { keys[slot] = candidate }
            }
            live.cursor = slot
            renderLive(keys)
            return
        }
        guard previewIndex != nil else { return }
        var keys: [SessionID?]
        switch selection {
        case .current: keys = slots
        case .group(let requested): keys = requested
        case .invalid: return
        }
        if let candidate {
            let cursor = live.originalCursor ?? live.cursor
            live.originalCursor = cursor
            if let existing = keys.firstIndex(of: candidate) {
                live.cursor = existing
            } else if let empty = keys.firstIndex(of: nil) {
                live.cursor = empty
                keys[empty] = candidate
            } else if keys.count < 4 {
                live.cursor = keys.count
                keys.append(candidate)
            } else {
                live.cursor = cursor
                keys[cursor] = candidate
            }
        } else if let cursor = live.originalCursor {
            live.cursor = cursor
            live.originalCursor = nil
        } else { return }
        let ids = keys.compactMap { key in key.flatMap { numbers[$0] }.map { "#" + String($0) } }
        view.previewHeading(ids.isEmpty ? "输入对话编号，实时预览" :
            (candidate == nil ? "预览   " : "试选   ") + ids.joined(separator: "   "))
        renderLive(keys)
    }

    private func renderLive(_ keys: [SessionID?]) {
        let changed = live.keys != keys
        live.keys = keys
        drawCards(live.cards, keys: keys, preview: true)
        guard changed else { return }
        stopRefreshing()
        guard keys.contains(where: { $0 != nil }) else { return }
        liveRequest = Task { @MainActor [weak self] in
            // Let a burst of digits or project-name keystrokes settle first.
            do { try await Task.sleep(nanoseconds: 120_000_000) } catch { return }
            guard let self, self.live.visible else { return }
            self.liveRequest = nil
            self.refresh()
        }
    }

    func stopLive() {
        if live.visible { hide() }
    }

    private func refresh() {
        guard (visible || live.visible), refreshID == nil else { return }
        let targets = live.visible ? live.keys : slots
        let groups = Dictionary(grouping: targets.compactMap { $0 }, by: { $0.provider })
        guard !groups.isEmpty else { updates.clear(); return }
        updates.begin(targets.compactMap { $0 })
        let request = UUID()
        refreshID = request
        let current = providers
        Task { @MainActor [weak self] in
            await withTaskGroup(of: ([SessionID], [SessionPlugin.Session], Set<SessionID>).self) { group in
                for (name, keys) in groups {
                    group.addTask {
                        guard let plugin = current[name], plugin.enabled,
                              let rows = try? plugin.preview(ids: keys.map { $0.id }) else { return (keys, [], []) }
                        let found = Set(rows.compactMap(\.id))
                        let missing = Set(keys.filter { !found.contains($0.id) })
                        return (keys, rows, plugin.archived(missing))
                    }
                }
                for await (keys, rows, hidden) in group {
                    guard let self, self.refreshID == request else { continue }
                    if !hidden.isEmpty {
                        self.reconcileArchives(hidden)
                        self.archiveChanged?(hidden)
                        guard self.refreshID == request else { continue }
                    }
                    for key in keys where self.live.visible || self.slots.contains(key) {
                        guard !self.archived.contains(key) else { continue }
                        let incoming = rows.first(where: { $0.id == key.id })
                        self.updates.observe(key, row: incoming)
                        guard let row = incoming else {
                            // New chats enter the normal index only after the desktop starts the first turn.
                            if self.cache[key]?.state == "Queued" { continue }
                            self.unavailable.insert(key)
                            continue
                        }
                        self.unavailable.remove(key)
                        if self.cache[key]?.revision != row.revision, self.notices[key] == "Queued" {
                            self.notices[key] = nil
                        }
                        let old = self.cache[key]
                        self.cache[key] = row
                        if self.reader.key == key, let plugin = current[key.provider],
                           old?.revision != row.revision || old?.state != row.state || old?.reply != row.reply {
                            self.reader.refresh(row, from: plugin)
                        }
                        let reading = self.reader.key == key || self.sidebar.replyKey == key
                        let quickReply = !self.reader.visible && self.editing && self.slots[self.selected] == key
                        if reading || (!self.live.visible && (self.defaults.string(forKey: key.readKey) == nil || quickReply)) {
                            self.markRead(key)
                        }
                    }
                    self.drawReader()
                    if self.live.visible { self.drawCards(self.live.cards, keys: self.live.keys, preview: true) }
                    else { self.draw() }
                }
            }
            guard let self, self.refreshID == request else { return }
            self.refreshID = nil
            self.updates.finish()
            if self.visible, Set(self.slots.compactMap({ $0 })) != Set(groups.values.flatMap({ $0 })) {
                self.refresh()
            }
        }
    }

    private func drawReader() {
        guard let key = reader.key, let row = cache[key], let index = readerKeys.firstIndex(of: key) else { return }
        let canSend = !row.isCloudChat && row.state != "Queued" && readerDestination != nil && providers[key.provider]?.supports("send") == true
        let status = unavailable.contains(key) ? "不可用" : SessionStatus(row, unread: false).label
        let tag = projectTag(key)
        let title = [numbers[key].map { "#" + String($0) }, tag?.name ?? row.project, row.title]
            .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
        reader.configure(title: title, state: status, canSend: canSend, sending: sending.contains(key), notice: notices[key], project: tag)
        drawCards(reader.cards, keys: readerKeys, preview: live.visible, highlight: index)
    }

    private func drawCards(_ cards: [SessionCard], keys: [SessionID?], preview: Bool, highlight: Int? = nil) {
        let cursor = highlight ?? (preview ? live.cursor : selected)
        if !reader.visible { previewSelection(keys.indices.contains(cursor) ? keys[cursor] : nil) }
        let insertProject = !preview && keys.contains(nil) ? emptySlotProject() : nil
        for (index, card) in cards.enumerated() {
            card.highlight(!creatingChat && index == cursor)
            guard keys.indices.contains(index), let key = keys[index] else {
                if preview && live.latest {
                    card.update(title: "空位", source: "", state: "", text: "")
                    continue
                }
                let help = preview ? "在底部输入对话编号" : "按 \(bindings.label("focus\(index + 1)")) 选择对话"
                let insert = insertProject.map { _ in bindings.label("insertChat") + " 新建对话    ·    " } ?? ""
                let tag = insertProject.map { projects.tag($0) }
                card.update(title: "待选对话", source: tag?.name ?? "", state: "", text: insert + help, project: tag)
                continue
            }
            let provider = providers[key.provider]
            let row = cache[key]
            let missing = provider == nil || unavailable.contains(key)
            let unread = unread(key, revision: row?.revision) && !(editing && !reader.visible && selected == index)
            let status = row.map { SessionStatus($0, unread: unread) }
            let state = missing ? "不可用" : (status?.label ?? "加载中…")
            let tag = projectTag(key)
            let source = [numbers[key].map { "#\($0)" }, provider?.manifest.name, tag?.name ?? row?.project].compactMap { $0 }.joined(separator: " · ")
            card.update(title: row?.title ?? "加载中…", source: source,
                        state: state, status: missing ? nil : status,
                        text: missing ? "暂时无法读取对话" : (row?.reply ?? (row?.state == "Queued" ? "等待 Codex 启动对话 · ⌘↵ 打开" : "正在读取最新回复…")),
                        project: tag)
        }
    }

    private func draw(focus: Bool = false) {
        guard visible else { return }
        drawCards(view.cards, keys: slots, preview: false)
        let key = slots[selected]
        let row = key.flatMap { cache[$0] }
        let plugin = key.flatMap { providers[$0.provider] }
        let canSend = row?.isCloudChat != true && row?.state != "Queued" && destination != nil && plugin?.supports("send") == true
        let tag = key.flatMap { projectTag($0) }
        let target = [plugin?.manifest.name, tag?.name ?? row?.project, row?.title].compactMap { $0 }.joined(separator: " · ")
        let wasEditable = view.field.isEditable
        view.configure(index: selected, title: target, editing: editing, canSend: canSend,
                       note: key.flatMap { notices[$0] }, bindings: bindings, project: tag)
        if creatingChat { view.showShortcuts(false) }
        if !reader.visible && (focus || (editing && canSend && !wasEditable)) {
            view.field.stringValue = editing ? (key.flatMap { drafts[$0] } ?? "") : ""
            panel?.makeFirstResponder(editing ? view.field : view)
            if editing { view.field.currentEditor()?.moveToEndOfDocument(nil) }
        }
    }
}
