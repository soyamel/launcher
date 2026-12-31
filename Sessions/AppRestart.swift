import AppKit
import Carbon

// A quit reply can precede process exit. Conversely, some apps exit without
// replying. Keep the selected instance and its bundle URL throughout the wait.
@MainActor
final class AppRestart {
    private static var pending = Set<NSRunningApplication>()
    private var reply: Int32?

    static func start(_ app: NSRunningApplication) async {
        guard app != .current, !app.isTerminated, app.processIdentifier > 0,
              let url = app.bundleURL, pending.insert(app).inserted else { return }
        defer { pending.remove(app) }
        app.unhide()
        app.activate(options: [])
        let name = app.localizedName ?? url.deletingPathExtension().lastPathComponent
        guard await AppRestart().quit(app, name: name) else { return }
        do {
            try await NSWorkspace.shared.openApplication(at: url, configuration: .init())
        } catch {
            report("无法重新打开「\(name)」", error.localizedDescription)
        }
    }

    // Unlike terminate(), an interactive quit event reports a cancelled save
    // sheet. Address the process directly so a stale result cannot launch it.
    nonisolated static func requestQuit(_ app: NSRunningApplication) -> Int32 {
        let pid = app.processIdentifier
        guard pid > 0, NSRunningApplication(processIdentifier: pid) == app,
              !app.isTerminated else { return Int32(userCanceledErr) }
        let event = NSAppleEventDescriptor(eventClass: AEEventClass(kCoreEventClass),
            eventID: AEEventID(kAEQuitApplication), targetDescriptor: .init(processIdentifier: pid),
            returnID: AEReturnID(kAutoGenerateReturnID), transactionID: AETransactionID(kAnyTransactionID))
        event.setParam(.init(enumCode: OSType(kAEAsk)), forKeyword: AEKeyword(keyAESaveOptions))
        do {
            let result = try event.sendEvent(options: [.waitForReply, .canInteract, .canSwitchLayer], timeout: 300)
            return result.paramDescriptor(forKeyword: AEKeyword(keyErrorNumber))?.int32Value ?? 0
        } catch {
            return Int32((error as NSError).code)
        }
    }

    // A slow save, denied Accessibility access or an unsupported attribute
    // alone is never evidence of a hang.
    nonisolated private static func timedOut(_ pid: pid_t) async -> Bool {
        guard AXIsProcessTrusted() else { return false }
        let target = AXUIElementCreateApplication(pid)
        guard AXUIElementSetMessagingTimeout(target, 1) == .success else { return false }
        let start = ProcessInfo.processInfo.systemUptime
        var value: CFTypeRef?
        let status = AXUIElementCopyAttributeValue(target, kAXRoleAttribute as CFString, &value)
        return status == .cannotComplete && ProcessInfo.processInfo.systemUptime - start >= 0.9
    }

    private func quit(_ app: NSRunningApplication, name: String) async -> Bool {
        Task {
            reply = await Task.detached { Self.requestQuit(app) }.value
        }
        var nextCheck = ProcessInfo.processInfo.systemUptime + 6
        var misses = 0
        var exitDeadline: TimeInterval?
        while !app.isTerminated {
            let now = ProcessInfo.processInfo.systemUptime
            if let reply {
                if reply == userCanceledErr { return false }
                // Allow time for Launch Services to catch up with the reply.
                if exitDeadline == nil { exitDeadline = now + (reply == 0 ? 12 : 1) }
                if let exitDeadline, now >= exitDeadline {
                    Self.report("未能重启「\(name)」", reply == 0 ? "应用仍在运行。" : "退出请求未完成（\(reply)）。")
                    return false
                }
            }
            if now >= nextCheck {
                misses = await Self.timedOut(app.processIdentifier) ? misses + 1 : 0
                nextCheck = ProcessInfo.processInfo.systemUptime + 1
                guard !app.isTerminated, reply == nil || reply == 0 else { continue }
                if misses >= 3 {
                    guard Self.confirmForceQuit(name) else { return false }
                    // The user may have spent a while deciding. Check again.
                    guard !app.isTerminated else { break }
                    let stillHung = await Self.timedOut(app.processIdentifier)
                    guard !app.isTerminated else { break }
                    guard stillHung, reply == nil || reply == 0 else { return false }
                    guard app.forceTerminate() else {
                        Self.report("无法强制退出「\(name)」", "应用仍在运行。")
                        return false
                    }
                    for _ in 0..<50 where !app.isTerminated {
                        try? await Task.sleep(nanoseconds: 100_000_000)
                    }
                    if !app.isTerminated { Self.report("未能重启「\(name)」", "应用仍在运行。") }
                    return app.isTerminated
                }
            }
            try? await Task.sleep(nanoseconds: 150_000_000)
        }
        return true
    }

    private static func confirmForceQuit(_ name: String) -> Bool {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "「\(name)」没有响应，要强制退出并重新打开吗？"
        alert.informativeText = "强制退出会丢失未保存的更改。如果应用正在保存，请选择取消。"
        alert.addButton(withTitle: "取消")
        alert.addButton(withTitle: "强制退出并重启").hasDestructiveAction = true
        NSApp.activate(ignoringOtherApps: true)
        return alert.runModal() == .alertSecondButtonReturn
    }

    private static func report(_ title: String, _ detail: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = detail
        NSApp.activate(ignoringOtherApps: true)
        alert.runModal()
    }
}
