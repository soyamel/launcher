import AppKit

struct SessionID: Codable, Hashable {
    let provider: String
    let id: String
    var readKey: String { "sessions.read." + provider + "." + id }
}

final class SessionBoard {
    private let defaults: UserDefaults
    private let view = SessionBoardView()
    private var savedView: NSView?
    private var savedFrame = NSRect.zero
    private weak var panel: NSPanel?
    private var timer: Timer?
    private var refreshing = false
    private var providers: [String: SessionPlugin] = [:]
    private var cache: [SessionID: SessionPlugin.Session] = [:]
    private var unavailable = Set<SessionID>()
    private var drafts: [SessionID: String] = [:]
    private var sending = Set<SessionID>()
    private var notices: [SessionID: String] = [:]
    private(set) var slots: [SessionID?]
    private(set) var selected = 0
    private(set) var editing = false
    private(set) var picking: Int?
    var visible: Bool { savedView != nil }
    var bindings = SessionBindings()
    var dispatch: ((SessionCommand) -> Void)?

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let saved = defaults.data(forKey: "sessions.pins").flatMap {
            try? JSONDecoder().decode([SessionID?].self, from: $0)
        }
        if let saved, saved.count == 4 { slots = saved }
        else { slots = Array(repeating: nil, count: 4) }
        view.perform = { [weak self] action in self?.dispatch?(action) }
    }

    func remember(_ row: SessionPlugin.Session, from plugin: SessionPlugin) -> SessionID? {
        guard let id = row.id, !id.isEmpty, plugin.supports("preview") else { return nil }
        let key = SessionID(provider: plugin.key, id: id)
        if cache[key]?.reply == nil || cache[key]?.updatedAt != row.updatedAt { cache[key] = row }
        return key
    }

    func unread(_ key: SessionID, revision: String?) -> Bool {
        guard let revision, let seen = defaults.string(forKey: key.readKey) else { return false }
        return seen != revision
    }

    func markRead(_ key: SessionID) {
        if let revision = cache[key]?.revision { defaults.set(revision, forKey: key.readKey) }
    }

    func forget(_ plugin: SessionPlugin) {
        cache = cache.filter { $0.key.provider != plugin.key }
        drafts = drafts.filter { $0.key.provider != plugin.key }
        notices = notices.filter { $0.key.provider != plugin.key }
        providers[plugin.key] = nil
    }

    func pin(_ key: SessionID, to index: Int, reply: Bool = false) {
        if let old = slots.firstIndex(of: key) {
            slots.swapAt(old, index)
        } else {
            slots[index] = key
        }
        selected = index
        editing = reply
        picking = nil
        persist()
    }

    func remove() {
        slots[selected] = nil
        persist()
        draw()
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(slots) { defaults.set(data, forKey: "sessions.pins") }
    }

    func show(in window: NSPanel, plugins: [SessionPlugin]) {
        guard !visible, let screen = window.screen ?? NSScreen.main else { return }
        providers = Dictionary(uniqueKeysWithValues: plugins.filter { $0.enabled }.map { ($0.key, $0) })
        picking = nil
        panel = window
        savedView = window.contentView
        savedFrame = window.frame
        let area = screen.visibleFrame.insetBy(dx: 14, dy: 14)
        let size = NSSize(width: min(1020, area.width), height: min(670, area.height))
        window.contentView = view
        window.setFrame(NSRect(x: area.midX - size.width / 2, y: area.midY - size.height / 2,
                               width: size.width, height: size.height), display: true)
        if slots[selected] == nil { selected = slots.firstIndex(where: { $0 != nil }) ?? 0 }
        draw(focus: true)
        refresh()
        timer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in self?.refresh() }
    }

    private func saveDraft() {
        if editing, let key = slots[selected] { drafts[key] = view.field.stringValue }
    }

    func hide() {
        picking = nil
        guard let savedView else { return }
        saveDraft()
        editing = false
        timer?.invalidate()
        timer = nil
        panel?.contentView = savedView
        panel?.setFrame(savedFrame, display: true)
        self.savedView = nil
        panel = nil
    }

    func choose(_ index: Int) {
        hide()
        picking = index
    }

    func focus(_ index: Int, edit: Bool) {
        saveDraft()
        selected = index
        editing = edit
        if let key = slots[index] { markRead(key) }
        draw(focus: true)
    }

    var destination: URL? {
        guard let key = slots[selected], providers[key.provider]?.enabled == true,
              !unavailable.contains(key) else { return nil }
        return cache[key]?.url
    }

    func send() {
        guard editing, let key = slots[selected], let provider = providers[key.provider],
              provider.supports("send"), !sending.contains(key), destination != nil else { return }
        let text = view.field.stringValue
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        drafts[key] = text
        sending.insert(key)
        notices[key] = "Sending…"
        draw()
        Task { @MainActor [weak self] in
            let result = await Task.detached { Result { try provider.send(id: key.id, message: text) } }.value
            guard let self else { return }
            self.sending.remove(key)
            if case .success = result {
                self.notices[key] = "Queued"
                if self.drafts[key] == text { self.drafts[key] = nil }
                if self.visible, self.editing, self.slots[self.selected] == key, self.view.field.stringValue == text {
                    self.view.field.stringValue = ""
                }
                self.refresh()
            } else {
                self.notices[key] = "Unconfirmed · check chat before retrying"
            }
            self.draw()
        }
    }

    private func refresh() {
        guard visible, !refreshing else { return }
        let groups = Dictionary(grouping: slots.compactMap { $0 }, by: { $0.provider })
        guard !groups.isEmpty else { return }
        refreshing = true
        let current = providers
        Task { @MainActor [weak self] in
            await withTaskGroup(of: ([SessionID], [SessionPlugin.Session]).self) { group in
                for (name, keys) in groups {
                    group.addTask {
                        guard let plugin = current[name], plugin.enabled else { return (keys, []) }
                        return (keys, (try? plugin.preview(ids: keys.map { $0.id })) ?? [])
                    }
                }
                for await (keys, rows) in group {
                    guard let self, self.visible else { continue }
                    for key in keys where self.slots.contains(key) {
                        guard let row = rows.first(where: { $0.id == key.id }) else {
                            self.unavailable.insert(key)
                            continue
                        }
                        self.unavailable.remove(key)
                        if self.cache[key]?.revision != row.revision, self.notices[key] == "Queued" {
                            self.notices[key] = nil
                        }
                        self.cache[key] = row
                        if self.defaults.string(forKey: key.readKey) == nil || (self.editing && self.slots[self.selected] == key) {
                            self.markRead(key)
                        }
                    }
                    self.draw()
                }
            }
            self?.refreshing = false
            if let self, self.visible, Set(self.slots.compactMap({ $0 })) != Set(groups.values.flatMap({ $0 })) {
                self.refresh()
            }
        }
    }

    private func draw(focus: Bool = false) {
        guard visible else { return }
        for index in slots.indices {
            let card = view.cards[index]
            card.highlight(index == selected)
            guard let key = slots[index] else {
                card.update(title: "Empty slot", source: "", state: "", text: "Press \(bindings.label("focus\(index + 1)")) to choose a conversation")
                continue
            }
            let provider = providers[key.provider]
            let row = cache[key]
            let missing = provider == nil || unavailable.contains(key)
            let unread = unread(key, revision: row?.revision) && !(editing && selected == index)
            let state = missing ? "Unavailable" : (row?.state ?? "Loading…")
            let source = [provider?.manifest.name, row?.project].compactMap { $0 }.joined(separator: " · ")
            card.update(title: row?.title ?? "Pinned chat", source: source,
                        state: state + (unread ? " · Unread" : ""),
                        text: missing ? "Check plugin or replace this pin" : (row?.reply ?? "Waiting for preview…"))
        }
        let key = slots[selected]
        let row = key.flatMap { cache[$0] }
        let plugin = key.flatMap { providers[$0.provider] }
        let canSend = destination != nil && plugin?.supports("send") == true
        let target = [plugin?.manifest.name, row?.project, row?.title].compactMap { $0 }.joined(separator: " · ")
        let wasEditable = view.field.isEditable
        view.configure(index: selected, title: target, editing: editing, canSend: canSend,
                       note: key.flatMap { notices[$0] }, bindings: bindings)
        if focus || (editing && canSend && !wasEditable) {
            view.field.stringValue = editing ? (key.flatMap { drafts[$0] } ?? "") : ""
            panel?.makeFirstResponder(editing ? view.field : view)
            if editing { view.field.currentEditor()?.moveToEndOfDocument(nil) }
        }
    }
}
