import AppKit

enum AICommandChecks {
    @MainActor static func run(_ host: AppDelegate) async throws {
        var cfg = host.loadConfig()
        precondition(cfg.ai.provider == .gemini && cfg.translation.provider == .google)
        let file = URL(fileURLWithPath: host.dataDir).appendingPathComponent("mock cli")
        let script = #"""
        #!/bin/sh
        set -eu
        case "$*" in *secret*|*gemini-fake*|*custom-fake*) exit 7 ;; esac
        case "$1" in
          exec) name=codex
            case "$*" in *--ephemeral*read-only*--model*test-codex*-) ;; *) exit 8 ;; esac ;;
          -p) name=claude
            case "$*" in *--no-session-persistence*--tools*--model*test-claude) ;; *) exit 9 ;; esac ;;
          *) exit 10 ;;
        esac
        input=$(cat)
        case "$input" in
          *first-marker*second-marker*|*second-marker*first-marker*) exit 15 ;;
          *first-marker*|*second-marker*) echo "$PWD" ;;
          *解释用户选中的文本*selection-fixture*) echo "$name explanation" ;;
          *gemini-fake*|*custom-fake*) exit 11 ;;
          *timeout*) exec sleep 8 ;;
          *signed-out*)
            if [ "$name" = claude ]; then
              echo 'Not logged in · Please run /login'
            else
              printf '%100000s\n' 'sensitive' >&2
              echo 'Please run codex login' >&2
            fi
            exit 1 ;;
          *failure*) echo "must not appear"; exit 1 ;;
          *large*) printf '%s' "$input" ;;
          *"翻译为法语"*formal*)
            case "$*" in *tr-test-*) echo "$name translation" ;; *) exit 13 ;; esac ;;
          *macOS*) echo '{"name":"demo","layout":[{"app":"Finder","x":0,"y":0,"w":1,"h":1}]}' ;;
          *only-for-ai*secret*) echo "$name ok" ;;
          *) exit 12 ;;
        esac
        """#
        try script.write(to: file, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: file.path)
        cfg.ai.codex = CLIOptions(path: file.path, model: "test-codex")
        cfg.ai.claude = CLIOptions(path: file.path, model: "test-claude")
        try host.saveConfig(cfg)
        host.aiSession = host.translationSession
        let editor = AIEditor(host: host)
        editor.load(cfg)
        let picker = editor.subviews.compactMap { $0 as? NSPopUpButton }.first!
        let key = editor.subviews.compactMap { $0 as? NSSecureTextField }.first!
        let translator = TranslationEditor(host: host)
        translator.load(cfg.translation)
        let services = translator.subviews.compactMap { $0 as? NSPopUpButton }.first!
        let save = translator.subviews.compactMap { $0 as? NSButton }.first { $0.title == "保存设置" }!
        func translation(_ service: TranslationSettings.Provider) {
            let originalAI = cfg.ai
            services.selectItem(withTitle: service.title)
            services.sendAction(services.action, to: services.target)
            if service == .codex || service == .claude {
                let fields = translator.subviews.compactMap { $0 as? NSTextField }
                fields.first { $0.accessibilityLabel() == "翻译命令路径" }!.stringValue = file.path
                fields.first { $0.accessibilityLabel() == "命令行翻译模型" }!.stringValue = "tr-test-" + service.rawValue
            }
            save.performClick(nil)
            cfg = host.loadConfig()
            precondition(cfg.ai == originalAI && cfg.translation.provider == service)
            precondition(cfg.translation.apiKey == "custom-fake" && cfg.translation.connections?.geminiKey == "translation-key")
        }
        func select(_ option: AIProvider) {
            let saved = cfg.translation
            picker.selectItem(withTitle: option.title)
            picker.sendAction(picker.action, to: picker.target)
            cfg = host.loadConfig()
            precondition(cfg.ai.provider == option && key.isHidden == (option != .gemini))
            precondition(cfg.translation == saved && cfg.apiKey == "gemini-fake" && cfg.model == "demo")
        }
        host.update(query: "tr pending")
        select(.codex)
        await host.translateTask?.value
        precondition(host.items[0].title == "Google fr!", "AI switch cancelled an independent translation")
        for option in [AIProvider.codex, .claude] {
            let service: TranslationSettings.Provider = option == .codex ? .claude : .codex
            translation(service)
            select(option)
            host.update(query: "tr hello")
            precondition(host.translateTask == nil && host.items[0].subtitle.contains(service.title))
            host.activateSelected()
            await host.translateTask?.value
            precondition(host.items[0].title == service.rawValue + " translation", host.items[0].title)
            host.update(query: "ai secret $(echo quoted)")
            host.activateSelected()
            for _ in 0..<300 where host.aiLoading { try await Task.sleep(nanoseconds: 10_000_000) }
            precondition(host.items[0].preview == option.rawValue + " ok", host.items[0].title)
            let instructions = try LayoutAI.instructions(current: nil, name: "", screens: 1,
                apps: LayoutAppContext(installed: [], running: []))
            let response = try await host.aiCompletion(cfg, system: instructions, prompt: "layout")
            let layout = try LayoutAI.result(text: response)
            precondition(layout.name == "demo")
            let first = try await host.aiCompletion(cfg, system: "session", prompt: "first-marker")
            let second = try await host.aiCompletion(cfg, system: "session", prompt: "second-marker")
            precondition(first != second)
            for path in [first, second] {
                precondition(URL(fileURLWithPath: path).lastPathComponent.hasPrefix("Spark-AI-"))
                precondition(!FileManager.default.fileExists(atPath: path))
            }
            host.copyToClipboard("selection-fixture")
            host.explainSelection()
            let expected = option.rawValue + " explanation"
            for _ in 0..<300 where host.explainTextView?.string != expected {
                try await Task.sleep(nanoseconds: 10_000_000)
            }
            precondition(host.explainTextView?.string == expected)
            host.explainWindow?.orderOut(nil)
            print("PASS: \(option.title) starts fresh, removes working folders, explains selection and generates layout")
            do {
                _ = try await host.aiCompletion(cfg, system: "test", prompt: "signed-out")
                fatalError("Accepted unauthenticated response")
            } catch {
                let command = option == .codex ? "codex login" : "claude auth login"
                precondition(error.localizedDescription.contains("Terminal") && error.localizedDescription.contains(command))
                precondition(!error.localizedDescription.contains("sensitive"))
                let item = host.aiFailure(error, subtitle: "retry") { fatalError("Unexpected retry") }
                precondition(item.opensApp && item.subtitle.contains("Terminal"))
            }
        }
        precondition(host.loadAIHistory().map(\.result) == ["claude ok", "codex ok"])
        let command = cfg.ai.command!
        let large = String(repeating: "多行\n", count: 35000)
        let response = try await command.run(system: "large", prompt: large)
        precondition(response.contains(large))
        do {
            _ = try await command.run(system: "timeout", prompt: "wait", timeout: 0.1)
            fatalError("Ignored timeout")
        } catch { precondition(error.localizedDescription.contains("超时")) }
        let pending = Task { try await command.run(system: "timeout", prompt: "wait") }
        try await Task.sleep(nanoseconds: 70_000_000)
        pending.cancel()
        do { _ = try await pending.value; fatalError("Ignored cancellation") } catch is CancellationError {}
        host.update(query: "ai failure")
        host.activateSelected()
        for _ in 0..<300 where host.aiLoading { try await Task.sleep(nanoseconds: 10_000_000) }
        precondition(host.items[0].title.contains("失败") && host.loadAIHistory().count == 2)
        cfg.ai.claude.path = file.path + "-missing"
        try host.saveConfig(cfg)
        do {
            _ = try await host.aiCompletion(cfg, system: "test", prompt: "missing")
            fatalError("Fell back to HTTP or auto-discovery")
        } catch { precondition(error.localizedDescription.contains("找不到")) }
        cfg.ai.claude.path = file.path
        try host.saveConfig(cfg)
        editor.load(cfg)
        select(.gemini)
        precondition(cfg.translation.provider == .codex)
        precondition(cfg.translation.connections?.claude.model == "tr-test-claude")
        precondition(cfg.translation.connections?.codex.model == "tr-test-codex")
        host.update(query: "tr other")
        host.activateSelected()
        await host.translateTask?.value
        precondition(host.items.first?.title == "codex translation")
        translation(.gemini)
        select(.codex)
        host.update(query: "tr hello")
        host.activateSelected()
        await host.translateTask?.value
        precondition(host.items.first?.title == "Gemini result")
        translation(.google)
        host.update(query: "tr hello")
        await host.translateTask?.value
        precondition(host.items[0].title == "Google fr!")
        for provider in AIProvider.allCases {
            select(provider)
            for service in TranslationSettings.Provider.allCases {
                translation(service)
                host.update(query: "tr hello")
                if service != .google { host.activateSelected() }
                await host.translateTask?.value
                let translated: String
                switch service {
                case .google: translated = "Google fr!"
                case .gemini: translated = "Gemini result"
                case .custom: translated = "Custom result"
                case .codex, .claude: translated = service.rawValue + " translation"
                }
                precondition(host.items.first?.title == translated, service.title)
                let answer = try await host.aiCompletion(host.loadConfig(), system: "only-for-ai", prompt: "secret")
                precondition(answer == (provider == .gemini ? "Gemini AI" : provider.rawValue + " ok"))
                print("PASS: ai \(provider.title) + tr \(service.title)")
            }
        }
        select(.gemini)
        translation(.google)
        precondition(host.loadAIHistory().map(\.result) == ["claude ok", "codex ok"])
        print("PASS: CLI picker, stdin, both providers, independent translation services, layout, large I/O, timeout, cancellation, no HTTP fallback and restored defaults")
    }
}
