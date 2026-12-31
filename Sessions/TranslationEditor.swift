import AppKit

final class TranslationEditor: NSView, NSTextFieldDelegate, NSTextViewDelegate {
    private weak var host: AppDelegate?
    private let service = NSPopUpButton()
    private let language = NSPopUpButton()
    private let code = NSTextField()
    private let serviceHint = NSTextField(labelWithString: "")
    private let languageHint = NSTextField(labelWithString: "")
    private let endpoint = NSTextField()
    private let model = NSTextField()
    private let key = NSSecureTextField()
    private let instructions = NSTextView()
    private let promptScroll = NSScrollView()
    private let promptLabel = NSTextField(labelWithString: "翻译偏好 · 可指定语气、术语或格式，只影响 tr")
    private let status = NSTextField(wrappingLabelWithString: "")
    private var headings = [NSTextField]()
    private var customFields = [NSView]()
    private let geminiModel = NSTextField()
    private let geminiKey = NSSecureTextField()
    private var geminiFields = [NSView]()
    private let cliPath = NSTextField()
    private let cliModel = NSTextField()
    private var cliFields = [NSView]()
    private var connections = TranslationSettings.Connections()
    private var displayedProvider = TranslationSettings.Provider.google
    private var guide = [NSView]()
    private let example = NSTextField(labelWithString: "")
    private var provider: TranslationSettings.Provider { TranslationSettings.Provider.allCases[service.indexOfSelectedItem] }
    private var selectedCode: String {
        let index = language.indexOfSelectedItem
        return TranslationSettings.languages.indices.contains(index) ? TranslationSettings.languages[index].0 :
            code.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    init(host: AppDelegate) {
        self.host = host
        super.init(frame: NSRect(x: 0, y: 0, width: 440, height: 380))
        func place(_ control: NSView, _ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat) {
            control.frame = NSRect(x: x, y: y, width: width, height: height)
            addSubview(control)
        }
        @discardableResult
        func label(_ title: String, _ x: CGFloat, _ y: CGFloat, _ width: CGFloat) -> NSTextField {
            let field = NSTextField(labelWithString: title)
            field.font = .systemFont(ofSize: 12, weight: .semibold)
            headings.append(field)
            place(field, x, y, width, 18)
            return field
        }
        func input(_ field: NSTextField, _ title: String, _ hint: String, _ x: CGFloat, _ y: CGFloat, _ width: CGFloat) {
            field.placeholderString = hint
            field.setAccessibilityLabel(title)
            field.usesSingleLineMode = true
            field.delegate = self
            place(field, x, y, width, 25)
        }
        label("翻译服务", 14, 337, 90)
        label("目标语言", 14, 278, 90)
        service.addItems(withTitles: TranslationSettings.Provider.allCases.map(\.title))
        language.addItems(withTitles: TranslationSettings.languages.map { $0.1 } + ["其他语言…"])
        for picker in [service, language] {
            picker.target = self
            picker.action = #selector(changed)
        }
        service.setAccessibilityLabel("翻译服务")
        language.setAccessibilityLabel("目标语言")
        place(service, 108, 331, 319, 30)
        place(language, 108, 272, 319, 30)
        input(code, "语言代码", "例如 th", 302, 275, 121)
        place(serviceHint, 14, 312, 414, 18)
        place(languageHint, 14, 253, 414, 18)

        let addressLabel = label("接口地址 · 填写完整的 Chat Completions 请求地址", 14, 222, 412)
        input(endpoint, "接口地址", "https://api.example.com/v1/chat/completions", 14, 193, 409)
        let modelLabel = label("模型 ID · 由服务商提供", 14, 168, 194)
        let keyLabel = label("独立密钥 · 无需认证可留空", 220, 168, 204)
        input(model, "模型 ID", "服务端的模型名称", 14, 139, 194)
        input(key, "独立密钥", "API Key", 220, 139, 203)
        customFields = [addressLabel, endpoint, modelLabel, model, keyLabel, key]

        let geminiModelLabel = label("翻译模型 ID", 14, 222, 194)
        let geminiKeyLabel = label("翻译专用 API Key", 220, 222, 204)
        input(geminiModel, "Gemini 翻译模型", "Gemini 模型 ID", 14, 193, 194)
        input(geminiKey, "Gemini 翻译密钥", "Gemini API Key", 220, 193, 203)
        geminiFields = [geminiModelLabel, geminiModel, geminiKeyLabel, geminiKey]

        let pathLabel = label("可执行文件路径 · 留空自动查找", 14, 222, 410)
        input(cliPath, "翻译命令路径", "", 14, 193, 409)
        let cliLabel = label("翻译模型 ID · 留空使用命令行默认模型", 14, 168, 410)
        input(cliModel, "命令行翻译模型", "可选", 14, 139, 409)
        cliFields = [pathLabel, cliPath, cliLabel, cliModel]

        place(promptLabel, 14, 111, 410, 18)
        place(promptScroll, 14, 53, 409, 54)
        promptScroll.hasVerticalScroller = true
        instructions.frame = promptScroll.contentView.bounds
        instructions.isRichText = false
        instructions.allowsUndo = true
        instructions.font = .systemFont(ofSize: 13)
        instructions.textContainerInset = NSSize(width: 4, height: 5)
        instructions.autoresizingMask = [.width]
        instructions.textContainer?.widthTracksTextView = true
        instructions.setAccessibilityLabel("翻译偏好")
        instructions.delegate = self
        promptScroll.documentView = instructions

        let help = label("如何使用", 14, 204, 400)
        place(example, 14, 169, 410, 22)
        example.font = .monospacedSystemFont(ofSize: 13, weight: .medium)
        let copyHint = NSTextField(labelWithString: "译文出现后按回车复制。需要切换服务时，输入 cfg tr。")
        copyHint.font = .systemFont(ofSize: 12)
        place(copyHint, 14, 137, 414, 18)
        guide = [help, example, copyHint]

        promptLabel.font = .systemFont(ofSize: 12, weight: .semibold)
        headings.append(promptLabel)
        for hint in [serviceHint, languageHint, status] { hint.font = .systemFont(ofSize: 12) }
        place(status, 14, 7, 299, 36)
        let save = NSButton(title: "保存设置", target: self, action: #selector(saveSettings))
        place(save, 320, 11, 108, 32)
    }

    required init?(coder: NSCoder) { fatalError() }

    func applyColors() {
        for label in headings { label.textColor = SparkTheme.colors.text }
        example.textColor = SparkTheme.colors.accent
    }

    func load(_ settings: TranslationSettings) {
        service.selectItem(withTitle: settings.provider.title)
        let languages = TranslationSettings.languages
        let index = languages.firstIndex { $0.0 == settings.target }
        language.selectItem(at: index ?? languages.count)
        code.stringValue = index == nil ? settings.target : ""
        model.stringValue = settings.model
        endpoint.stringValue = settings.endpoint
        key.stringValue = settings.apiKey
        connections = settings.connections ?? .init()
        geminiKey.stringValue = connections.geminiKey
        geminiModel.stringValue = connections.geminiModel
        instructions.string = settings.prompt
        updateFields()
    }

    private func captureCLI() {
        let options = CLIOptions(path: cliPath.stringValue.trimmingCharacters(in: .whitespacesAndNewlines),
                                 model: cliModel.stringValue.trimmingCharacters(in: .whitespacesAndNewlines))
        switch displayedProvider {
        case .codex: connections.codex = options
        case .claude: connections.claude = options
        default: break
        }
    }

    private func updateFields() {
        displayedProvider = provider
        let custom = provider == .custom
        let google = provider == .google
        let cli = provider == .codex || provider == .claude
        let manual = language.indexOfSelectedItem == TranslationSettings.languages.count
        code.isHidden = !manual
        language.setFrameSize(NSSize(width: manual ? 185 : 319, height: 30))
        languageHint.stringValue = manual ? "请输入服务支持的语言代码，例如 th 表示泰语。" :
            (selectedCode == "auto" ? "原文含汉字时译成英文，其他文字译成简体中文。" : "自动识别原文语言，始终译成\(TranslationSettings.label(selectedCode))。")
        switch provider {
        case .google:
            serviceHint.stringValue = "暂停输入 0.25 秒后自动发送给 Google，与 AI 页的选择无关。"
        case .gemini:
            serviceHint.stringValue = "按回车发送给 Gemini。下方密钥和模型只用于翻译。"
        case .custom:
            serviceHint.stringValue = "按回车将原文发送到下方的 OpenAI 兼容接口，独立于 AI 页。"
        case .codex, .claude:
            let command = AICommand(provider: provider == .codex ? .codex : .claude, options: CLIOptions())
            let options = provider == .codex ? connections.codex : connections.claude
            cliPath.stringValue = options.path
            cliPath.placeholderString = command.executable?.path ?? "未找到命令，请填写完整路径"
            cliPath.toolTip = cliPath.placeholderString
            cliModel.stringValue = options.model
            serviceHint.stringValue = "回车翻译。如需登录，在 Terminal 运行 \(command.loginCommand)。"
        }
        customFields.forEach { $0.isHidden = !custom }
        geminiFields.forEach { $0.isHidden = provider != .gemini }
        cliFields.forEach { $0.isHidden = !cli }
        guide.forEach { $0.isHidden = !google }
        example.stringValue = selectedCode == "auto" ? "tr Good morning  →  早上好" : "tr + 空格 + 要翻译的文字"
        promptLabel.isHidden = google
        promptScroll.isHidden = google
        promptLabel.frame.origin.y = provider == .gemini ? 165 : 111
        promptScroll.setFrameSize(NSSize(width: 409, height: provider == .gemini ? 108 : 54))
        instructions.minSize = NSSize(width: 0, height: promptScroll.contentSize.height)
        instructions.sizeToFit()
        message(custom || provider == .gemini ? "保存后生效 · 密钥保存在本机 config.json。" : "保存后生效 · 仅影响 tr 翻译命令。")
    }

    private func message(_ text: String, error: Bool = false) {
        status.stringValue = text
        status.toolTip = text
        status.textColor = error ? SparkTheme.colors.status("Failed", unread: false) : SparkTheme.colors.muted
    }

    @objc private func changed() {
        captureCLI()
        updateFields()
        message(provider == .custom ? "尚未保存 · 密钥存放在本机 config.json。" : "更改尚未保存。")
    }

    func controlTextDidChange(_ obj: Notification) {
        if obj.object as? NSTextField === endpoint, !key.stringValue.isEmpty {
            key.stringValue = ""
            message("地址已改动，请重新填写该服务的密钥。")
        } else {
            message("更改尚未保存。")
        }
    }

    func textDidChange(_ notification: Notification) { message("更改尚未保存。") }

    @objc private func saveSettings() {
        guard let host else { return }
        captureCLI()
        connections.geminiModel = geminiModel.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        connections.geminiKey = geminiKey.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let settings = TranslationSettings(provider: provider, target: selectedCode,
            endpoint: endpoint.stringValue.trimmingCharacters(in: .whitespacesAndNewlines),
            model: model.stringValue.trimmingCharacters(in: .whitespacesAndNewlines),
            apiKey: key.stringValue.trimmingCharacters(in: .whitespacesAndNewlines),
            prompt: instructions.string, connections: connections)
        do {
            try settings.validate()
            var cfg = try host.readConfig()
            cfg.translation = settings
            try host.saveConfig(cfg)
            host.translateTask?.cancel()
            host.translateCache.removeAll()
            message("已保存 · \(provider.title) · \(TranslationSettings.label(settings.target))")
        } catch { message(error.localizedDescription, error: true) }
    }
}
