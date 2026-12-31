import AppKit
import ApplicationServices

extension WindowTiling {
    // Two Spaces can contain windows with identical bounds. Match WindowServer IDs
    // instead of coordinates. Resolve the undocumented AX bridge at runtime.
    private typealias WindowNumber = @convention(c) (AXUIElement, UnsafeMutablePointer<CGWindowID>) -> AXError
    private static let getWindowNumber: WindowNumber? = {
        guard let symbol = dlsym(dlopen(nil, RTLD_LAZY), "_AXUIElementGetWindow") else { return nil }
        return unsafeBitCast(symbol, to: WindowNumber.self)
    }()

    private enum Lookup {
        case found(AXUIElement), empty, unavailable
    }

    private static func currentWindow(_ app: AXUIElement, pid: pid_t) -> Lookup {
        guard let getWindowNumber,
              let windows = attribute(app, kAXWindowsAttribute) as? [AXUIElement],
              let rows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements],
                                                     kCGNullWindowID) as? [[String: Any]] else { return .unavailable }
        let visible = rows.compactMap { row -> CGWindowID? in
            guard row[kCGWindowOwnerPID as String] as? pid_t == pid,
                  row[kCGWindowLayer as String] as? Int == 0 else { return nil }
            return row[kCGWindowNumber as String] as? CGWindowID
        }
        var candidates = [CGWindowID: AXUIElement]()
        var uncertain = false
        for window in windows {
            guard attribute(window, kAXSubroleAttribute) as? String == kAXStandardWindowSubrole,
                  attribute(window, kAXMinimizedAttribute) as? Bool != true, !isFullScreen(window) else { continue }
            var id: CGWindowID = 0
            if getWindowNumber(window, &id) == .success { candidates[id] = window }
            else { uncertain = true }
        }
        // WindowServer returns front-to-back order, including covered windows.
        for id in visible {
            if let window = candidates[id] { return .found(window) }
        }
        return uncertain ? .unavailable : .empty
    }

    // Press the app's own New Window menu item without activating a different
    // Space. Never synthesize Cmd+N globally or guess what it does in another app.
    private static func newWindow(_ app: AXUIElement, chrome: Bool) -> Bool {
        guard let bar = attribute(app, kAXMenuBarAttribute) else { return false }
        func children(_ item: AXUIElement) -> [AXUIElement] {
            attribute(item, kAXChildrenAttribute) as? [AXUIElement] ?? []
        }
        let titles = ["New Window", "新建窗口", "新窗口", "新增視窗", "新視窗"]
        for group in children(bar as! AXUIElement).dropFirst(2) {
            guard let menu = children(group).first else { continue }
            for item in children(menu) {
                let title = attribute(item, kAXTitleAttribute) as? String ?? ""
                let chromeNew = chrome && (attribute(item, kAXMenuItemCmdCharAttribute) as? String)?.uppercased() == "N"
                    && attribute(item, kAXMenuItemCmdModifiersAttribute) as? Int == 0
                guard titles.contains(title) || chromeNew,
                      attribute(item, kAXEnabledAttribute) as? Bool == true else { continue }
                return AXUIElementPerformAction(item, kAXPressAction as CFString) == .success
            }
        }
        return false
    }

    @MainActor
    static func tileApplication(path: String, side: String, frame: CGRect,
                                stillCurrent: () -> Bool) async -> String? {
        guard AXIsProcessTrusted() else { return "请在系统设置 → 隐私与安全性 → 辅助功能中允许 Spark。" }
        let workspace = NSWorkspace.shared
        let existing = workspace.runningApplications.first { $0.bundleURL?.path == path && !$0.isTerminated }
        let target: NSRunningApplication
        if let existing {
            target = existing
            if target.isHidden { target.unhide() }
        } else {
            let configuration = NSWorkspace.OpenConfiguration()
            configuration.activates = false
            do { target = try await workspace.openApplication(at: URL(fileURLWithPath: path), configuration: configuration) }
            catch { return "无法打开应用。" }
        }
        let app = AXUIElementCreateApplication(target.processIdentifier)
        AXUIElementSetMessagingTimeout(app, 0.4)
        let name = target.localizedName ?? "应用"
        var requested = false
        for attempt in 0..<50 {
            guard stillCurrent(), !target.isTerminated else { return nil }
            switch currentWindow(app, pid: target.processIdentifier) {
            case .found(let window):
                guard place(window, at: frame, side: side) else { return "无法调整「\(name)」的窗口。" }
                AXUIElementSetAttributeValue(window, kAXMainAttribute as CFString, kCFBooleanTrue)
                AXUIElementPerformAction(window, kAXRaiseAction as CFString)
                target.activate(options: [])
                return nil
            case .empty:
                // Give an unhidden or newly launched app time to publish its first window.
                if !requested, target.isFinishedLaunching, attempt >= (existing == nil ? 15 : 2) {
                    requested = true
                    guard newWindow(app, chrome: target.bundleIdentifier == "com.google.Chrome") else {
                        return "无法在当前桌面为「\(name)」新建窗口。"
                    }
                }
            case .unavailable: break
            }
            do { try await Task.sleep(nanoseconds: 100_000_000) } catch { return nil }
        }
        return "未在当前桌面找到「\(name)」可调整的窗口。"
    }
}
