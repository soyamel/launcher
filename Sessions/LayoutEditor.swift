import AppKit

final class LayoutEditor: NSView, NSTextFieldDelegate {
    private weak var host: AppDelegate?
    private let url: URL
    private var file = LayoutFile(data: nil)
    private var templates = [LayoutTemplate]()
    private var index: Int? { picker.indexOfSelectedItem > 0 ? picker.indexOfSelectedItem - 1 : nil }
    private var draft: LayoutTemplate? {
        guard var layout = candidate else { return nil }
        layout.name = name.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        return layout
    }
    private var candidate: LayoutTemplate?
    private var dirty: Bool { draft != index.map { templates[$0] } }
    private var request: Task<Void, Never>?
    private let picker = NSPopUpButton()
    private let name = NSTextField()
    private let prompt = NSTextField()
    private let generate = NSButton()
    private let preview = LayoutPreview()
    private let status = NSTextField(wrappingLabelWithString: "")
    private let reset = NSButton()
    private let trial = NSButton()
    private let save = NSButton()
    private let json = NSButton()
    private let scroll = NSScrollView()
    private let raw = NSTextView()
    private let heading = NSTextField(labelWithString: "全部布局 · layouts.json")
    private var editingJSON: Bool { !scroll.isHidden }

    init(host: AppDelegate, url: URL) {
        self.host = host
        self.url = url
        super.init(frame: NSRect(x: 0, y: 0, width: 440, height: 380))
        func add(_ control: NSView, _ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) {
            control.frame = NSRect(x: x, y: y, width: w, height: h)
            addSubview(control)
        }
        func button(_ control: NSButton, _ title: String, _ action: Selector, _ x: CGFloat, _ y: CGFloat, _ w: CGFloat) {
            control.bezelStyle = .rounded
            control.title = title
            control.target = self
            control.action = action
            add(control, x, y, w, 32)
        }
        picker.target = self
        picker.action = #selector(selectLayout)
        picker.setAccessibilityLabel("选择布局")
        add(picker, 8, 332, 145, 32)
        name.placeholderString = "名称（可选）"
        name.setAccessibilityLabel("布局名称")
        name.delegate = self
        add(name, 161, 336, 170, 24)
        button(json, "全部 JSON", #selector(showJSON), 337, 332, 95)
        prompt.target = self
        prompt.action = #selector(generateLayout)
        prompt.cell?.sendsActionOnEndEditing = false
        prompt.usesSingleLineMode = true
        name.usesSingleLineMode = true
        prompt.setAccessibilityLabel("布局描述")
        add(prompt, 12, 296, 319, 26)
        button(generate, "AI 生成", #selector(generateLayout), 337, 293, 95)
        generate.toolTip = "生成时会将布局描述、当前草稿、屏幕数量及已安装和运行中的应用名称发送给 Gemini。"
        add(preview, 12, 99, 416, 180)
        status.font = .systemFont(ofSize: 12)
        status.maximumNumberOfLines = 2
        add(status, 12, 51, 416, 36)
        button(reset, "载入示例", #selector(resetLayout), 8, 10, 110)
        button(trial, "试用", #selector(tryLayout), 243, 10, 75)
        trial.toolTip = "立即移动已打开的窗口，不保存配置"
        button(save, "保存布局", #selector(saveLayout), 321, 10, 111)
        heading.font = .systemFont(ofSize: 13, weight: .medium)
        add(heading, 12, 333, 416, 24)
        add(scroll, 12, 99, 416, 230)
        scroll.hasVerticalScroller = true
        raw.frame = scroll.contentView.bounds
        raw.isRichText = false
        raw.allowsUndo = true
        raw.isAutomaticQuoteSubstitutionEnabled = false
        raw.isAutomaticDashSubstitutionEnabled = false
        raw.isAutomaticTextReplacementEnabled = false
        raw.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        raw.textContainerInset = NSSize(width: 4, height: 6)
        raw.autoresizingMask = [.width]
        raw.textContainer?.widthTracksTextView = true
        scroll.documentView = raw
        scroll.isHidden = true
    }

    required init?(coder: NSCoder) { fatalError() }

    func refresh() {
        guard !editingJSON, !dirty, request == nil, prompt.stringValue.isEmpty else { return }
        load(selecting: draft?.name)
    }

    private func load(selecting selected: String? = nil) {
        do {
            file = try LayoutFile.read(url)
            templates = try file.templates()
            picker.removeAllItems()
            picker.addItem(withTitle: "＋ 新建布局")
            for item in templates { picker.menu?.addItem(withTitle: item.name, action: nil, keyEquivalent: "") }
            picker.selectItem(at: selected.flatMap { value in templates.firstIndex { $0.name == value } }.map { $0 + 1 } ?? 0)
            scroll.isHidden = true
            selectLayout()
        } catch {
            presentJSON(file.text)
            message(error.localizedDescription, error: true)
        }
    }

    func focusInput() {
        window?.makeFirstResponder(editingJSON ? raw : prompt)
    }

    private func message(_ text: String, error: Bool = false) {
        status.stringValue = text
        status.toolTip = text
        status.textColor = error ? SparkTheme.colors.status("Failed", unread: false) : SparkTheme.colors.muted
    }

    private func updateControls() {
        let busy = request != nil
        for control in [picker, name, prompt, generate, preview, trial, json] as [NSView] {
            control.isHidden = editingJSON
        }
        heading.isHidden = !editingJSON
        picker.isEnabled = !busy && !dirty
        picker.toolTip = dirty ? "保存或放弃更改后可切换布局" : "选择要修改的布局"
        name.isEnabled = !busy
        prompt.isEnabled = !busy
        generate.title = busy ? "取消" : "AI 生成"
        json.isEnabled = !busy
        reset.isEnabled = !busy
        reset.title = editingJSON ? "返回" : (dirty ? "放弃更改" : (index == nil ? "载入示例" : "重新加载"))
        trial.isEnabled = !busy && candidate != nil
        save.isEnabled = !busy && (editingJSON || dirty)
        save.title = editingJSON ? "保存全部" : (index == nil ? "保存布局" : "更新布局")
        prompt.placeholderString = candidate == nil ? "VS Code 左侧 60%，右上 Chrome，右下终端" : "例如：把右下角换成 iTerm，左边改为 70%"
    }

    private func render() {
        updateControls()
        let apps = host?.layoutApps() ?? []
        preview.show(candidate ?? .example, apps: apps)
        guard let draft else {
            message("示例预览 · 输入描述后按回车生成，或载入示例再调整。")
            return
        }
        let unknown = draft.layout.map(\.app).filter { preview.icons[$0] == nil }
        if !unknown.isEmpty {
            message("本机未匹配到 \(unknown.joined(separator: "、"))。请核对应用名，或在 JSON 中修改。")
        } else if draft.layout.contains(where: { ($0.screen ?? 0) >= NSScreen.screens.count }) {
            message("指定的显示器未连接，执行时会使用鼠标所在的屏幕。")
        } else {
            message(dirty ? "草稿未保存 · 可以继续描述修改要求，或试用后保存。" : "lo \(draft.name) · 输入描述即可修改。试用会移动已打开的窗口。")
        }
    }

    func controlTextDidChange(_ obj: Notification) {
        updateControls()
        if candidate != nil { message(dirty ? "名称已更改，保存后生效。" : "名称未更改。") }
    }

    @objc private func selectLayout() {
        candidate = index.map { templates[$0] }
        name.stringValue = candidate?.name ?? ""
        prompt.stringValue = ""
        render()
    }

    @objc private func resetLayout() {
        if editingJSON {
            scroll.isHidden = true
            if dirty { render() } else { load(selecting: draft?.name) }
        } else if dirty || index != nil {
            load(selecting: index.map { templates[$0].name })
        } else {
            candidate = .example
            if name.stringValue.isEmpty { name.stringValue = LayoutTemplate.example.name }
            render()
        }
        focusInput()
    }

    @objc private func showJSON() {
        do {
            let content = try dirty ? draft.map { try file.merging($0, at: index) } ?? file : file
            presentJSON(content.text)
            message("保存全部会更新布局文件，返回会撤销此页的手动修改。")
        } catch { message(error.localizedDescription, error: true) }
    }

    private func presentJSON(_ content: String) {
        raw.string = content
        raw.setSelectedRange(NSRange(location: 0, length: 0))
        raw.scrollToBeginningOfDocument(nil)
        scroll.isHidden = false
        updateControls()
        focusInput()
    }

    @objc private func saveLayout() {
        do {
            let updated: LayoutFile
            if editingJSON {
                updated = LayoutFile(data: Data(raw.string.utf8))
            } else if let draft {
                updated = try file.merging(draft, at: index)
            } else { return }
            try updated.save(to: url, replacing: file)
            let selected = draft?.name
            load(selecting: selected)
            message(draft.map { "已保存 · 输入 lo \($0.name) 即可使用。" } ?? "布局已保存。")
        } catch { message(error.localizedDescription, error: true) }
    }

    @objc private func tryLayout() {
        guard let draft, let host else { return }
        guard AXIsProcessTrusted() else {
            message("请先在系统设置的「隐私与安全性 → 辅助功能」中允许 Spark 控制窗口。", error: true)
            return
        }
        let skipped = host.applyLayout(draft)
        message(skipped.isEmpty ? "已试用，未写入文件。" : "未能调整 \(skipped.joined(separator: "、"))。请确认窗口已打开且未全屏。")
    }

    @objc private func generateLayout() {
        if let request { request.cancel(); return }
        guard let host else { return }
        let description = prompt.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !description.isEmpty else { message("请先描述要使用的应用和窗口位置。"); focusInput(); return }
        let cfg = host.loadConfig()
        guard !cfg.apiKey.isEmpty, !cfg.model.isEmpty else {
            message("请先在 AI 页填写 API Key 和模型。", error: true)
            return
        }
        let chosen = name.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            let instructions = try LayoutAI.instructions(current: draft, name: chosen,
                                                         screens: NSScreen.screens.count, apps: host.layoutAppContext())
            let req = host.aiRequest(cfg, system: instructions, prompt: description)
            request = Task { [weak self] in
                guard let self else { return }
                defer {
                    request = nil
                    updateControls()
                    if window?.isKeyWindow == true, !isHiddenOrHasHiddenAncestor,
                       self.host?.configTabs?.selectedTabViewItem?.view === self { focusInput() }
                }
                do {
                    let (data, response) = try await URLSession.shared.data(for: req)
                    try Task.checkCancellation()
                    var layout = try LayoutAI.result(data: data, status: (response as? HTTPURLResponse)?.statusCode ?? 0)
                    let apps = self.host?.layoutApps() ?? []
                    var seen = Set<String>()
                    for i in layout.layout.indices {
                        let app = layout.layout[i].app.trimmingCharacters(in: .whitespacesAndNewlines)
                        let resolved = apps.layoutApp(app)?.name ?? app
                        guard seen.insert(resolved.lowercased()).inserted else {
                            throw LayoutError("同一应用只支持一个窗口，请调整 \(resolved) 的位置后重试。")
                        }
                        layout.layout[i].app = resolved
                    }
                    candidate = layout
                    name.stringValue = chosen.isEmpty ? layout.name : chosen
                    prompt.stringValue = ""
                    render()
                } catch {
                    if Task.isCancelled { message("已取消，原布局未变。") }
                    else { message(error.localizedDescription, error: true) }
                }
            }
            updateControls()
            message("正在生成布局…")
        } catch { message(error.localizedDescription, error: true) }
    }
}
