import AppKit

final class AIEditor: NSView, NSTextFieldDelegate, NSTextViewDelegate {
    private weak var host: AppDelegate?
    private let service = NSPopUpButton()
    private let key = NSSecureTextField()
    private let path = NSTextField()
    private let model = NSTextField()
    private let connection = NSTextField(labelWithString: "")
    private let modelLabel = NSTextField(labelWithString: "")
    private let prompt = NSTextView()
    private let hint = NSTextField(wrappingLabelWithString: "")
    private var provider: AIProvider { AIProvider.allCases[service.indexOfSelectedItem] }

    init(host: AppDelegate) {
        self.host = host
        super.init(frame: NSRect(x: 0, y: 0, width: 440, height: 380))
        func place(_ view: NSView, _ y: CGFloat, _ height: CGFloat) {
            view.frame = NSRect(x: 14, y: y, width: 410, height: height)
            if let label = view as? NSTextField { label.font = .systemFont(ofSize: 12) }
            addSubview(view)
        }
        place(NSTextField(labelWithString: "AI 服务"), 338, 18)
        service.addItems(withTitles: AIProvider.allCases.map(\.title))
        service.setAccessibilityLabel("AI 服务")
        service.target = self
        service.action = #selector(switchService)
        service.frame = NSRect(x: 108, y: 332, width: 319, height: 30)
        addSubview(service)
        place(connection, 303, 18)
        place(modelLabel, 244, 18)
        for (field, title) in [(key, "Gemini API Key"), (path, "CLI 可执行文件路径"), (model, "模型 ID")] {
            place(field, field === model ? 215 : 274, 25)
            field.setAccessibilityLabel(title)
            field.usesSingleLineMode = true
            field.delegate = self
        }
        place(NSTextField(labelWithString: "系统提示词 · 只影响 ai 命令，翻译偏好请在「翻译」页设置"), 185, 18)
        let scroll = NSScrollView()
        place(scroll, 68, 111)
        scroll.hasVerticalScroller = true
        prompt.frame = scroll.contentView.bounds
        prompt.isRichText = false
        prompt.allowsUndo = true
        prompt.font = .systemFont(ofSize: 13)
        prompt.textContainerInset = NSSize(width: 4, height: 5)
        prompt.autoresizingMask = [.width]
        prompt.textContainer?.widthTracksTextView = true
        prompt.setAccessibilityLabel("系统提示词")
        prompt.delegate = self
        scroll.documentView = prompt
        place(hint, 7, 54)
    }

    required init?(coder: NSCoder) { fatalError() }

    func load(_ cfg: AppDelegate.SparkConfig) {
        service.selectItem(withTitle: cfg.ai.provider.title)
        key.stringValue = cfg.apiKey
        prompt.string = cfg.systemPrompt
        showConnection(cfg)
    }

    private func showConnection(_ cfg: AppDelegate.SparkConfig) {
        let cli = cfg.ai.command
        key.isHidden = cli != nil
        path.isHidden = cli == nil
        path.stringValue = cli?.options.path ?? ""
        connection.stringValue = cli == nil ? "Gemini API Key" : "可执行文件路径 · 留空自动查找，或填公司指定的完整路径"
        modelLabel.stringValue = cli == nil ? "Gemini 模型 ID" : "模型 ID · 留空沿用命令行默认模型"
        model.stringValue = cli?.options.model ?? cfg.model
        if let cli {
            let detected = AICommand(provider: cli.provider, options: CLIOptions()).executable?.path
            path.placeholderString = detected ?? "未找到 \(cli.provider.title)，请填写路径"
            path.toolTip = path.placeholderString
            hint.stringValue = "生成、解释和布局使用所选 CLI。翻译服务请单独设置。\n沿用 CLI 登录。如需验证，在 Terminal 运行 \(cli.loginCommand)。"
        } else {
            hint.stringValue = "自动保存。生成、解释和布局使用 Gemini API。\n翻译服务单独设置。密钥保存在本机 config.json 中。"
        }
    }

    @objc private func switchService() {
        guard let host else { return }
        var cfg = host.loadConfig()
        cfg.ai.provider = provider
        do {
            try host.saveConfig(cfg)
            showConnection(cfg)
            host.aiServiceChanged()
        } catch {
            load(host.loadConfig())
            hint.stringValue = "切换失败，请检查配置文件写入权限。"
        }
    }

    private func save() {
        guard let host else { return }
        var cfg = host.loadConfig()
        guard cfg.ai.provider == provider else { return }
        let options = CLIOptions(path: path.stringValue.trimmingCharacters(in: .whitespacesAndNewlines),
                                 model: model.stringValue.trimmingCharacters(in: .whitespacesAndNewlines))
        switch provider {
        case .gemini:
            cfg.apiKey = key.stringValue
            cfg.model = model.stringValue
        case .codex: cfg.ai.codex = options
        case .claude: cfg.ai.claude = options
        }
        cfg.systemPrompt = prompt.string
        do { try host.saveConfig(cfg) }
        catch { hint.stringValue = "保存失败，请检查配置文件写入权限。" }
    }

    func controlTextDidChange(_ obj: Notification) { save() }
    func textDidChange(_ notification: Notification) { save() }
}
