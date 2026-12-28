import AppKit

struct SessionProject {
    let plugin: SessionPlugin
    let source: SessionPlugin.Session
    let path: String
    let key: String

    init?(_ plugin: SessionPlugin, _ source: SessionPlugin.Session) {
        guard let path = source.projectPath, path.hasPrefix("/"), source.id != nil else { return nil }
        self.plugin = plugin
        self.source = source
        self.path = path
        key = plugin.key + ":" + (source.projectId.map { "id:" + $0 } ?? path)
    }

    var canCreate: Bool {
        plugin.supports("create") && source.state != "Queued" &&
            (!source.isCloudChat || plugin.supports("createInLinkedProject"))
    }

    var location: String { (path as NSString).abbreviatingWithTildeInPath }
}

// Build the menu once from the recency-sorted index. Moving between projects
// changes only the four preview keys, without another list request.
final class SessionProjectPicker {
    struct Group {
        let project: SessionProject
        var keys: [SessionID]
    }
    private(set) var groups: [Group] = []
    private(set) var index = 0
    private var preferredKey: String?

    init(current: SessionProject?) { preferredKey = current?.key }

    func populate(_ rows: [(SessionID, SessionProject)]) {
        var positions: [String: Int] = [:]
        groups.removeAll()
        for (key, project) in rows {
            if let i = positions[project.key] {
                if groups[i].keys.count < 4 { groups[i].keys.append(key) }
            } else {
                positions[project.key] = groups.count
                groups.append(Group(project: project, keys: [key]))
            }
        }
        index = preferredKey.flatMap { positions[$0] } ?? 0
    }

    func select(_ row: Int) -> Group? {
        guard groups.indices.contains(row) else { return nil }
        index = row
        preferredKey = groups[row].project.key
        return groups[row]
    }
}

enum SessionProjectAction {
    case alias(SessionProject), create(SessionProject)
    var project: SessionProject {
        switch self {
        case .alias(let project), .create(let project): return project
        }
    }
}

struct SessionProjectTag {
    let name: String
    let color: NSColor
}

extension NSTextField {
    func setSessionLabel(_ text: String, project: SessionProjectTag?, fromEnd: Bool = false) {
        guard let project, !project.name.isEmpty,
              let range = text.range(of: project.name, options: fromEnd ? .backwards : []) else {
            stringValue = text
            return
        }
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = lineBreakMode
        let label = NSMutableAttributedString(string: text, attributes: [
            .font: font ?? NSFont.systemFont(ofSize: 13), .foregroundColor: textColor ?? NSColor.labelColor,
            .paragraphStyle: style
        ])
        label.addAttribute(.foregroundColor, value: project.color, range: NSRange(range, in: text))
        attributedStringValue = label
    }
}

final class SessionProjects {
    private let defaults: UserDefaults
    private let preference = "sessions.projectAliases"
    private(set) var aliases: [String: String]
    // Project ordinals stay stable while the panel is open, even during list refreshes.
    private var order: [String: [SessionID]] = [:]
    private var colorIndices: [String: Int]
    private static let palette: [NSColor] = [
        0x73D6FF, 0xFF98B6, 0x79E2BD, 0xC6A6FF, 0xFFB27C, 0xD6E980, 0x95ABFF, 0xF6A0F7
    ].map(NSColor.init(sparkRGB:))
    private static let lightPalette: [NSColor] = [
        0x006187, 0xA12F56, 0x006A51, 0x7043A3, 0x934411, 0x596612, 0x364DA4, 0x8E378E
    ].map(NSColor.init(sparkRGB:))

    init(defaults: UserDefaults) {
        self.defaults = defaults
        colorIndices = defaults.dictionary(forKey: "sessions.projectColors") as? [String: Int] ?? [:]
        aliases = defaults.dictionary(forKey: preference) as? [String: String] ?? [:]
    }

    // Use the same stable identity as aliases. Renaming or sorting can't change a color.
    func tag(_ project: SessionProject, numbered: Bool = false) -> SessionProjectTag {
        let index: Int
        if let saved = colorIndices[project.key] { index = saved }
        else {
            index = colorIndices.count
            colorIndices[project.key] = index
            defaults.set(colorIndices, forKey: "sessions.projectColors")
        }
        let light = SparkTheme.current.isLight
        let palette = light ? Self.lightPalette : Self.palette
        let color = palette.indices.contains(index) ? palette[index] :
            NSColor(hue: (CGFloat(index) * 0.618034).truncatingRemainder(dividingBy: 1),
                    saturation: light ? 0.75 : 0.38, brightness: light ? 0.42 : 1, alpha: 1)
        return SessionProjectTag(name: label(project, numbered: numbered), color: color)
    }

    func resetOrder() { order.removeAll() }

    func register(_ projects: [SessionProject]) {
        for project in projects {
            guard let id = project.source.id else { continue }
            let key = SessionID(provider: project.plugin.key, id: id)
            if order[project.key]?.contains(key) != true { order[project.key, default: []].append(key) }
        }
    }

    func shortcut(_ token: String) -> SessionID? {
        let digits = token.drop(while: { $0.isLetter })
        let letters = token.dropLast(digits.count).lowercased()
        guard digits.allSatisfy({ $0.isNumber }), let index = Int(digits), index > 0,
              let project = aliases.first(where: { $0.value == letters })?.key,
              let rows = order[project], index <= rows.count else { return nil }
        return rows[index - 1]
    }

    func isShortcut(_ token: String) -> Bool {
        let letters = token.prefix(while: { $0.isLetter })
        let rest = token.dropFirst(letters.count)
        return !rest.isEmpty && rest.allSatisfy { $0.isNumber } && aliases.values.contains(letters.lowercased())
    }

    func label(_ project: SessionProject, numbered: Bool = false) -> String {
        guard var alias = aliases[project.key] else { return project.source.project }
        if numbered, let index = order[project.key]?.firstIndex(where: { $0.id == project.source.id }) {
            alias += String(index + 1)
        }
        return "[\(alias)] \(project.source.project)"
    }

    func save(_ input: String, for project: SessionProject) -> String? {
        let alias = input.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if !alias.isEmpty {
            guard alias.count <= 12, alias.allSatisfy({ $0.isASCII && $0.isLetter }) else { return "别名请用 1–12 个英文字母" }
            let commands = ["alias", "pp", "wait", "need", "done", "run", "running", "unread", "cdx", "codex"]
            guard !commands.contains(alias), SessionPreview(alias) == nil else { return "这个名字已用于 ss 命令，请换一个" }
            guard !aliases.contains(where: { $0.value == alias && $0.key != project.key }) else { return "其他项目已使用 [\(alias)]" }
        }
        aliases[project.key] = alias.isEmpty ? nil : alias
        defaults.set(aliases, forKey: preference)
        return nil
    }

    func unique(_ sorted: [SessionProject]) -> [SessionProject] {
        var seen = Set<String>()
        return sorted.filter { seen.insert($0.key).inserted }
    }

    func matching(_ query: String, in projects: [SessionProject]) -> [SessionProject] {
        let word = query.lowercased()
        if let aliased = projects.first(where: { aliases[$0.key] == word }) { return [aliased] }
        let exact = projects.filter {
            [$0.source.project, $0.path, $0.location].contains { $0.lowercased() == word }
        }
        if !exact.isEmpty { return exact }
        return projects.filter { project in
            let value = word.contains("/") ? project.path : project.source.project
            return value.localizedCaseInsensitiveContains(query)
        }
    }
}

// Keep the board, current reply and search intact beneath the temporary editor.
final class SessionProjectPrompt: NSView {
    let action: SessionProjectAction
    let input = NSTextField()
    private(set) var composer: SessionReplyView?
    var value: String { composer?.string ?? input.stringValue }
    let note = NSTextField(labelWithString: "")
    var sending = false
    var submit: (() -> Void)?
    var onDismiss: (() -> Void)?
    private let button = NSButton()
    private weak var previous: NSResponder?
    private var selection: NSRange?

    init(action: SessionProjectAction, in panel: NSPanel, projects: SessionProjects,
         card: SessionCard? = nil, slot: Int? = nil, replacing: Bool = false) {
        self.action = action
        let content = panel.contentView!
        super.init(frame: content.bounds)
        let editor = panel.firstResponder as? NSTextView
        previous = (editor?.isFieldEditor == true ? editor?.delegate as? NSTextField : nil) ?? panel.firstResponder
        selection = editor?.selectedRange()
        if let card, let slot, case .create(let project) = action {
            // Keep the rest of the board visible. Only the destination card changes.
            content.layoutSubtreeIfNeeded()
            let frame = card.convert(card.bounds, to: content)
            let box = NSView(frame: frame)
            let w = frame.width, h = frame.height
            let accent = SparkTheme.colors.accent
            box.wantsLayer = true
            box.layer?.backgroundColor = SparkTheme.colors.surface.cgColor
            box.layer?.borderColor = accent.cgColor
            box.layer?.borderWidth = 2
            box.layer?.cornerRadius = 12
            let title = NSTextField(labelWithString: "\(slot + 1)    \(projects.label(project))  ·  新对话")
            title.textColor = accent
            title.font = .systemFont(ofSize: 16, weight: .semibold)
            title.lineBreakMode = .byTruncatingMiddle
            title.setSessionLabel(title.stringValue, project: projects.tag(project))
            title.toolTip = project.path
            title.frame = NSRect(x: 14, y: h - 34, width: w - 28, height: 23)
            let scroll = NSScrollView(frame: NSRect(x: 12, y: 44, width: w - 24, height: max(30, h - 86)))
            let text = SessionReplyView()
            composer = text
            text.install(in: scroll)
            scroll.layer?.borderColor = SparkTheme.colors.border.cgColor
            text.fit(in: scroll)
            note.stringValue = replacing ? "发送后替换第 \(slot + 1) 格 · Esc 取消" : "输入第一条消息 · Esc 取消"
            note.font = .systemFont(ofSize: 12, weight: .medium)
            note.textColor = replacing ? accent : SparkTheme.colors.muted
            note.frame = NSRect(x: 14, y: 12, width: w - 144, height: 20)
            note.lineBreakMode = .byTruncatingTail
            button.frame = NSRect(x: w - 128, y: 6, width: 120, height: 32)
            button.bezelStyle = .rounded
            button.target = self
            button.action = #selector(pressed)
            button.title = "新建并发送 ↵"
            for view in [title, scroll, note, button] as [NSView] { box.addSubview(view) }
            addSubview(box)
            content.addSubview(self, positioned: .above, relativeTo: nil)
            panel.makeFirstResponder(text)
            return
        }
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.withAlphaComponent(0.55).cgColor
        let w = min(610, bounds.width - 32)
        let box = NSView(frame: NSRect(x: (bounds.width-w)/2, y: (bounds.height-182)/2, width: w, height: 182))
        box.wantsLayer = true
        box.layer?.backgroundColor = SparkTheme.colors.surface.cgColor
        box.layer?.cornerRadius = 12
        box.layer?.borderWidth = 1
        box.layer?.borderColor = SparkTheme.colors.border.cgColor
        addSubview(box)
        let title = NSTextField(labelWithString: "")
        let path = NSTextField(labelWithString: action.project.location)
        title.frame = NSRect(x: 18, y: 135, width: w-36, height: 26)
        title.font = .systemFont(ofSize: 18, weight: .semibold)
        title.textColor = SparkTheme.colors.accent
        title.lineBreakMode = .byTruncatingTail
        path.frame = NSRect(x: 18, y: 110, width: w-36, height: 22)
        path.lineBreakMode = .byTruncatingMiddle
        path.toolTip = action.project.path
        input.frame = NSRect(x: 20, y: 58, width: w-40, height: 38)
        input.font = .systemFont(ofSize: 20)
        input.cell?.usesSingleLineMode = true
        input.focusRingType = .none
        input.backgroundColor = SparkTheme.colors.input
        input.textColor = SparkTheme.colors.text
        note.frame = NSRect(x: 18, y: 16, width: w-150, height: 23)
        button.frame = NSRect(x: w-132, y: 10, width: 118, height: 33)
        button.bezelStyle = .rounded
        button.target = self
        button.action = #selector(pressed)
        for v in [path, note] { v.textColor = SparkTheme.colors.muted }
        switch action {
        case .alias(let project):
            title.setSessionLabel("项目别名  ·  " + projects.label(project), project: projects.tag(project))
            input.stringValue = projects.aliases[project.key] ?? ""
            input.placeholderString = "输入别名，例如 l"
            note.stringValue = "留空保存可移除别名    Esc 取消"
            button.title = "保存 ↵"
        case .create(let project):
            title.setSessionLabel("新对话  ·  " + projects.label(project), project: projects.tag(project))
            input.placeholderString = "输入第一条消息"
            note.stringValue = "Enter 新建并发送    Esc 取消"
            button.title = "新建并发送 ↵"
        }
        for view in [title, path, input, note, button] { box.addSubview(view) }
        content.addSubview(self, positioned: .above, relativeTo: nil)
        panel.makeFirstResponder(input)
        input.selectText(nil)
    }

    required init?(coder: NSCoder) { fatalError() }
    @objc private func pressed() { submit?() }

    func setSending(_ active: Bool) {
        sending = active
        input.isEditable = !active
        composer?.isEditable = !active
        button.isEnabled = !active
        note.stringValue = active ? "正在新建对话…" : "未确认发送，请先检查原项目，避免重复发送"
        if !active {
            note.toolTip = note.stringValue
            if let composer { window?.makeFirstResponder(composer) }
            else { window?.makeFirstResponder(input) }
        }
    }

    func dismiss() {
        let panel = window
        panel?.makeFirstResponder(nil)
        removeFromSuperview()
        if let previous {
            panel?.makeFirstResponder(previous)
            if let selection, let editor = panel?.firstResponder as? NSTextView,
               NSMaxRange(selection) <= (editor.string as NSString).length { editor.setSelectedRange(selection) }
        }
        onDismiss?()
        onDismiss = nil
    }
}

extension AppDelegate {
    var selectedProjectAction: SessionProjectAction? {
        guard sessionFilter != nil, !board.live.visible, items.indices.contains(table.selectedRow) else { return nil }
        return items[table.selectedRow].projectAction
    }

    func newProjectChat() {
        if board.visible || board.live.visible {
            guard let project = board.activeProject() else { NSSound.beep(); return }
            showProjectPrompt(.create(project))
        } else if let project = selectedProjectAction?.project {
            showProjectPrompt(.create(project))
        } else if items.indices.contains(table.selectedRow), let key = items[table.selectedRow].session,
                  let list = sessionResults?.first(where: { $0.plugin.key == key.provider }),
                  let row = list.rows?.first(where: { $0.id == key.id }), let project = SessionProject(list.plugin, row) {
            showProjectPrompt(.create(project))
        } else { NSSound.beep() }
    }

    func showProjectPrompt(_ action: SessionProjectAction) {
        guard projectPrompt == nil else { return }
        if case .create(let project) = action, !project.canCreate { NSSound.beep(); return }
        board.listRefresh?.cancel()
        let grid = board.visible || (board.live.visible && (previewCommand || board.picking != nil))
        let destination = grid ? board.prepareNewChat() : nil
        let slot = destination?.slot
        let prompt = SessionProjectPrompt(action: action, in: panel, projects: board.projects,
                                          card: slot.map { board.live.cards[$0] }, slot: slot,
                                          replacing: destination?.replacing == true)
        if grid { prompt.onDismiss = { [weak self] in self?.board.finishNewChat() } }
        projectPrompt = prompt
        prompt.submit = { [weak self, weak prompt] in
            guard let self, let prompt, !prompt.sending, self.projectPrompt === prompt else { return }
            let value = prompt.value
            switch action {
            case .alias(let project):
                if let error = self.board.projects.save(value, for: project) {
                    prompt.note.stringValue = error
                    return
                }
                prompt.dismiss()
                self.projectPrompt = nil
                let index = self.table.selectedRow
                self.showSessions(self.sessionFilter ?? "alias")
                if self.items.indices.contains(index) {
                    self.table.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
                    self.table.scrollRowToVisible(index)
                }
            case .create(let project):
                guard !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { NSSound.beep(); return }
                prompt.setSending(true)
                Task { @MainActor [weak self, weak prompt] in
                    let row = await Task.detached { try? project.plugin.create(from: project.source, message: value) }.value
                    guard let self, let prompt, self.projectPrompt === prompt else { return }
                    guard let row, let key = self.board.remember(row, from: project.plugin) else {
                        prompt.setSending(false)
                        return
                    }
                    prompt.dismiss()
                    self.projectPrompt = nil
                    self.board.numbers.register([key])
                    self.sessionResults = self.sessionResults?.map { list in
                        guard list.plugin.key == project.plugin.key else { return list }
                        return SessionList(plugin: list.plugin, rows: [row] + (list.rows ?? []), indexOnly: list.indexOnly)
                    }
                    if let slot, self.board.visible {
                        self.board.insertCreatedPin(key, at: slot)
                    } else if let slot, self.board.picking != nil {
                        self.board.targetSlot(slot)
                        self.stageSession(key)
                    } else if let slot, self.previewCommand, let query = self.sessionFilter {
                        var layout = self.board.live.keys
                        while layout.count <= slot { layout.append(nil) }
                        layout[slot] = key
                        self.board.live.cursor = slot
                        self.board.live.originalCursor = nil
                        self.board.previewIndex = nil
                        self.showSessions(query, justFetched: true, createdLayout: layout)
                    } else if let slot {
                        self.sessionResults = nil
                        self.sessionFilter = nil
                        self.board.pin(key, to: slot)
                        self.board.show(in: self.panel, input: self.field, plugins: self.plugins)
                    } else {
                        // A new chat from the list never overwrites a pin.
                        self.board.hide()
                        self.sessionFilter = nil
                        self.previewCommand = false
                        self.field.stringValue = "ss "
                        self.showSessions("", preserving: key)
                        self.board.listRefresh?.cancel()
                        self.board.showLive([key], in: self.panel, field: self.field, table: self.table, plugins: self.plugins)
                        self.board.live.cursor = 0
                        self.board.expand()
                    }
                }
            }
        }
    }
}
