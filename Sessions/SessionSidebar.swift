import AppKit

// Following selection and scrolling here both leave unread status intact.
final class SessionSidebar: NSView {
    private struct Version: Equatable {
        let key: SessionID
        let revision: String?
        let updatedAt: Double
        let state: String?
    }
    private struct Snapshot {
        let version: Version
        let messages: [SessionPlugin.Message]
    }
    private let heading = NSTextField(labelWithString: "")
    private let source = NSTextField(labelWithString: "")
    private let hint = NSTextField(labelWithString: "")
    private let history = SessionTranscript(passive: true)
    private let replyBox = NSScrollView()
    private let composer = SessionReplyView()
    private let send = NSButton()
    private var replyHint = ""
    private(set) var replyKey: SessionID?
    var saveDraft: ((SessionID, String) -> Void)?
    var submit: (() -> Void)?
    var draft: String { composer.string }
    var composing: Bool { window?.firstResponder === composer }
    private let loader = DispatchQueue(label: "launcher.session.selection", qos: .userInitiated)
    private var pending: DispatchWorkItem?
    private var hover: DispatchWorkItem?
    private var version: Version?
    private var recent: [Snapshot] = []
    private var restoreList: (() -> Void)?
    var inList: Bool { restoreList != nil }
    var key: SessionID? { version?.key }
    var focusChanged: ((Bool) -> Void)?
    var messages: [SessionPlugin.Message] { history.rows }
    private weak var previous: NSResponder?
    private var selection: NSRange?
    private var help = "" { didSet { updateHint(focused) } }
    var focused: Bool { window?.firstResponder === self || composing }
    override var acceptsFirstResponder: Bool { key != nil }

    func focus() {
        guard let window, !focused, key != nil else { return }
        cancelHover()
        let editor = window.firstResponder as? NSTextView
        previous = (editor?.isFieldEditor == true ? editor?.delegate as? NSTextField : nil) ?? window.firstResponder
        selection = editor?.selectedRange()
        window.makeFirstResponder(self)
    }

    func leave() {
        guard focused, let window else { return }
        window.makeFirstResponder(previous)
        if let selection, let editor = (previous as? NSTextField)?.currentEditor(),
           NSMaxRange(selection) <= editor.string.utf16.count {
            editor.selectedRange = selection
        }
    }

    func beginReply(_ draft: String, bindings: SessionBindings) {
        guard let key, let window, !composing else { return }
        focus()
        replyKey = key
        replyHint = "⇧↵ 换行    " + bindings.label("back") + " 收起并保留草稿"
        send.title = "发送 " + bindings.label("send")
        send.isEnabled = true
        replyBox.isHidden = false
        send.isHidden = false
        needsLayout = true
        layoutSubtreeIfNeeded()
        composer.setDraft(draft)
        window.makeFirstResponder(composer)
        composer.scrollRangeToVisible(composer.selectedRange())
    }

    func endReply() {
        if composing { window?.makeFirstResponder(self) }
    }

    func setDraft(_ text: String) { composer.setDraft(text) }

    private func composerFocus(_ active: Bool) {
        if !active, let key = replyKey {
            saveDraft?(key, draft)
            replyKey = nil
            replyBox.isHidden = true
            send.isHidden = true
            needsLayout = true
        }
        updateHint(active)
        focusChanged?(active)
    }

    @objc private func submitReply() { submit?() }

    func sendingReply(_ key: SessionID) {
        guard replyKey == key else { return }
        send.isEnabled = false
        replyHint = "正在发送…"
        updateHint(true)
    }

    func finishReply(_ key: SessionID, accepted: Bool) {
        guard replyKey == key else { return }
        send.isEnabled = true
        replyHint = accepted ? "已排队    ⇧↵ 换行    Esc 收起" : "发送未确认，请先检查原对话"
        updateHint(true)
    }

    override func becomeFirstResponder() -> Bool {
        updateHint(true)
        focusChanged?(true)
        return true
    }

    override func resignFirstResponder() -> Bool {
        updateHint(false)
        focusChanged?(false)
        return true
    }

    private func updateHint(_ active: Bool) {
        layer?.borderWidth = active ? 2 : 0
        hint.textColor = active ? source.textColor : SparkTheme.colors.muted
        if active && replyKey != nil { hint.stringValue = replyHint }
        else { hint.stringValue = active ? "J/K 滚动   gg 顶部   ⇧G 底部   L 返回   Tab 回复   ↵ 放大" : help }
    }

    func handleJump(_ event: NSEvent) -> Bool { history.handleJump(event) }

    func navigate(_ direction: SessionCommand.Direction) {
        switch direction {
        case .up, .down:
            history.scrollTo(history.contentView.bounds.minY + (direction == .up ? -52 : 52))
        case .left: page(down: false)
        case .right: leave()
        }
    }

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        source.font = .systemFont(ofSize: 13, weight: .semibold)
        heading.font = .systemFont(ofSize: 18, weight: .semibold)
        hint.font = .systemFont(ofSize: 12, weight: .medium)
        for label in [source, heading, hint] {
            label.lineBreakMode = .byTruncatingTail
            addSubview(label)
        }
        addSubview(history)
        composer.install(in: replyBox)
        composer.focusChanged = { [weak self] active in self?.composerFocus(active) }
        replyBox.isHidden = true
        addSubview(replyBox)
        send.bezelStyle = .rounded
        send.target = self
        send.action = #selector(submitReply)
        send.isHidden = true
        addSubview(send)
        applyTheme()
    }

    func applyTheme() {
        let colors = SparkTheme.colors
        layer?.backgroundColor = colors.inset.cgColor
        layer?.borderColor = colors.accent.cgColor
        source.textColor = colors.accent
        heading.textColor = colors.text
        composer.applyTheme(in: replyBox)
        replyBox.layer?.borderColor = colors.accent.cgColor
        history.applyTheme()
        updateHint(focused)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        let width = bounds.width - 36, height = bounds.height
        source.frame = NSRect(x: 18, y: height-35, width: width, height: 19)
        heading.frame = NSRect(x: 18, y: height-65, width: width, height: 26)
        let input = replyBox.isHidden ? 0 : min(116, floor(height * 0.17)) + 12
        history.frame = NSRect(x: 14, y: 42+input, width: bounds.width-28, height: max(1, height-120-input))
        hint.frame = NSRect(x: 18, y: 12, width: width - (send.isHidden ? 0 : 90), height: 19)
        if !replyBox.isHidden {
            replyBox.frame = NSRect(x: 14, y: 42, width: bounds.width-28, height: input-12)
            composer.fit(in: replyBox)
            send.frame = NSRect(x: bounds.width-104, y: 5, width: 96, height: 33)
        }
    }

    func mountList(in panel: NSPanel, field: NSTextField, list: NSScrollView) {
        guard !inList, let content = panel.contentView, let screen = panel.screen ?? NSScreen.main else { return }
        let original = (panel.frame, field.frame, list.frame)
        restoreList = { [weak panel, weak field, weak list] in
            panel?.setFrame(original.0, display: false)
            field?.frame = original.1
            list?.frame = original.2
        }
        let area = screen.visibleFrame.insetBy(dx: 14, dy: 14)
        let width = min(1190, area.width), height = min(760, area.height)
        let left = max(width-640, floor(width*0.42))
        panel.setFrame(NSRect(x: floor(area.midX-width/2), y: floor(area.midY-height/2),
                              width: width, height: height), display: false)
        field.frame = NSRect(x: left+16, y: height-64, width: width-left-32, height: 48)
        list.frame = NSRect(x: left+16, y: 16, width: width-left-32, height: height-92)
        frame = NSRect(x: 0, y: 0, width: left, height: height)
        content.addSubview(self)
        layoutSubtreeIfNeeded()
    }

    func unmount() {
        clear()
        removeFromSuperview()
        restoreList?()
        restoreList = nil
    }

    // Crossing another card on the way to the scrollbar must not change the chat.
    func scheduleHover(_ action: @escaping () -> Void) {
        guard !focused else { return }
        hover?.cancel()
        let work = DispatchWorkItem(block: action)
        hover = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.09, execute: work)
    }

    func cancelHover() {
        hover?.cancel()
        hover = nil
    }

    func page(down: Bool) {
        let delta = history.contentSize.height * (down ? 0.85 : -0.85)
        history.scrollTo(history.contentView.bounds.minY + delta)
    }

    func clear() {
        leave()
        cancelHover()
        pending?.cancel()
        pending = nil
        version = nil
        heading.stringValue = "选择一条对话"
        heading.toolTip = nil
        source.stringValue = "对话预览"
        history.reset()
        help = ""
    }

    func resetCache() {
        clear()
        recent.removeAll()
    }

    func show(_ key: SessionID, row: SessionPlugin.Session, provider: SessionPlugin,
              label: String, bindings: SessionBindings, project: SessionProjectTag? = nil) {
        let next = Version(key: key, revision: row.revision, updatedAt: row.updatedAt, state: row.state)
        source.setSessionLabel(label, project: project)
        heading.stringValue = row.title
        heading.toolTip = row.title
        guard version != next else { return }
        let changed = version?.key != key
        if changed { leave() }
        version = next
        pending?.cancel()
        if changed { history.reset() }
        let shortcut = inList ? "←" : bindings.label("focusPreview")
        let instructions = shortcut + " 进入预览    ·    PgUp / PgDn 翻页    ·    " + bindings.label("expand") + " 放大"
        if let index = recent.firstIndex(where: { $0.version == next }) {
            let cached = recent.remove(at: index)
            recent.append(cached)
            history.render(cached.messages)
            help = instructions
            return
        }
        if row.isCloudChat {
            history.render([.init(role: "assistant", text: row.reply ?? row.title)])
            help = bindings.label("open") + " 在 ChatGPT 桌面端打开"
            return
        }
        if row.state == "Queued" {
            history.render([.init(role: "user", text: row.title)])
            help = "已排队"
            return
        }
        if history.rows.isEmpty, let reply = row.reply, !reply.isEmpty {
            history.render([.init(role: "assistant", text: reply)])
        }
        help = "正在读取对话…"
        let task = DispatchWorkItem { [weak self] in
            var messages = (try? provider.history(id: key.id)) ?? []
            if messages.isEmpty {
                let reply = row.reply ?? (try? provider.preview(ids: [key.id]))?.first(where: { $0.id == key.id })?.reply
                if let reply, !reply.isEmpty { messages = [.init(role: "assistant", text: reply)] }
            }
            // Keep preview layout work bounded even for chats with very long code blocks.
            let result = Self.excerpt(messages)
            DispatchQueue.main.async { [weak self] in
                guard let self, self.version == next, provider.enabled else { return }
                self.pending = nil
                if result.isEmpty {
                    self.help = "暂无更多内容    ·    " + bindings.label("expand") + " 放大"
                    return
                }
                self.recent.removeAll { $0.version.key == key }
                if self.recent.count >= 8 { self.recent.removeFirst() }
                self.recent.append(Snapshot(version: next, messages: result))
                self.history.render(result)
                self.help = instructions
            }
        }
        pending = task
        loader.asyncAfter(deadline: .now() + (changed ? 0.14 : 0.30), execute: task)
    }

    private nonisolated static func excerpt(_ messages: [SessionPlugin.Message]) -> [SessionPlugin.Message] {
        var remaining = 16_000
        var result: [SessionPlugin.Message] = []
        for message in messages.reversed() where remaining > 0 {
            let tail = String(message.text.suffix(remaining))
            let clipped = tail.utf8.count < message.text.utf8.count
            result.append(.init(role: message.role, text: clipped ? "…\n"+tail : tail))
            remaining -= tail.count
        }
        return result.reversed()
    }
}
