import AppKit

enum SessionLink {
    static func isChatGPT(_ url: URL) -> Bool {
        if url.scheme?.lowercased() == "chatgpt" { return true }
        guard let host = url.host?.lowercased() else { return false }
        return host == "chatgpt.com" || host.hasSuffix(".chatgpt.com") || host == "chat.openai.com"
    }

    static func open(_ url: URL) {
        guard !isChatGPT(url) else { return }
        let workspace = NSWorkspace.shared
        guard url.scheme?.lowercased() == "codex" else {
            workspace.open(url)
            return
        }
        // The unified ChatGPT app on macOS retains the Codex bundle ID.
        let bundleID = "com.openai.codex"
        let running = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
        guard let app = running.first?.bundleURL ?? workspace.urlForApplication(withBundleIdentifier: bundleID) else {
            DispatchQueue.main.async { reportFailure("请先安装 ChatGPT 或 Codex 桌面端。") }
            return
        }
        workspace.open([url], withApplicationAt: app, configuration: .init()) { _, error in
            if let error {
                DispatchQueue.main.async { reportFailure(error.localizedDescription) }
            }
        }
    }

    private static func reportFailure(_ message: String) {
        let alert = NSAlert()
        alert.messageText = "无法在桌面端打开对话"
        alert.informativeText = message
        alert.runModal()
    }
}
