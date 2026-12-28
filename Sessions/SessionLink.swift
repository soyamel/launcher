import AppKit

enum SessionLink {
    // The desktop app uses different routes for local threads and hosted
    // conversations. The hosted route is HTTPS, so always name its handler.
    static func desktopOnly(_ url: URL) -> Bool {
        if url.scheme?.lowercased() == "codex" { return true }
        guard let host = url.host?.lowercased() else { return false }
        return host == "chatgpt.com" || host.hasSuffix(".chatgpt.com") || host == "chat.openai.com"
    }

    static func open(_ url: URL) {
        let workspace = NSWorkspace.shared
        guard desktopOnly(url) else {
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
