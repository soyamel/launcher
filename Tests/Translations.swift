
private final class MockTranslations: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        let url = request.url!
        let body: String
        switch url.host {
        case "translate.googleapis.com":
            precondition(request.value(forHTTPHeaderField: "Authorization") == nil)
            let params = URLComponents(url: url, resolvingAgainstBaseURL: false)!.queryItems!
            let code = params.first { $0.name == "tl" }!.value!
            body = "[[[\"Google \(code)\",\"input\"],[\"!\",\"\"]]]"
        case "generativelanguage.googleapis.com":
            if request.value(forHTTPHeaderField: "Authorization") == "Bearer gemini-fake" {
                precondition(request.httpMethod == "POST")
                body = #"{"choices":[{"message":{"content":"Gemini AI"}}]}"#
                break
            }
            precondition(request.value(forHTTPHeaderField: "Authorization") == "Bearer translation-key")
            body = #"{"choices":[{"message":{"content":"Gemini result"}}]}"#
        case "example.invalid":
            precondition(request.value(forHTTPHeaderField: "Authorization") == "Bearer custom-fake")
            body = #"{"choices":[{"message":{"content":"Custom result"}}]}"#
        default: fatalError("Unexpected host")
        }
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

@main
enum TranslationChecks {
    static let clipboard = NSPasteboard.withUniqueName()
    @MainActor static func main() async throws {
        defer { clipboard.releaseGlobally() }
        NSApplication.shared.setActivationPolicy(.accessory)
        let host = AppDelegate()
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockTranslations.self]
        host.translationSession = URLSession(configuration: config)
        host.buildPanel()
        // Refuse to write anywhere except the test directory.
        precondition(host.dataDir == CommandLine.arguments[1])
        let old = Data(#"{"apiKey":"gemini-fake","model":"demo","systemPrompt":"only-for-ai"}"#.utf8)
        var cfg = try JSONDecoder().decode(AppDelegate.SparkConfig.self, from: old)
        precondition(cfg.translation == TranslationSettings())
        // Older versions silently routed all translations through the active AI CLI.
        var legacy = cfg
        legacy.ai.provider = .codex
        legacy.ai.codex = CLIOptions(path: "/approved/codex", model: "old")
        legacy.translation.connections = nil
        var migrated = try JSONDecoder().decode(AppDelegate.SparkConfig.self, from: JSONEncoder().encode(legacy))
        precondition(migrated.translation.provider == .codex && migrated.translation.command == legacy.ai.command)
        migrated.ai.provider = .gemini
        migrated.ai.codex.model = "new"
        let restored = try JSONDecoder().decode(AppDelegate.SparkConfig.self, from: JSONEncoder().encode(migrated))
        precondition(restored.translation.command == legacy.ai.command)
        legacy.ai.provider = .gemini
        legacy.translation.provider = .gemini
        migrated = try JSONDecoder().decode(AppDelegate.SparkConfig.self, from: JSONEncoder().encode(legacy))
        precondition(migrated.translation.connections?.geminiKey == "gemini-fake")
        migrated.apiKey = "other"
        precondition(migrated.translation.connections?.geminiKey == "gemini-fake")
        try host.saveConfig(cfg)
        let g = cfg.translation
        precondition(g.targetCode(for: "你好") == "en" && g.targetCode(for: "Hi") == "zh-CN")
        let req = try host.translationRequest("C++ & 🍎", settings: g)
        precondition(req.url!.absoluteString.contains("C%2B%2B"))
        host.update(query: "cfg tr")
        precondition(host.items.first?.title == "翻译设置")
        host.update(query: "tr input")
        host.update(query: "tr hello")
        await host.translateTask?.value
        precondition(host.items.first?.title == "Google zh-CN!" && host.translateCache["input"] == nil)
        precondition(host.translateTask == nil)
        for i in 0..<300 {
            host.update(query: "tr pending \(i)")
            host.update(query: "gg keep")
        }
        try await Task.sleep(nanoseconds: 350_000_000)
        precondition(host.translateTask == nil && host.items[0].title == "Google 搜索：keep")
        precondition(host.translateCache.count == 1)
        print("PASS: 300 cancelled translations, no stale results or retained task")
        cfg.translation.target = "ja"
        try host.saveConfig(cfg)
        host.update(query: "/tr hello")
        await host.translateTask?.value
        precondition(host.items.first?.title == "Google ja!")
        cfg.translation = TranslationSettings(provider: .gemini, target: "ja",
            endpoint: "https://example.invalid/v1/chat/completions", model: "custom-model",
            apiKey: "custom-fake", prompt: "formal",
            connections: .init(geminiKey: "translation-key", geminiModel: "translation-model"))
        let gemini = try host.translationRequest("hello", settings: cfg.translation)
        let encoded = String(decoding: gemini.httpBody!, as: UTF8.self)
        precondition(encoded.contains("translation-model") && !encoded.contains("custom-model"))
        try host.saveConfig(cfg)
        host.update(query: "tr hello")
        precondition(host.items.first?.keepsPanelOpen == true && host.items.first?.subtitle.contains("回车翻译") == true)
        host.activateSelected()
        await host.translateTask?.value
        precondition(host.items.first?.title == "Gemini result")
        cfg.translation.provider = .custom
        try host.saveConfig(cfg)
        host.update(query: "tr hello")
        host.activateSelected()
        await host.translateTask?.value
        precondition(host.items.first?.title == "Custom result")
        let custom = try host.translationRequest("hello", settings: cfg.translation)
        let body = String(decoding: custom.httpBody!, as: UTF8.self)
        precondition(body.contains("formal") && body.contains("日语") && body.contains("custom-model"))
        precondition(!body.contains("only-for-ai") && !body.contains("gemini-fake"))
        cfg.translation.apiKey = ""
        let local = try host.translationRequest("hello", settings: cfg.translation)
        precondition(local.value(forHTTPHeaderField: "Authorization") == nil)
        cfg.translation.endpoint = "http://127.0.0.1:11434/v1/chat/completions"
        try cfg.translation.validate()
        cfg.translation.endpoint = "http://example.invalid"
        precondition((try? cfg.translation.validate()) == nil)
        precondition((try? g.parse(Data(), status: 403)) == nil)
        precondition((try? g.parse(Data(), status: 200)) == nil)
        let editor = TranslationEditor(host: host)
        editor.load(host.loadConfig().translation)
        let controls = editor.subviews.compactMap { $0 as? NSPopUpButton }
        let key = editor.subviews.compactMap { $0 as? NSSecureTextField }.first!
        let save = editor.subviews.compactMap { $0 as? NSButton }.first { $0.title == "保存设置" }!
        precondition(!key.isHidden && key.stringValue == "custom-fake")
        controls[0].selectItem(at: 0)
        controls[0].sendAction(controls[0].action, to: controls[0].target)
        controls[1].selectItem(withTitle: "法语")
        save.performClick(nil)
        let stored = host.loadConfig().translation
        precondition(key.isHidden && stored.provider == .google && stored.target == "fr")
        precondition(stored.apiKey == "custom-fake" && stored.prompt == "formal")
        editor.load(cfg.translation)
        save.performClick(nil)
        precondition(host.loadConfig().translation == stored)
        precondition(host.loadConfig().apiKey == "gemini-fake" && host.loadAIHistory().isEmpty)
        print("PASS: settings migration, language selection, cancellation, cache, all providers, keys and errors")
        try await AICommandChecks.run(host)
    }
}
