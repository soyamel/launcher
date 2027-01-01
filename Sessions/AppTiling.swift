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

    // Match standard windows to WindowServer's front-to-back order. A window
    // on another Space can have exactly the same bounds as an onscreen one.
    static func visibleWindows(limit: Int, pid: pid_t? = nil) -> [AXUIElement]? {
        guard let getWindowNumber,
              let rows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements],
                                                     kCGNullWindowID) as? [[String: Any]] else { return nil }
        var result = [AXUIElement]()
        var inspected = Set<pid_t>()
        var candidates = [CGWindowID: AXUIElement]()
        var uncertain = false
        for row in rows {
            guard row[kCGWindowLayer as String] as? Int == 0,
                  let owner = row[kCGWindowOwnerPID as String] as? pid_t, owner != getpid(),
                  pid == nil || pid == owner,
                  let id = row[kCGWindowNumber as String] as? CGWindowID else { continue }
            if inspected.insert(owner).inserted {
                if pid == nil && NSRunningApplication(processIdentifier: owner)?.activationPolicy != .regular { continue }
                let app = AXUIElementCreateApplication(owner)
                AXUIElementSetMessagingTimeout(app, 0.4)
                guard let windows = attribute(app, kAXWindowsAttribute) as? [AXUIElement] else {
                    uncertain = true
                    continue
                }
                for window in windows {
                    guard attribute(window, kAXSubroleAttribute) as? String == kAXStandardWindowSubrole,
                          attribute(window, kAXMinimizedAttribute) as? Bool != true, !isFullScreen(window) else { continue }
                    var number: CGWindowID = 0
                    if getWindowNumber(window, &number) == .success { candidates[number] = window }
                    else { uncertain = true }
                }
            }
            if let window = candidates[id] {
                result.append(window)
                if result.count == limit { break }
            }
        }
        return result.isEmpty && uncertain ? nil : result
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
    static func tileApplication(path: String, side: String, frame: CGRect) async -> String? {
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
            guard !Task.isCancelled, !target.isTerminated else { return nil }
            let windows = visibleWindows(limit: 1, pid: target.processIdentifier)
            if let window = windows?.first {
                let placed = await place(window, at: frame, side: side)
                guard !Task.isCancelled, !target.isTerminated else { return nil }
                AXUIElementSetAttributeValue(window, kAXMainAttribute as CFString, kCFBooleanTrue)
                AXUIElementPerformAction(window, kAXRaiseAction as CFString)
                target.activate(options: [])
                return placed ? nil : "无法将「\(name)」调整到指定位置和大小。"
            } else if windows != nil {
                // Give an unhidden or newly launched app time to publish its first window.
                if !requested, target.isFinishedLaunching, attempt >= (existing == nil ? 15 : 2) {
                    requested = true
                    guard newWindow(app, chrome: target.bundleIdentifier == "com.google.Chrome") else {
                        return "无法在当前桌面为「\(name)」新建窗口。"
                    }
                }
            }
            do { try await Task.sleep(nanoseconds: 100_000_000) } catch { return nil }
        }
        return "未在当前桌面找到「\(name)」可调整的窗口。"
    }
}
