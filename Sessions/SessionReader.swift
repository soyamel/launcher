import AppKit

// Focus changes from both the keyboard and mouse should update the hints.
final class SessionReplyView: NSTextView {
    func applyTheme(in replyBox: NSScrollView) {
        textColor = SparkTheme.colors.text
        insertionPointColor = SparkTheme.colors.accent
        replyBox.backgroundColor = SparkTheme.colors.input
    }

    func install(in replyBox: NSScrollView) {
        self.font = .systemFont(ofSize: 17)
        self.isRichText = false
        self.allowsUndo = true
        self.isAutomaticQuoteSubstitutionEnabled = false
        self.isAutomaticDashSubstitutionEnabled = false
        self.isAutomaticTextReplacementEnabled = false
        self.drawsBackground = false
        self.textContainerInset = NSSize(width: 14, height: 10)
        self.isVerticallyResizable = true
        self.isHorizontallyResizable = false
        self.autoresizingMask = [.width]
        self.textContainer?.widthTracksTextView = true
        replyBox.hasVerticalScroller = true
        replyBox.autohidesScrollers = true
        applyTheme(in: replyBox)
        replyBox.wantsLayer = true
        replyBox.layer?.cornerRadius = 10
        replyBox.layer?.borderWidth = 1.5
        replyBox.documentView = self
    }

    func fit(in replyBox: NSScrollView) {
        self.minSize = replyBox.contentSize
        self.frame.size.width = replyBox.contentSize.width
        if self.frame.height < replyBox.contentSize.height { self.frame.size.height = replyBox.contentSize.height }
    }

    func setDraft(_ value: String) {
        string = value
        undoManager?.removeAllActions()
        setSelectedRange(NSRange(location: value.utf16.count, length: 0))
    }

    private let draftUndo = UndoManager()
    override var undoManager: UndoManager? { draftUndo }
    var focusChanged: ((Bool) -> Void)?
    override func becomeFirstResponder() -> Bool {
        guard super.becomeFirstResponder() else { return false }
        focusChanged?(true)
        return true
    }
    override func resignFirstResponder() -> Bool {
        guard super.resignFirstResponder() else { return false }
        focusChanged?(false)
        return true
    }
}

// An on-demand reader layered over the same four cards. Never replace the
// panel or its input, and keep a reader's position if they scroll up.
final class SessionReader: NSView {
    let cards = (0..<4).map { SessionCard(index: $0) }
    private let status = NSTextField(labelWithString: "")
    private let replyBox = NSScrollView()
    private let composer = SessionReplyView()
    private let prompt = NSTextField(labelWithString: "")
    private let send = NSButton()
    private var replyPrompt = ""
    private var readingHint = ""
    private var writingHint = ""
    private var sideIndices: [Int] = []
    var perform: ((SessionCommand) -> Void)?
    var composing: Bool { window?.firstResponder === composer }
    var draft: String { composer.string }
    private let heading = NSTextField(labelWithString: "")
    private let hint = NSTextField(labelWithString: "")
    private let scroll = SessionTranscript()
    private var request: UUID?
    private var selection: NSRange?
    private(set) var key: SessionID?
    var visible: Bool { key != nil }
    override var acceptsFirstResponder: Bool { true }

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        heading.font = .systemFont(ofSize: 18, weight: .semibold)
        heading.lineBreakMode = .byTruncatingTail
        hint.font = .systemFont(ofSize: 13, weight: .medium)
        status.font = .systemFont(ofSize: 13, weight: .medium)
        status.alignment = .right
        status.lineBreakMode = .byTruncatingTail
        composer.install(in: replyBox)
        composer.focusChanged = { [weak self] editing in self?.updateFocus(editing) }
        prompt.font = .systemFont(ofSize: 14)
        send.bezelStyle = .rounded
        send.target = self
        send.action = #selector(submit)
        for (index, card) in cards.enumerated() {
            card.clicked = { [weak self] in self?.perform?(.slot(index)) }
            addSubview(card)
        }
        for v in [heading, status, scroll, hint, replyBox, prompt, send] as [NSView] { addSubview(v) }
        applyTheme()
    }

    func applyTheme() {
        let colors = SparkTheme.colors
        layer?.backgroundColor = colors.background.cgColor
        heading.textColor = colors.accent
        hint.textColor = colors.muted
        prompt.textColor = colors.muted
        status.textColor = colors.secondaryAccent
        composer.applyTheme(in: replyBox)
        updateFocus(composing)
        scroll.applyTheme()
        cards.forEach { $0.applyTheme() }
    }
    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        let hasSidebar = sideIndices.count > 1
        let side = hasSidebar ? min(322, floor(bounds.width * 0.32)) : 0
        let left: CGFloat = 18, gap: CGFloat = 14
        let width = bounds.width - 2 * left - (hasSidebar ? side + gap : 0)
        let height = bounds.height
        let inputHeight = min(124, floor(height * 0.19))
        let historyY = 48 + inputHeight + 12
        let reserved = min(width * 0.48, status.intrinsicContentSize.width + 10)
        heading.frame = NSRect(x: left, y: height - 44, width: width - reserved, height: 26)
        status.frame = NSRect(x: left + width - reserved, y: height - 42, width: reserved, height: 21)
        scroll.frame = NSRect(x: left, y: historyY, width: width, height: max(1, height - historyY - 56))
        replyBox.frame = NSRect(x: left, y: 48, width: width, height: inputHeight)
        prompt.frame = NSRect(x: left + 14, y: 48 + inputHeight - 32, width: width - 28, height: 22)
        hint.frame = NSRect(x: left, y: 14, width: width - 96, height: 21)
        send.frame = NSRect(x: left + width - 92, y: 7, width: 96, height: 34)
        composer.fit(in: replyBox)
        for (index, card) in cards.enumerated() {
            guard hasSidebar, let slot = sideIndices.firstIndex(of: index) else { card.isHidden = true; continue }
            card.isHidden = false
            let h = (height - 2 * left + gap) / CGFloat(sideIndices.count) - gap
            card.frame = NSRect(x: width + left + gap, y: height - left - h - CGFloat(slot) * (h + gap),
                                width: side, height: h)
        }
    }

    @objc private func submit() { perform?(.send) }

    private func updateFocus(_ writing: Bool) {
        hint.stringValue = writing ? writingHint : readingHint
        prompt.isHidden = writing || !draft.isEmpty
        replyBox.layer?.borderColor = (writing ? SparkTheme.colors.accent : SparkTheme.colors.border).cgColor
    }

    func beginReply() {
        guard composer.isEditable else { NSSound.beep(); return }
        window?.makeFirstResponder(composer)
        composer.scrollRangeToVisible(composer.selectedRange())
    }

    func read() { window?.makeFirstResponder(self) }

    func setDraft(_ draft: String) {
        composer.setDraft(draft)
        updateFocus(composing)
    }

    func configure(title: String, state: String, canSend: Bool, sending: Bool, notice: String?, project: SessionProjectTag? = nil) {
        heading.setSessionLabel(title, project: project)
        heading.toolTip = title
        switch notice {
        case "Sending…": status.stringValue = "正在发送…"
        case "Queued": status.stringValue = "已排队"
        case .some: status.stringValue = "发送未确认，请先查看原对话"
        case nil: status.stringValue = state
        }
        status.toolTip = status.stringValue
        status.textColor = notice == nil ? SparkTheme.colors.secondaryAccent : heading.textColor
        send.isEnabled = canSend && !sending
        if !canSend && composing { read() }
        if composer.isEditable != canSend { composer.isEditable = canSend }
        prompt.stringValue = canSend ? replyPrompt : "当前对话无法回复"
        needsLayout = true
    }

    func present(_ key: SessionID, row: SessionPlugin.Session, in panel: NSPanel, bindings: SessionBindings,
                 keys: [SessionID?], draft: String, preview: [SessionPlugin.Message]) {
        guard let content = panel.contentView else { return }
        if !visible {
            selection = (panel.firstResponder as? NSTextView)?.selectedRange()
            frame = content.bounds
            content.addSubview(self, positioned: .above, relativeTo: nil)
        }
        panel.makeFirstResponder(self)
        self.key = key
        scroll.reset()
        sideIndices = keys.indices.filter { keys[$0] != nil }
        let movement = bindings.label("move.down") + "↓  " + bindings.label("move.up") + "↑"
        let numbers = sideIndices.map { bindings.label("focus\($0 + 1)") }.joined(separator: " ")
        let switchHint = sideIndices.count > 1 ? "    " + movement + " 切换" : ""
        let direct = sideIndices.count > 1 ? "    " + numbers : ""
        readingHint = "H 上一页   J/K 滚动   L 返回    " + bindings.label("reply") + " 回复    " +
            bindings.label("expand") + " / " + bindings.label("back") + " 返回" + switchHint + direct
        writingHint = "⇧↵ 换行    " + bindings.label("back") + " 阅读    " + bindings.label("expand") + " 返回" + switchHint
        send.title = "发送 " + bindings.label("send")
        replyPrompt = "按 " + bindings.label("reply") + " 回复当前对话"
        setDraft(draft)
        needsLayout = true
        layoutSubtreeIfNeeded()
        if row.state == "Queued" {
            scroll.render([.init(role: "user", text: row.title)])
        } else if !preview.isEmpty {
            scroll.render(preview)
        } else {
            scroll.render([.init(role: "assistant", text: row.reply ?? "正在读取对话…")])
        }
    }

    func refresh(_ row: SessionPlugin.Session, from provider: SessionPlugin) {
        guard let key else { return }
        guard row.state != "Queued" else { return }
        let token = UUID()
        request = token
        Task { @MainActor [weak self] in
            let messages = await Task.detached { try? provider.history(id: key.id) }.value
            guard let self, self.request == token, self.key == key else { return }
            if let messages, !messages.isEmpty {
                self.scroll.render(messages)
            } else if self.scroll.rows.count <= 1 {
                self.scroll.render([.init(role: "assistant", text: row.reply ?? "暂时没有可显示的消息")])
            }
        }
    }

    func dismiss(returningTo responder: NSResponder?) {
        guard visible else { return }
        let panel = window
        panel?.makeFirstResponder(self)
        setDraft("")
        request = nil
        key = nil
        scroll.reset()
        removeFromSuperview()
        if let responder {
            panel?.makeFirstResponder(responder)
            if let selection, let editor = panel?.firstResponder as? NSTextView,
               NSMaxRange(selection) <= (editor.string as NSString).length {
                editor.setSelectedRange(selection)
            }
        }
        selection = nil
    }

    func navigate(_ event: NSEvent) -> Bool {
        if scroll.handleJump(event) { return true }
        let flags = event.modifierFlags.intersection([.shift, .command, .option, .control])
        let key = event.charactersIgnoringModifiers?.lowercased() ?? ""
        let y = scroll.contentView.bounds.minY, page = scroll.contentSize.height
        if flags.isEmpty {
            if key == "l" {
                if !event.isARepeat { perform?(.back) }
            } else if key == "h" { scroll.scrollTo(y - page * 0.9) }
            else if key == "j" || event.keyCode == 125 { scroll.scrollTo(y + 52) }
            else if key == "k" || event.keyCode == 126 { scroll.scrollTo(y - 52) }
            else if event.keyCode == 121 { scroll.scrollTo(y + page * 0.9) }
            else if event.keyCode == 116 { scroll.scrollTo(y - page * 0.9) }
            else { return false }
        } else { return false }
        return true
    }
}

// The keyboard reader and the passive preview share text layout and scroll following.
final class SessionTranscript: NSScrollView {
    private let text = NSTextView()
    private(set) var rows: [SessionPlugin.Message] = []
    private let passive: Bool
    private var lastG: TimeInterval?
    private var awaitingTop = false

    init(passive: Bool = false) {
        self.passive = passive
        super.init(frame: .zero)
        text.isEditable = false
        text.isSelectable = !passive
        text.isVerticallyResizable = true
        text.isHorizontallyResizable = false
        text.autoresizingMask = [.width]
        text.textContainer?.widthTracksTextView = true
        text.textContainerInset = NSSize(width: passive ? 15 : 22, height: 18)
        applyTheme()
        documentView = text
        hasVerticalScroller = true
        drawsBackground = false
        wantsLayer = true
        layer?.cornerRadius = 12
        autohidesScrollers = true
    }
    required init?(coder: NSCoder) { fatalError() }

    func applyTheme() {
        text.backgroundColor = SparkTheme.colors.surface
        if !rows.isEmpty { render(rows, force: true) }
    }

    override func setFrameSize(_ newSize: NSSize) {
        let follow = rows.isEmpty || bottom - contentView.bounds.minY < 18
        super.setFrameSize(newSize)
        guard newSize.width > 0 else { return }
        text.frame.size.width = contentSize.width
        if !rows.isEmpty {
            text.sizeToFit()
            if awaitingTop { jumpToStart() }
            else if follow { scrollTo(bottom) }
        }
    }

    func reset() {
        lastG = nil
        awaitingTop = false
        rows = []
        text.string = ""
    }

    var bottom: CGFloat { max(0, text.frame.height - contentSize.height) }

    func render(_ messages: [SessionPlugin.Message], force: Bool = false) {
        guard force || messages != rows else { return }
        let old = contentView.bounds.minY
        let follow = rows.isEmpty || bottom - old < 18
        rows = messages
        let output = NSMutableAttributedString()
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = 4
        for (index, message) in messages.enumerated() {
            let user = message.role == "user"
            let accent = user ? SparkTheme.colors.secondaryAccent : SparkTheme.colors.accent
            let name = user ? "你" : "AI"
            output.append(NSAttributedString(string: (index == 0 ? "" : "\n\n") + name + "\n",
                attributes: [.font: NSFont.systemFont(ofSize: 14, weight: .semibold), .foregroundColor: accent]))
            output.append(NSAttributedString(string: message.text,
                attributes: [.font: NSFont.systemFont(ofSize: passive ? 15 : 17), .paragraphStyle: paragraph,
                             .foregroundColor: SparkTheme.colors.text]))
        }
        text.textStorage?.setAttributedString(output)
        if let container = text.textContainer { text.layoutManager?.ensureLayout(for: container) }
        text.sizeToFit()
        if awaitingTop { jumpToStart() }
        else { scrollTo(follow ? bottom : old) }
    }

    // A fast gg can arrive before the history request has returned.
    private func jumpToStart() {
        scrollTo(0)
        awaitingTop = rows.isEmpty || bottom == 0
    }

    func handleJump(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection([.shift, .command, .option, .control])
        let key = event.charactersIgnoringModifiers?.lowercased()
        let first = lastG
        lastG = nil
        if key == "g", flags.isEmpty {
            if let first, event.timestamp - first < 0.7 { jumpToStart() }
            else { lastG = event.timestamp }
        } else if key == "g", flags == .shift {
            scrollTo(bottom)
        } else if flags == .control, key == "d" || key == "u" {
            scrollTo(contentView.bounds.minY + (key == "d" ? 0.5 : -0.5) * contentSize.height)
        } else if flags.isEmpty, event.keyCode == 49 {
            scrollTo(contentView.bounds.minY + 0.9 * contentSize.height)
        } else { return false }
        return true
    }

    func scrollTo(_ y: CGFloat) {
        awaitingTop = false
        contentView.scroll(to: NSPoint(x: 0, y: min(bottom, max(0, y))))
        reflectScrolledClipView(contentView)
    }

}
