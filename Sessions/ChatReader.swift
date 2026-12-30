import AppKit

private struct ChatRow: Decodable {
    let id: String
    let title: String
    let subtitle: String
    let url: URL?
}

private struct ChatResult: Decodable {
    var chats: [ChatRow] = []
    var messages: [String] = []
    var notice: String?
    var setup = false
    var sent: Bool?
    var sides: [String]?
    var replyHint: String?
    var instance: String?
    var hidden: Bool?
}

private struct LastChatPreview {
    let provider: String
    let instance: String
    let row: ChatRow
    let content: ChatResult
    let time = Date()

    var label: String {
        "上次预览 " + DateFormatter.localizedString(from: time, dateStyle: .none, timeStyle: .short)
    }
}

// Serialize requests that may select a conversation in an external application.
private actor ChatRequests {
    func read(_ plugin: SessionPlugin, operation: String, id: String?, message: String? = nil, instance: String? = nil) -> ChatResult {
        guard !Task.isCancelled else { return ChatResult() }
        do {
            let data = try plugin.invoke(operation, ids: [id, instance].compactMap { $0 }, message: message)
            return try JSONDecoder().decode(ChatResult.self, from: data)
        } catch {
            if message != nil { return ChatResult(notice: "未确认发送结果，请先检查微信，勿重复发送。") }
            return ChatResult(notice: "Could not read conversations. Reopen the command to retry.")
        }
    }
}

private final class ChatComposer: NSView {
    let input = NSTextView()
    let hint = NSTextField(labelWithString: "⌘↩ 发送    ↩ 换行    Esc 取消")
    let id: String
    var submitting = false

    init(frame: NSRect, row: ChatRow) {
        id = row.id
        super.init(frame: frame)
        let title = NSTextField(labelWithString: "回复  " + row.title)
        title.font = .systemFont(ofSize: 18, weight: .semibold)
        title.textColor = SparkTheme.colors.accent
        title.frame = NSRect(x: 4, y: frame.height - 36, width: frame.width - 8, height: 28)
        addSubview(title)
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 46, width: frame.width, height: frame.height - 92))
        scroll.hasVerticalScroller = true
        input.frame = scroll.contentView.bounds
        input.isRichText = false
        input.isAutomaticQuoteSubstitutionEnabled = false
        input.isAutomaticDashSubstitutionEnabled = false
        input.isAutomaticTextReplacementEnabled = false
        input.isAutomaticSpellingCorrectionEnabled = false
        input.allowsUndo = true
        input.font = .systemFont(ofSize: 17)
        input.backgroundColor = SparkTheme.colors.inset
        input.textColor = SparkTheme.colors.text
        input.insertionPointColor = input.textColor
        input.textContainerInset = NSSize(width: 10, height: 10)
        input.isVerticallyResizable = true
        input.textContainer?.widthTracksTextView = true
        scroll.documentView = input
        addSubview(scroll)
        hint.frame = NSRect(x: 4, y: 4, width: frame.width - 8, height: 30)
        hint.textColor = SparkTheme.colors.muted
        addSubview(hint)
    }

    required init?(coder: NSCoder) { nil }
}

// Keep separators out of the message text and clipboard.
private final class MessageRule: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func draw(_ dirtyRect: NSRect) {
        SparkTheme.colors.border.setFill()
        bounds.fill()
    }
}

private final class ChatActions: NSView {
    let hint = NSTextField(labelWithString: "")
    let reply = NSButton(title: "回复  ↵", target: nil, action: nil)

    init(frame: NSRect, target: AnyObject, action: Selector) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = SparkTheme.colors.surface.cgColor
        hint.frame = NSRect(x: 8, y: 11, width: frame.width - 106, height: 18)
        hint.font = .systemFont(ofSize: 11.5)
        hint.textColor = SparkTheme.colors.muted
        addSubview(hint)
        reply.frame = NSRect(x: frame.width - 101, y: 4, width: 96, height: 32)
        reply.bezelStyle = .rounded
        reply.contentTintColor = SparkTheme.colors.accent
        reply.target = target
        reply.action = action
        reply.toolTip = "回车或 ⌘R 写回复，⌘回车发送"
        addSubview(reply)
    }

    required init?(coder: NSCoder) { nil }
}

final class ChatReader {
    private weak var app: AppDelegate?
    private let requests = ChatRequests()
    private var plugin: SessionPlugin?
    private var loaded: ChatResult?
    private var query = ""
    private var rows: [ChatRow] = []
    private var messages: [String] = []
    private var ranges: [NSRange] = []
    private var anchor = 0
    private var cursor = 0
    private var renderedID: String?
    private var loading: Task<Void, Never>?
    private var reading: Task<Void, Never>?
    private var visit = UUID()
    private var awaitingFocus = false
    private var rendering = false
    private var origin: NSPoint?
    private var composer: ChatComposer?
    private var actions: ChatActions?
    private var lastPreview: LastChatPreview?
    private var expiry: Task<Void, Never>?

    // Keep only the last explicitly previewed chat in RAM for this app launch.
    private func remember(_ result: ChatResult, row: ChatRow, plugin: SessionPlugin) {
        guard plugin.supports("hiddenPreview"), let instance = result.instance,
              instance == loaded?.instance, !result.messages.isEmpty, result.hidden != true else { return }
        lastPreview = LastChatPreview(provider: plugin.key, instance: instance, row: row, content: result)
        expiry?.cancel()
        expiry = Task { @MainActor [weak self] in
            do { try await Task.sleep(nanoseconds: 900_000_000_000) } catch { return }
            self?.lastPreview = nil
        }
    }

    private func savedPreview(_ plugin: SessionPlugin, _ result: ChatResult) -> LastChatPreview? {
        guard let saved = lastPreview, plugin.supports("hiddenPreview"), plugin.key == saved.provider else { return nil }
        guard saved.instance == result.instance, Date().timeIntervalSince(saved.time) < 900 else {
            lastPreview = nil
            return nil
        }
        return saved
    }
    private var rules: [MessageRule] = []
    private var pendingReply = false
    private var isSnapshot = false
    private var temporaryOperation = false
    private var replyHint: String?
    private var savedDraft: (provider: String, id: String, text: String)?
    private var footer: String { replyHint ?? "Tab 选消息   ⌘O 打开微信" }
    private var originalPreviewFrame: NSRect?

    private func removeRules() {
        rules.forEach { $0.removeFromSuperview() }
        rules.removeAll()
    }

    private func clearPreviewTools() {
        removeRules()
        if actions != nil, let view = app?.previewView {
            view.string = ""
            view.typingAttributes = [.font: NSFont.monospacedSystemFont(ofSize: 13, weight: .regular),
                                     .foregroundColor: SparkTheme.colors.text,
                                     .paragraphStyle: NSParagraphStyle.default]
        }
        actions?.removeFromSuperview()
        actions = nil
        if let frame = originalPreviewFrame { app?.previewScroll.frame = frame }
        originalPreviewFrame = nil
    }

    private func showActions(_ hint: String, ready: Bool = false) {
        guard let app, plugin?.supports("textReply") == true else { return }
        if actions == nil {
            let frame = app.previewScroll.frame
            originalPreviewFrame = frame
            let (bar, body) = frame.divided(atDistance: 40, from: .minYEdge)
            let tools = ChatActions(frame: bar, target: self, action: #selector(beginReply))
            app.previewScroll.frame = body
            app.panel.contentView?.addSubview(tools)
            actions = tools
        }
        actions?.hint.stringValue = hint
        actions?.hint.toolTip = hint
        actions?.reply.title = "回复  ↵"
        actions?.reply.isEnabled = ready && composer == nil
    }

    private func drawRules(in view: NSTextView) {
        removeRules()
        guard let layout = view.layoutManager, let container = view.textContainer else { return }
        layout.ensureLayout(for: container)
        let origin = view.textContainerOrigin
        for range in ranges.dropLast() {
            // Center one line in the empty paragraph between messages, even after wrapping.
            let gap = NSRange(location: NSMaxRange(range) + 1, length: 1)
            let glyphs = layout.glyphRange(forCharacterRange: gap, actualCharacterRange: nil)
            guard glyphs.length > 0 else { continue }
            let line = layout.lineFragmentRect(forGlyphAt: glyphs.location, effectiveRange: nil)
            let rule = MessageRule(frame: NSRect(x: 14, y: floor(origin.y + line.midY),
                                                width: max(0, view.bounds.width - 28), height: 1))
            view.addSubview(rule)
            rules.append(rule)
        }
    }

    init(_ app: AppDelegate) { self.app = app }

    func reset(clearInput: Bool = true) {
        guard let pluginAliases = plugin?.manifest.aliases else { return }
        visit = UUID()
        reading?.cancel()
        reading = nil
        loading?.cancel()
        loading = nil
        closeComposer(focus: false)
        clearPreviewTools()
        pendingReply = false
        plugin = nil
        loaded = nil
        isSnapshot = false
        rows = []
        messages = []
        ranges = []
        renderedID = nil
        awaitingFocus = false
        if let app {
            app.previewView.string = ""
            if clearInput, app.field.stringValue.split(separator: " ").first.map({ pluginAliases.contains($0.lowercased()) }) == true { app.field.stringValue = "" }
            if let origin { app.panel.setFrameOrigin(origin) }
        }
        origin = nil
    }

    func route(_ input: String) -> Bool {
        guard let app else { return false }
        let words = input.split(separator: " ", maxSplits: 1)
        guard let alias = words.first?.lowercased(), alias.count <= 3,
              let provider = app.plugins.first(where: {
                  $0.manifest.command == "messages" && $0.manifest.aliases?.contains(alias) == true && $0.enabled
              }) else {
            reset()
            return false
        }
        pendingReply = false
        query = words.count > 1 ? String(words[1]).trimmingCharacters(in: .whitespaces) : ""
        if plugin?.key != provider.key {
            reset()
            plugin = provider
            origin = app.panel.frame.origin
            loading = Task { @MainActor [weak self] in
                guard let self else { return }
                let result = await requests.read(provider, operation: "contacts", id: nil)
                guard !Task.isCancelled, plugin?.key == provider.key, provider.enabled else { return }
                var resolved = result
                if let saved = savedPreview(provider, result), result.hidden == true {
                    resolved.chats = [ChatRow(id: saved.row.id, title: saved.row.title,
                       subtitle: saved.label + " · 微信已隐藏 · 非实时", url: nil)]
                    resolved.notice = "微信已隐藏，只能搜索上次预览 · ⌘O 打开微信"
                }
                loaded = resolved
                render()
            }
        }
        render()
        return true
    }

    private func render() {
        guard let app, let plugin else { return }
        rendering = true
        clearPreviewTools()
        reading?.cancel()
        renderedID = nil
        awaitingFocus = false
        messages = []
        ranges = []
        if query == "/logout", plugin.supports("logout") {
            rows = []
            app.items = [Item(title: "Sign out of " + plugin.manifest.name, subtitle: "Return · Remove local sign-in", action: { ChatReader.launch(plugin, "logout") })]
            app.reload()
            rendering = false
            return
        }
        let terms = query.split(whereSeparator: { $0.isWhitespace })
        rows = (loaded?.chats ?? []).filter { row in
            terms.allSatisfy { row.title.localizedCaseInsensitiveContains(String($0)) }
        }
        app.items = rows.map { row in
            return Item(title: row.title, subtitle: row.subtitle, preview: row.subtitle.isEmpty ? "Loading…" : row.subtitle,
                        opensApp: row.url != nil) { [weak self] in self?.open(row, plugin: plugin) }
        }
        if app.items.isEmpty {
            let setup = loaded?.setup == true
            let title = loaded == nil ? "Loading…" : loaded?.notice ?? "No matching conversations"
            let subtitle = loaded?.hidden == true ? "⇧⌘R 短暂显示并刷新，完成后自动隐藏 · ⌘O 打开微信" : plugin.manifest.name
            app.items = [Item(title: title, subtitle: setup ? "Return · Open \(plugin.manifest.name) setup" : subtitle,
                              opensApp: setup) {
                if setup { ChatReader.launch(plugin, "setup") }
            }]
        }
        app.reload()
        rendering = false
        if rows.isEmpty, loaded != nil { pendingReply = false }
        if !rows.isEmpty {
            let bounds = app.panel.screen?.visibleFrame ?? NSScreen.main?.visibleFrame
            if let bounds, app.panel.frame.maxX > bounds.maxX {
                app.panel.setFrameOrigin(NSPoint(x: max(bounds.minX, bounds.maxX - app.panel.frame.width), y: app.panel.frame.minY))
            }
            changed()
        }
    }

    private static func launch(_ plugin: SessionPlugin, _ operation: String) {
        guard plugin.enabled else { return }
        let task = Process()
        task.executableURL = plugin.folder.appendingPathComponent("run")
        task.arguments = [operation]
        task.standardOutput = FileHandle.nullDevice
        task.standardError = FileHandle.nullDevice
        try? task.run()
    }

    private func open(_ row: ChatRow, plugin: SessionPlugin) {
        guard plugin.enabled else { return }
        reading?.cancel()
        if let url = row.url { NSWorkspace.shared.open(url) }
    }

    func changed(explicit: Bool = false) {
        guard !rendering, let app, let plugin, rows.indices.contains(app.table.selectedRow) else { return }
        let row = rows[app.table.selectedRow]
        guard explicit || renderedID != row.id else { return }
        if renderedID != nil && renderedID != row.id {
            pendingReply = false
            awaitingFocus = false
        }
        renderedID = row.id
        removeRules()
        replyHint = nil
        if plugin.supports("textReply") {
            app.previewView.string = ""
            app.previewView.typingAttributes = [.font: NSFont.monospacedSystemFont(ofSize: 13, weight: .regular),
                .foregroundColor: SparkTheme.colors.muted, .paragraphStyle: NSParagraphStyle.default]
        }
        showActions(pendingReply ? "正在准备回复…" : "正在读取聊天…")
        reading?.cancel()
        messages = []
        ranges = []
        app.previewView.string = row.subtitle + "\n\nLoading…"
        reading = Task { @MainActor [weak self] in
            guard let self else { return }
            if !explicit && !pendingReply { try? await Task.sleep(nanoseconds: 300_000_000) }
            guard !Task.isCancelled else { return }
            var result = await requests.read(plugin, operation: "messages", id: row.id)
            guard !Task.isCancelled, renderedID == row.id, plugin.enabled, app.panel.isVisible else { return }
            if let saved = savedPreview(plugin, result), result.hidden == true, saved.row.id == row.id {
                result = saved.content
                result.hidden = true
                result.replyHint = saved.label + " · ⇧⌘R 刷新"
            } else {
                remember(result, row: row, plugin: plugin)
            }
            isSnapshot = result.hidden == true
            messages = Array(result.messages.suffix(10))
            replyHint = result.replyHint
            if messages.isEmpty {
                app.previewView.string = result.notice ?? "No messages"
                awaitingFocus = false
                pendingReply = false
                showActions("⌘O 打开微信聊天")
                return
            }
            var text = plugin.supports("textReply") ? "" : "Tab 选消息   ⇧↑↓ 多选   ⌘C 复制\n\n"
            ranges = messages.map { message in
                let range = NSRange(location: text.utf16.count, length: message.utf16.count)
                text += message + "\n\n"
                return range
            }
            app.previewView.string = text
            if plugin.supports("textReply") {
                var sides = result.sides ?? []
                if sides.count != messages.count { sides = Array(repeating: "unknown", count: messages.count) }
                let view = app.previewView!
                let font = NSFont.monospacedSystemFont(ofSize: 13, weight: .regular)
                for (range, side) in zip(ranges, sides) {
                    let style = NSMutableParagraphStyle()
                    style.alignment = side == "me" ? .right : (side == "other" ? .left : .center)
                    if side == "me" { style.headIndent = 38; style.firstLineHeadIndent = 38 }
                    if side == "other" { style.tailIndent = -38 }
                    let color: NSColor = side == "me" ? SparkTheme.colors.secondaryAccent
                        : side == "other" ? SparkTheme.colors.text : SparkTheme.colors.muted
                    view.textStorage?.addAttributes([.paragraphStyle: style, .foregroundColor: color, .font: font], range: range)
                }
            }
            drawRules(in: app.previewView)
            if let last = ranges.last {
                app.previewView.scrollRangeToVisible(NSRange(location: NSMaxRange(last), length: 0))
            }
            showActions(footer, ready: true)
            if pendingReply { beginReply() }
            else if awaitingFocus { focusMessages() }
        }
    }

    private func focusMessages() {
        guard let app, !messages.isEmpty else { return }
        awaitingFocus = false
        app.panel.makeFirstResponder(app.previewView)
        anchor = messages.count - 1
        cursor = anchor
        selectRange()
        app.refreshFocusHint()
    }

    private func selectRange() {
        guard let app, ranges.indices.contains(cursor), ranges.indices.contains(anchor) else { return }
        let selection = NSUnionRange(ranges[anchor], ranges[cursor])
        app.previewView.setSelectedRange(selection)
        app.previewView.scrollRangeToVisible(ranges[cursor])
    }

    @objc private func beginReply() {
        guard let app, plugin?.supports("textReply") == true, composer == nil else { return }
        awaitingFocus = false
        if loaded == nil { pendingReply = true; return }
        guard rows.indices.contains(app.table.selectedRow) else { return }
        let row = rows[app.table.selectedRow]
        guard row.id == renderedID, !messages.isEmpty else {
            pendingReply = true
            changed(explicit: true)
            return
        }
        pendingReply = false
        let box = ChatComposer(frame: app.listScroll.frame, row: row)
        if let draft = savedDraft, draft.provider == plugin?.key, draft.id == box.id {
            box.input.string = draft.text
            box.input.setSelectedRange(NSRange(location: draft.text.utf16.count, length: 0))
            savedDraft = nil
        }
        if isSnapshot {
            box.hint.stringValue = "⌘↩ 短暂显示微信，发送后自动隐藏 · ↩ 换行 · Esc 取消"
        } else if let replyHint { box.hint.stringValue = replyHint + "  ⌘↩ 发送    Esc 取消" }
        composer = box
        showActions("⌘O 打开微信聊天")
        app.listScroll.isHidden = true
        app.field.isEnabled = false
        app.panel.contentView?.addSubview(box)
        app.panel.makeFirstResponder(box.input)
    }

    private func closeComposer(focus: Bool) {
        guard let box = composer, let app else { return }
        composer = nil
        if focus { showActions(footer, ready: true) }
        app.field.isEnabled = true
        app.listScroll.isHidden = false
        if focus { app.panel.makeFirstResponder(app.field) }
        box.removeFromSuperview()
        app.refreshFocusHint()
    }

    private func submit(_ box: ChatComposer) {
        guard !box.submitting, let app, let plugin, plugin.enabled, plugin.supports("textReply"),
              renderedID == box.id, rows.indices.contains(app.table.selectedRow),
              rows[app.table.selectedRow].id == box.id, app.panel.firstResponder === box.input else { return }
        if isSnapshot && (lastPreview?.row.id != box.id || loaded?.instance != lastPreview?.instance) {
            box.hint.stringValue = "预览已过期，未发送。按 ⌘O 查看微信。"
            return
        }
        let message = box.input.string
        guard !message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, message.utf16.count <= 2000 else {
            box.hint.stringValue = "请输入 1–2000 字，再按 ⌘↩ 发送。"
            return
        }
        box.submitting = true
        box.input.isEditable = false
        box.hint.stringValue = "正在发送…"
        Task { @MainActor [weak self] in
            guard let self, composer === box else { return }
            let response: ChatResult
            if isSnapshot, let instance = loaded?.instance {
                response = await reveal(plugin, operation: "replyHidden", id: box.id, message: message, instance: instance)
                if response.sent == true, let saved = lastPreview, saved.row.id == box.id {
                    var updated = response
                    var sides = Array(repeating: "unknown", count: response.messages.count)
                    if let old = saved.content.sides, old.count == saved.content.messages.count, !sides.isEmpty,
                       Array(response.messages.dropLast()) == Array(saved.content.messages.suffix(sides.count - 1)) {
                        sides = Array(old.suffix(sides.count - 1)) + ["me"]
                    } else if !sides.isEmpty { sides[sides.count - 1] = "me" }
                    updated.sides = sides
                    remember(updated, row: saved.row, plugin: plugin)
                }
            } else {
                response = await requests.read(plugin, operation: "reply", id: box.id, message: message)
            }
            guard composer === box else { return }
            if response.sent == true {
                closeComposer(focus: true)
                changed(explicit: true)
            } else {
                box.hint.stringValue = (response.notice ?? "请检查微信。") + "  Esc 返回"
                if response.sent == false {
                    box.submitting = false
                    box.input.isEditable = true
                    app.panel.makeFirstResponder(box.input)
                }
            }
        }
    }

    @MainActor
    private func reveal(_ plugin: SessionPlugin, operation: String, id: String?, message: String? = nil, instance: String) async -> ChatResult {
        guard let app, !temporaryOperation, plugin.enabled else { return ChatResult(notice: "操作已取消。", sent: false) }
        let currentVisit = visit
        temporaryOperation = true
        // Keep the composer intact while the user-requested action activates the client.
        let delegate = app.panel.delegate
        app.panel.delegate = nil
        app.panel.orderOut(nil)
        app.panel.delegate = delegate
        let response = await requests.read(plugin, operation: operation, id: id, message: message, instance: instance)
        temporaryOperation = false
        if currentVisit == visit, self.plugin?.key == plugin.key && !app.panel.isVisible {
            NSApp.activate(ignoringOtherApps: true)
            app.panel.makeKeyAndOrderFront(nil)
            app.panel.makeFirstResponder(composer?.input ?? app.field)
        }
        return response
    }

    private func refreshHidden() {
        guard let plugin, plugin.supports("hiddenPreview"), loaded?.hidden == true, let instance = loaded?.instance,
              !temporaryOperation, composer == nil else { return }
        reading?.cancel()
        pendingReply = false
        let currentVisit = visit
        Task { @MainActor [weak self] in
            guard let self, self.visit == currentVisit, self.plugin?.key == plugin.key else { return }
            var result = await reveal(plugin, operation: "refreshHidden", id: nil, instance: instance)
            guard visit == currentVisit, self.plugin?.key == plugin.key, plugin.enabled else { return }
            if let row = result.chats.first, !result.messages.isEmpty {
                remember(result, row: row, plugin: plugin)
                let label = lastPreview?.label ?? "上次预览"
                result.chats = [ChatRow(id: row.id, title: row.title, subtitle: label + " · 微信已隐藏 · 非实时", url: nil)]
            }
            result.hidden = true
            result.instance = instance
            loaded = result
            render()
        }
    }

    private func jumpToChat() {
        guard let app, let plugin, plugin.enabled, plugin.supports("openChat"),
              composer?.submitting != true else { return }
        if loaded?.hidden == true && rows.isEmpty {
            app.hidePanel(restoreFocus: false)
            Task { [requests] in _ = await requests.read(plugin, operation: "open", id: nil) }
            return
        }
        guard rows.indices.contains(app.table.selectedRow) else { return }
        let row = rows[app.table.selectedRow]
        guard renderedID == row.id else { return }
        if let box = composer, box.id == row.id, !box.input.string.isEmpty {
            savedDraft = (plugin.key, box.id, box.input.string)
        }
        app.hidePanel(restoreFocus: false)
        Task { @MainActor [requests] in
            let result = await requests.read(plugin, operation: "open", id: row.id)
            if let notice = result.notice {
                let alert = NSAlert()
                alert.messageText = "无法打开所选聊天"
                alert.informativeText = notice
                alert.runModal()
            }
        }
    }

    func handle(_ event: NSEvent) -> Bool {
        guard let app, plugin != nil, app.panel.isKeyWindow, event.window === app.panel, !app.board.visible,
              (app.panel.firstResponder as? NSTextView)?.hasMarkedText() != true else { return false }
        app.cancelCommandTap()
        let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
        if temporaryOperation { return true }
        if loaded?.hidden == true, composer == nil, plugin?.supports("hiddenPreview") == true,
           (flags == [.shift, .command] && event.charactersIgnoringModifiers?.lowercased() == "r" ||
            flags.isEmpty && rows.isEmpty && query.isEmpty && (event.keyCode == 36 || event.keyCode == 76)) {
            if !event.isARepeat { refreshHidden() }
            return true
        }
        if flags == .command, event.charactersIgnoringModifiers?.lowercased() == "o", plugin?.supports("openChat") == true {
            if !event.isARepeat { jumpToChat() }
            return true
        }
        if let box = composer {
            if event.keyCode == 53 { closeComposer(focus: true); return true }
            if event.keyCode == 48 { return true }
            if flags == .command && (event.keyCode == 36 || event.keyCode == 76) {
                if !event.isARepeat { submit(box) }
                return true
            }
            return false
        }
        if flags == .command && event.charactersIgnoringModifiers?.lowercased() == "r" && plugin?.supports("textReply") == true {
            if !event.isARepeat { beginReply() }
            return true
        }
        if event.keyCode == 36 || event.keyCode == 76 {
            if plugin?.supports("textReply") == true {
                if !event.isARepeat && flags.isEmpty { beginReply() }
                return true
            }
            guard loaded != nil else { return true }
            app.activateSelected()
            return true
        }
        if event.keyCode == 48 || event.keyCode == 53 { pendingReply = false }
        let focused = app.panel.firstResponder === app.previewView
        if focused && (event.keyCode == 48 || event.keyCode == 53) {
            app.panel.makeFirstResponder(app.field)
            app.refreshFocusHint()
            return true
        }
        if !focused && event.keyCode == 48 && !rows.isEmpty {
            if messages.isEmpty { awaitingFocus = true; changed(explicit: true) }
            else { focusMessages() }
            return true
        }
        guard focused, !messages.isEmpty else { return false }
        if event.keyCode == 125 || event.keyCode == 126 {
            cursor = min(max(0, cursor + (event.keyCode == 125 ? 1 : -1)), messages.count - 1)
            if !event.modifierFlags.contains(.shift) { anchor = cursor }
            selectRange()
            return true
        }
        if event.modifierFlags.contains(.command), event.charactersIgnoringModifiers?.lowercased() == "c" {
            let span = min(anchor,cursor)...max(anchor,cursor)
            app.copyToClipboard(messages[span].joined(separator: "\n"))
            return true
        }
        return false
    }
}
