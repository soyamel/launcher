import AppKit

private func label(_ size: CGFloat, bold: Bool = false) -> NSTextField {
    let field = NSTextField(labelWithString: "")
    field.font = .systemFont(ofSize: size, weight: bold ? .semibold : .regular)
    field.lineBreakMode = .byTruncatingTail
    return field
}

final class SessionCard: NSView {
    private let slot: Int
    private let number = label(15, bold: true)
    private let source = label(12)
    private let state = label(14, bold: true)
    private let title = label(17, bold: true)
    private let body = label(14)
    var clicked: (() -> Void)?

    init(index: Int) {
        slot = index
        super.init(frame: .zero)
        number.stringValue = String(index + 1)
        state.alignment = .right
        body.cell?.wraps = true
        body.lineBreakMode = .byWordWrapping
        body.maximumNumberOfLines = 0
        for field in [number, source, state, title, body] { addSubview(field) }
        wantsLayer = true
        layer?.cornerRadius = 12
        applyTheme()
    }

    func applyTheme() {
        let colors = SparkTheme.colors
        layer?.backgroundColor = colors.surface.cgColor
        let tint = colors.spectrum.indices.contains(slot) ? colors.spectrum[slot] : nil
        number.textColor = tint ?? colors.accent
        source.textColor = colors.muted
        title.textColor = tint ?? colors.text
        body.textColor = colors.text
        highlight(layer?.borderWidth == 2)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func hitTest(_ point: NSPoint) -> NSView? { frame.contains(point) ? self : nil }
    override func mouseDown(with event: NSEvent) { clicked?() }

    func highlight(_ selected: Bool) {
        layer?.borderWidth = selected ? 2 : 1
        layer?.borderColor = (selected ? SparkTheme.colors.accent : SparkTheme.colors.border).cgColor
    }
    func update(title: String, source: String, state: String, status: SessionStatus? = nil, text: String,
                project: SessionProjectTag? = nil) {
        self.title.stringValue = title
        self.source.setSessionLabel(source, project: project, fromEnd: true)
        self.state.stringValue = state
        needsLayout = true
        self.state.textColor = SparkTheme.colors.status(status?.state, unread: status?.unread == true)
        body.stringValue = text
    }
    override func layout() {
        super.layout()
        let w = bounds.width, h = bounds.height
        let statusWidth = min(205, w * 0.60, state.intrinsicContentSize.width + 6)
        number.frame = NSRect(x: 15, y: h - 35, width: 20, height: 21)
        source.frame = NSRect(x: 37, y: h - 33, width: max(0, w - statusWidth - 56), height: 18)
        state.frame = NSRect(x: w - statusWidth - 15, y: h - 33, width: statusWidth, height: 18)
        title.frame = NSRect(x: 15, y: h - 65, width: w - 30, height: 24)
        body.frame = NSRect(x: 15, y: 13, width: w - 30, height: max(0, h - 85))
    }
}

final class SessionBoardView: NSView {
    let sidebar = SessionSidebar()
    let cards = (0..<4).map { SessionCard(index: $0) }
    private(set) weak var field: NSTextField!
    private var restore: (() -> Void)?
    private weak var searchDelegate: NSTextFieldDelegate?
    private var query = ""
    private var searching = false
    private var batch = false
    let dropdown = SessionDropdown()
    private let disclosure = NSButton()
    private var collapsed = false
    private var menuRows: CGFloat = 2
    private var menuExtension: CGFloat = 0
    private let target = label(14, bold: true)
    private let note = label(12)
    private let hint = label(12)
    private let primary = NSButton()
    private let jump = NSButton()
    private var primaryTitle = ""
    private var jumpTitle = ""
    private var editing = false
    var perform: ((SessionCommand) -> Void)?
    override var acceptsFirstResponder: Bool { true }

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        sidebar.focusChanged = { [weak self] active in self?.showShortcuts(!active) }
        for (index, card) in cards.enumerated() {
            card.clicked = { [weak self] in self?.perform?(.slot(index)) }
            addSubview(card)
        }
        disclosure.isBordered = false
        disclosure.target = self
        disclosure.action = #selector(togglePressed)
        disclosure.isHidden = true
        addSubview(dropdown)
        addSubview(disclosure)
        note.alignment = .right
        for button in [primary, jump] {
            button.bezelStyle = .rounded
            button.target = self
            button.action = #selector(pressed(_:))
        }
        for v in [target, note, hint, primary, jump] as [NSView] { addSubview(v) }
        applyTheme()
    }

    func applyTheme() {
        let colors = SparkTheme.colors
        layer?.backgroundColor = colors.background.cgColor
        disclosure.contentTintColor = colors.accent
        target.textColor = colors.accent
        note.textColor = colors.muted
        hint.textColor = colors.muted
        cards.forEach { $0.applyTheme() }
        sidebar.applyTheme()
        dropdown.applyTheme()
    }
    required init?(coder: NSCoder) { fatalError() }

    // Layer the four cards beneath the existing field. Its NSTextView editor
    // stays attached while a query becomes a preview, including marked text.
    func mount(in panel: NSPanel, input: NSTextField) {
        guard superview == nil, let content = panel.contentView,
              let screen = panel.screen ?? NSScreen.main else { return }
        if sidebar.inList { sidebar.unmount() }
        field = input
        query = input.stringValue
        searchDelegate = input.delegate
        searching = true
        let original = (panel.frame, input.frame, input.font, input.backgroundColor,
                        input.placeholderString, input.isEditable, input.cell?.usesSingleLineMode)
        let siblings = content.subviews.filter { $0 !== input && !$0.isHidden }
        siblings.forEach { $0.isHidden = true }
        restore = { [weak self, weak input, weak panel] in
            guard let self, let input, let panel else { return }
            panel.setFrame(original.0, display: false)
            input.frame = original.1
            input.font = original.2
            input.backgroundColor = original.3
            input.placeholderString = original.4
            input.isEditable = original.5
            input.cell?.usesSingleLineMode = original.6 ?? false
            if !self.searching { input.stringValue = self.query }
            input.delegate = self.searchDelegate
            siblings.forEach { $0.isHidden = false }
        }
        let area = screen.visibleFrame.insetBy(dx: 14, dy: 14)
        // Leave room below the panel before the first preview, even on a laptop.
        menuRows = min(6, max(2, floor((area.height - 570) / SessionDropdown.step)))
        menuExtension = 0
        let room = menuRows * SessionDropdown.step - 16
        let size = NSSize(width: min(1560, area.width), height: min(760, area.height - room))
        let bottom = max(area.minY + room, area.midY - size.height / 2)
        panel.setFrame(NSRect(x: area.midX - size.width / 2, y: bottom,
                              width: size.width, height: size.height), display: false)
        frame = content.bounds
        addSubview(sidebar)
        input.font = .monospacedSystemFont(ofSize: 17, weight: .regular)
        input.backgroundColor = SparkTheme.colors.input
        input.cell?.usesSingleLineMode = true
        content.addSubview(self, positioned: .below, relativeTo: input)
        needsLayout = true
        layoutSubtreeIfNeeded()
    }

    func unmount() {
        guard superview != nil else { return }
        sidebar.unmount()
        if !searching { window?.makeFirstResponder(nil) }
        resetDropdown()
        removeFromSuperview()
        restore?()
        restore = nil
        field = nil
    }

    func beginSearch() {
        if !searching {
            window?.makeFirstResponder(self)
            field.isEditable = true
            field.delegate = searchDelegate
            searching = true
        }
        editing = false
    }

    @objc private func togglePressed() { perform?(.toggleDropdown) }

    private func resetDropdown() {
        collapsed = false
        disclosure.isHidden = true
        dropdown.isHidden = true
        dropdown.replace([], selected: -1)
    }

    func toggleDropdown() {
        guard searching, dropdown.count > 0 else { return }
        collapsed.toggle()
        showDropdown()
    }

    // The hint already occupies 18 points of the menu area. Grow only the
    // bottom edge, keeping the grid, sidebar and field fixed in screen space.
    private func fitMenu() {
        guard let panel = window, let content = panel.contentView else { return }
        let rows = min(menuRows, CGFloat(dropdown.count))
        let extra = dropdown.isHidden ? 0 : rows * SessionDropdown.step - 16
        let delta = extra - menuExtension
        guard delta != 0 else { return }
        menuExtension = extra
        var rect = panel.frame
        rect.origin.y -= delta
        rect.size.height += delta
        panel.setFrame(rect, display: false)
        frame = content.bounds
        needsLayout = true
        layoutSubtreeIfNeeded()
    }

    private func showDropdown() {
        disclosure.isHidden = dropdown.count == 0
        dropdown.isHidden = collapsed || disclosure.isHidden
        fitMenu()
        dropdown.reveal()
        disclosure.image = NSImage(systemSymbolName: collapsed ? "chevron.down" : "chevron.up",
                                   accessibilityDescription: collapsed ? "展开对话菜单" : "收起对话菜单")
        hint.isHidden = !dropdown.isHidden
        needsLayout = true
    }

    @objc private func pressed(_ sender: NSButton) {
        if searching { perform?(sender === jump ? .back : (batch ? .overview : .select)) }
        else if sender === jump { perform?(.open) }
        else { perform?(editing ? .send : .choose) }
    }

    func previewHeading(_ title: String, project: SessionProjectTag? = nil) {
        target.setSessionLabel(title, project: project)
    }

    func showShortcuts(_ visible: Bool) {
        hint.alphaValue = visible ? 1 : 0
        primary.title = visible ? primaryTitle : String(primaryTitle.prefix { !$0.isWhitespace })
        jump.title = visible ? jumpTitle : String(jumpTitle.prefix { !$0.isWhitespace })
    }

    func configureSearch(title: String, detail: String, choices: [SessionDropdown.Choice], selected: Int,
                         valid: Bool, bindings: SessionBindings, latest: Bool = false, projectMenu: Bool = false,
                         batch: Bool = false, project: SessionProjectTag? = nil) {
        self.batch = batch
        previewHeading(title, project: project)
        note.stringValue = detail
        primaryTitle = "固定 " + bindings.label(batch ? "open" : "select")
        primary.isEnabled = valid
        jumpTitle = "取消 " + bindings.label("back")
        showShortcuts(!sidebar.focused)
        jump.isEnabled = true
        hint.stringValue = choices.isEmpty ? "输入对话编号，例如 ss p 1 2 3 4" :
            bindings.label("dropdown") + " 展开对话菜单"
        if latest {
            let navigation = field.stringValue.lowercased().dropFirst(2) == " pp" ?
                "HJKL 移动    " + bindings.label("switchProject") + " 切项目" : "方向键移动"
            hint.stringValue = navigation + "    " + bindings.label("reply") + " 原地回复    " +
                bindings.label("select") + " 固定这组    " + bindings.label("back") + " 返回原布局"
        }
        if projectMenu {
            collapsed = false
            hint.stringValue = bindings.label("dropdown") + " 展开项目菜单"
        }
        hint.stringValue = bindings.label("focusPreview") + " 预览    " + hint.stringValue
        disclosure.toolTip = bindings.label("dropdown") + (projectMenu ? " 展开或收起项目菜单" : " 展开或收起对话菜单")
        dropdown.replace(choices, selected: selected)
        showDropdown()
    }

    func configure(index: Int, title: String, editing: Bool, canSend: Bool,
                   note: String?, bindings: SessionBindings, project: SessionProjectTag? = nil) {
        if searching {
            query = field.stringValue
            window?.makeFirstResponder(self)
            field.delegate = nil
            searching = false
            resetDropdown()
            fitMenu()
            hint.isHidden = false
        }
        self.editing = editing
        previewHeading("SS  /  \(index + 1)   " + (title.isEmpty ? "选择对话" : title), project: project)
        self.note.stringValue = note ?? ""
        field.isEditable = editing && canSend
        field.placeholderString = editing ? (canSend ? "回复 " + title : "当前对话无法回复") :
            bindings.label("switchProject") + " 切换项目    " + bindings.label("focusPreview") + " 预览    " + bindings.label("reply") + " 回复当前对话"
        primaryTitle = editing ? "发送 " + bindings.label("send") : "更换 " + bindings.label("choose")
        primary.isEnabled = !editing || (canSend && note != "Sending…")
        jumpTitle = "打开 " + bindings.label("open")
        showShortcuts(!sidebar.focused)
        jump.isEnabled = !title.isEmpty
        let keys = (1...4).map { bindings.label((editing ? "slot" : "focus") + String($0)) }.joined(separator: " ")
        let directions = bindings.movementHint(editing: editing)
        let more = bindings.label("expand") + " 放大     " + bindings.label("newChat") + " 新对话"
        hint.stringValue = editing ? "\(directions)     \(keys)  切换     \(more)     \(bindings.label("back"))  返回四窗" :
            "\(directions)     \(keys)  回复     \(more)     \(bindings.label("latest")) 最新     \(bindings.label("group"))  换组     \(bindings.label("remove"))  移除     \(bindings.label("back"))  关闭"
        needsLayout = true
    }
    override func layout() {
        super.layout()
        guard let field else { return }
        let h = bounds.height
        let left = min(540, floor(bounds.width * 0.36), max(0, bounds.width - 560))
        sidebar.frame = NSRect(x: 0, y: menuExtension, width: left, height: h - menuExtension)
        let w = bounds.width - left
        // Keep the grid and composer fixed when switching projects or toggling the menu.
        let width = min(w - 42, 800), x = left + (w - width) / 2
        let y = menuExtension + 56
        let gridBottom = y + 56
        let cw = (w - 42) / 2
        let ch = (h - gridBottom - 28) / 2
        for (i, card) in cards.enumerated() {
            card.frame = NSRect(x: left + (i % 2 == 0 ? 14 : w - 14 - cw),
                                y: i < 2 ? h - 14 - ch : gridBottom, width: cw, height: ch)
        }
        if !dropdown.isHidden {
            let rect = NSRect(x: x, y: 12, width: width, height: menuExtension + 18)
            if dropdown.frame != rect {
                dropdown.frame = rect
                dropdown.layoutSubtreeIfNeeded()
                dropdown.reveal()
            }
        }
        let reserved = min(width / 2, note.intrinsicContentSize.width + 12)
        target.frame = NSRect(x: x, y: y + 22, width: width - reserved, height: 22)
        note.frame = NSRect(x: x + width - reserved, y: y + 22, width: reserved, height: 20)
        let toggle: CGFloat = disclosure.isHidden ? 0 : 30
        let actionWidth = (200 - toggle) / 2
        field.frame = NSRect(x: x, y: y - 14, width: width - 205, height: 29)
        disclosure.frame = NSRect(x: field.frame.maxX, y: y - 14, width: toggle, height: 29)
        primary.frame = NSRect(x: x + width - 2 * actionWidth, y: y - 17, width: actionWidth, height: 35)
        jump.frame = NSRect(x: x + width - actionWidth, y: y - 17, width: actionWidth, height: 35)
        hint.frame = NSRect(x: x, y: y - 45, width: width, height: 20)
    }
}
