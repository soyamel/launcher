import AppKit
import ApplicationServices
import CryptoKit

extension AXUIElement {
    func attr(_ key: String) -> CFTypeRef? {
        var result: CFTypeRef?
        guard AXUIElementCopyAttributeValue(self, key as CFString, &result) == .success else { return nil }
        return result
    }
    func text(_ key: String) -> String { attr(key) as? String ?? "" }
    var children: [AXUIElement] { attr(kAXChildrenAttribute) as? [AXUIElement] ?? [] }
    var role: String { text(kAXRoleAttribute) }
    var label: String {
        for key in [kAXTitleAttribute, kAXValueAttribute, kAXDescriptionAttribute] {
            let content = text(key)
            if !content.isEmpty { return content }
        }
        return ""
    }
    func child(_ role: String) -> AXUIElement? { children.first { $0.role == role } }
}

struct WeChatWindow {
    let main: AXUIElement
    let chats: AXUIElement
    let details: AXUIElement
    let messages: AXUIElement

    init?(_ app: NSRunningApplication) {
        let ax = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(ax, 1)
        guard let windows = ax.attr(kAXWindowsAttribute) as? [AXUIElement] else { return nil }
        for window in windows {
            guard let split = window.child("AXGroup")?.child("AXSplitGroup")?.child("AXSplitGroup"),
                  let chats = split.child("AXList"),
                  let details = split.child("AXGroup")?.child("AXSplitGroup")?.child("AXGroup"),
                  let messages = details.child("AXSplitGroup")?.child("AXList") else { continue }
            self.main = window
            self.chats = chats
            self.details = details
            self.messages = messages
            return
        }
        return nil
    }
    var current: String { details.child("AXStaticText")?.label ?? "" }
}

struct Entry {
    let row: AXUIElement
    let title: String
    let summary: String
    var id: String { SHA256.hash(data: Data(title.utf8)).map { String(format: "%02x", $0) }.joined() }

    init?(_ row: AXUIElement) {
        let lines = row.label.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        guard let first = lines.first else { return nil }
        self.row = row
        title = first
        summary = String(lines.dropFirst().joined(separator: " · ").prefix(180))
    }
}

extension WeChatWindow {
    var entries: [Entry] { chats.children.compactMap(Entry.init) }
    func latest(for title: String) -> [String] {
        guard current == title else { return [] }
        let rows = messages.children.compactMap { item -> String? in
            guard item.text(kAXIdentifierAttribute) == "chat_bubble_item_view" else { return nil }
            let value = item.label
            return value.isEmpty ? nil : value
        }
        return current == title ? Array(rows.suffix(10)) : []
    }
}

let bundleID = "com.tencent.xinWeChat"
let application = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first
let operation = CommandLine.arguments.dropFirst().first ?? "list"

func reopenExisting(_ app: NSRunningApplication) -> Bool {
    guard !app.isTerminated else { return false }
    let manager = AXUIElementCreateApplication(app.processIdentifier)
    if app.isHidden { AXUIElementSetAttributeValue(manager, "AXHidden" as CFString, kCFBooleanFalse) }
    AXUIElementSetAttributeValue(manager, "AXFrontmost" as CFString, kCFBooleanTrue)
    app.activate(options: [.activateAllWindows])
    for step in 0..<32 {
        RunLoop.current.run(until: Date().addingTimeInterval(0.06))
        if !app.isHidden && WeChatWindow(app) != nil { return true }
        if step == 8 && !app.isTerminated && !app.isHidden {
            let show = NSAppleEventDescriptor(eventClass: AEEventClass(kCoreEventClass), eventID: AEEventID(kAEReopenApplication),
                                              targetDescriptor: NSAppleEventDescriptor(processIdentifier: app.processIdentifier),
                                              returnID: AEReturnID(kAutoGenerateReturnID), transactionID: AETransactionID(kAnyTransactionID))
            _ = try? show.sendEvent(options: [.noReply, .neverInteract], timeout: 1)
        }
    }
    return false
}

// Only the explicit open command may bring the existing WeChat window forward.
func jump(_ id: String) -> ChatResult {
    func failure(_ text: String) -> ChatResult { ChatResult(notice: text) }
    guard let app = application else { return failure("微信未运行。") }
    if app.isHidden || WeChatWindow(app) == nil {
        guard reopenExisting(app) else { return failure("微信窗口不可用，请检查是否已登录。") }
    }
    guard let w = WeChatWindow(app) else { return failure("请先在本机打开微信。") }
    if id.isEmpty { return ChatResult() }
    guard w.entries.filter({ $0.id == id }).count == 1 else { return failure("会话已移动或有重名，请重新搜索。") }
    let ax = AXUIElementCreateApplication(app.processIdentifier)
    if w.main.attr("AXMinimized") as? Bool == true {
        AXUIElementSetAttributeValue(w.main, "AXMinimized" as CFString, kCFBooleanFalse)
    }
    if app.isHidden { app.unhide() }
    app.activate(options: [])
    AXUIElementSetAttributeValue(ax, "AXFrontmost" as CFString, kCFBooleanTrue)
    AXUIElementPerformAction(w.main, kAXRaiseAction as CFString)
    for _ in 0..<24 {
        Thread.sleep(forTimeInterval: 0.05)
        if NSWorkspace.shared.frontmostApplication?.processIdentifier == app.processIdentifier,
           w.main.attr("AXMinimized") as? Bool == false, w.main.attr("AXMain") as? Bool == true { break }
    }
    guard NSWorkspace.shared.frontmostApplication?.processIdentifier == app.processIdentifier,
          let visible = WeChatWindow(app), visible.main.attr("AXMain") as? Bool == true else {
        return failure("微信未就绪，请稍后重试。")
    }
    let matches = visible.entries.filter { $0.id == id }
    guard matches.count == 1, let target = matches.first else { return failure("列表已变化，请重新搜索。") }
    if visible.current != target.title {
        let rect = target.row.bounds.intersection(visible.chats.bounds)
        guard rect.width > 20, rect.height > 10 else { return failure("联系人已不在可见列表中。") }
        let point = CGPoint(x: rect.midX, y: rect.midY)
        var hit: AXUIElement?
        guard AXUIElementCopyElementAtPosition(AXUIElementCreateSystemWide(),Float(point.x),Float(point.y),&hit) == .success,
              let hit, CFEqual(hit,target.row), Entry(hit)?.id == id,
              let down = CGEvent(mouseEventSource: nil, mouseType: .leftMouseDown, mouseCursorPosition: point, mouseButton: .left),
              let up = CGEvent(mouseEventSource: nil, mouseType: .leftMouseUp, mouseCursorPosition: point, mouseButton: .left),
              NSWorkspace.shared.frontmostApplication?.processIdentifier == app.processIdentifier else {
            return failure("微信列表被遮挡或已变化，未切换聊天。")
        }
        for event in [down,up] {
            event.flags = []
            event.setIntegerValueField(.mouseEventClickState, value: 1)
            event.post(tap: .cghidEventTap)
        }
        for _ in 0..<20 {
            Thread.sleep(forTimeInterval: 0.06)
            if visible.current == target.title { break }
        }
    }
    guard let selected = WeChatWindow(app), selected.current == target.title else {
        return failure("未能核对目标聊天，请检查微信。")
    }
    if let field = selected.editor, field.attr("AXFocused") as? Bool != true,
       NSWorkspace.shared.frontmostApplication?.processIdentifier == app.processIdentifier {
        AXUIElementSetAttributeValue(field, "AXFocused" as CFString, kCFBooleanTrue)
    }
    return ChatResult()
}

extension AXUIElement {
    var bounds: CGRect {
        var p = CGPoint.zero, size = CGSize.zero
        guard let a = attr("AXPosition"), let b = attr("AXSize"),
              CFGetTypeID(a) == AXValueGetTypeID(), CFGetTypeID(b) == AXValueGetTypeID(),
              AXValueGetValue(a as! AXValue,.cgPoint,&p), AXValueGetValue(b as! AXValue,.cgSize,&size)
        else { return .zero }
        return CGRect(origin: p, size: size)
    }
}

extension WeChatWindow {
    var editor: AXUIElement? { details.child("AXSplitGroup")?.child("AXTextArea") }
    func replyIssue(_ app: NSRunningApplication) -> String? {
        if main.attr("AXMinimized") as? Bool == true { return "微信已最小化，按 ⌘O 还原聊天。" }
        if app.isHidden { return "微信已隐藏，按 ⌘O 打开聊天。" }
        guard let editor else { return "找不到微信输入框，按 ⌘O 查看。" }
        if editor.attr("AXValue") as? String != "" { return "微信有草稿，请先处理。" }
        let ax = AXUIElementCreateApplication(app.processIdentifier)
        guard editor.attr("AXFocused") as? Bool == true,
              let focused = ax.attr("AXFocusedUIElement"), CFEqual(focused, editor) else {
            return "微信输入框未选中，按 ⌘O 查看。"
        }
        return nil
    }
}

// Do not switch conversations on send. A preview and an empty composer must still match.
func reply(_ id: String, _ message: String) -> ChatResult {
    func fail(_ reason: String) -> ChatResult { ChatResult(notice: reason, sent: false) }
    guard !message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
          message.utf16.count <= 2000, !message.contains("\0") else { return fail("请输入 1–2000 字的纯文字。") }
    guard let app = application, let w = WeChatWindow(app) else { return fail("请先在本机打开微信聊天窗口。") }
    let ax = AXUIElementCreateApplication(app.processIdentifier)
    func editor(in window: WeChatWindow) -> AXUIElement? {
        let matches = window.entries.filter { $0.id == id }
        guard matches.count == 1, matches[0].title == window.current,
              let field = window.details.child("AXSplitGroup")?.child("AXTextArea"),
              field.attr("AXFocused") as? Bool == true,
              let focused = ax.attr("AXFocusedUIElement"), CFEqual(focused,field) else { return nil }
        return field
    }
    let matches = w.entries.filter { $0.id == id }
    guard matches.count == 1, matches[0].title == w.current else { return fail("当前微信聊天已改变，请重新选择。") }
    if let reason = w.replyIssue(app) { return fail(reason) }
    guard let field = editor(in: w) else { return fail("未能确认微信输入框，请按 ⌘O 查看。") }
    guard field.attr("AXValue") as? String == "" else { return fail("微信已有草稿，未覆盖。") }
    let title = w.current
    let before = w.latest(for: title)
    guard !before.isEmpty, w.current == title,
          field.attr("AXValue") as? String == "",
          AXUIElementSetAttributeValue(field,"AXValue" as CFString,message as CFString) == .success else {
        return fail("无法写入微信输入框，请检查微信。")
    }
    Thread.sleep(forTimeInterval: 0.15)
    guard let fresh = WeChatWindow(app), let verified = editor(in: fresh), CFEqual(verified,field),
          verified.attr("AXValue") as? String == message, fresh.current == title,
          let down = CGEvent(keyboardEventSource: nil,virtualKey: 36,keyDown: true),
          let up = CGEvent(keyboardEventSource: nil,virtualKey: 36,keyDown: false) else {
        return fail("未发送，请检查微信草稿和当前会话。")
    }
    down.flags = []
    up.flags = []
    down.postToPid(app.processIdentifier)
    up.postToPid(app.processIdentifier)
    for _ in 0..<12 {
        Thread.sleep(forTimeInterval: 0.12)
        guard fresh.current == title else { break }
        if verified.attr("AXValue") as? String == "" {
            let after = fresh.latest(for: title)
            if after != before && after.last?.contains(message) == true {
                return ChatResult(messages: after, sent: true)
            }
        }
    }
    return ChatResult(notice: "发送状态未确认，请在微信核对，勿重复发送。")
}

// A chat row occupies the entire width in AX. Sample only the avatar columns,
// explicitly excluding other applications and all other windows on the display.
import ScreenCaptureKit

struct EdgePixels {
    let width: Int
    let height: Int
    let pixels: [UInt8]

    init?(_ image: CGImage, width: Int, height: Int) {
        self.width = width
        self.height = height
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        let ok = bytes.withUnsafeMutableBytes { data -> Bool in
            guard let context = CGContext(data: data.baseAddress, width: width, height: height,
                                          bitsPerComponent: 8, bytesPerRow: width * 4,
                                          space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard ok else { return nil }
        pixels = bytes
    }

    // Count rows with a substantial patch different from the edge background.
    func activity(_ y: Int, _ end: Int, right: Bool) -> Int {
        var active = 0
        guard y >= 0, end <= height, end > y else { return 0 }
        for line in y..<end {
            let base = line * width * 4
            let bg = base + (right ? width - 10 : 9) * 4
            var changed = 0
            for x in stride(from: 16, to: width - 3, by: 2) {
                let offset = base + (right ? width - x - 1 : x) * 4
                let delta = abs(Int(pixels[bg]) - Int(pixels[offset]))
                    + abs(Int(pixels[bg+1]) - Int(pixels[offset+1]))
                    + abs(Int(pixels[bg+2]) - Int(pixels[offset+2]))
                if pixels[offset+3] > 200 && delta > 55 { changed += 1 }
            }
            if changed >= 7 { active += 1 }
        }
        return active
    }
}

func classify(_ left: EdgePixels, _ right: EdgePixels, row: CGRect, list: CGRect) -> String {
    let top = Int((row.minY - list.minY).rounded())
    guard top >= 0, row.height >= 20 else { return "unknown" }
    let end = min(top + min(Int(row.height), 60), left.height)
    let l = left.activity(top, end, right: false)
    let r = right.activity(top, end, right: true)
    if l >= 13 && r <= 4 { return "other" }
    if r >= 13 && l <= 4 { return "me" }
    return "unknown"
}

func inferSides(_ w: WeChatWindow, _ app: NSRunningApplication, _ title: String, _ texts: [String]) async -> [String]? {
    guard !texts.isEmpty, !app.isHidden, w.main.attr("AXMinimized") as? Bool == false,
          CGPreflightScreenCaptureAccess() else { return nil }
    let bounds = w.main.bounds
    let list = w.messages.bounds
    let width = 58, height = Int(list.height)
    guard list.width > 200, height > 20, height <= 8000, bounds.contains(list) else { return nil }
    let cells = w.messages.children.filter { $0.text("AXIdentifier") == "chat_bubble_item_view" && !$0.label.isEmpty }.suffix(10)
    guard cells.map({ $0.label }) == texts else { return nil }
    let frames = cells.map { $0.bounds }
    guard let content = try? await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true),
          let display = content.displays.first(where: { $0.frame.contains(list) }) else { return nil }
    let windows = content.windows.filter { $0.owningApplication?.processID == app.processIdentifier && $0.frame.equalTo(bounds) }
    guard windows.count == 1, let window = windows.first else { return nil }
    let filter = SCContentFilter(display: display, including: [window])
    func edge(_ x: CGFloat) async -> EdgePixels? {
        let config = SCStreamConfiguration()
        config.showsCursor = false
        config.sourceRect = CGRect(x: x - display.frame.minX, y: list.minY - display.frame.minY, width: CGFloat(width), height: CGFloat(height))
        config.width = width
        config.height = height
        guard let image = try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config) else { return nil }
        return EdgePixels(image, width: width, height: height)
    }
    guard let left = await edge(list.minX), let right = await edge(list.maxX - CGFloat(width)),
          w.current == title, w.messages.bounds.equalTo(list), w.latest(for: title) == texts,
          cells.map({ $0.bounds }) == frames else { return nil }
    return frames.map { classify(left, right, row: $0, list: list) }
}

func identity(_ app: NSRunningApplication) -> String? {
    app.launchDate.map { "\(app.processIdentifier):\($0.timeIntervalSince1970)" }
}

// Only the user's explicit refresh or send may briefly show a hidden client.
// Never switch contacts to match cached text, and restore visibility on all exits.
@MainActor func whileRevealed(_ request: Request, sending: Bool) async -> ChatResult {
    func blocked(_ reason: String) -> ChatResult { ChatResult(notice: reason, sent: false) }
    guard let app = application, app.isHidden, let instance = identity(app),
          request.ids.last == instance else { return blocked("微信状态变化，请重新输入 wx。") }
    let ax = AXUIElementCreateApplication(app.processIdentifier)
    AXUIElementSetMessagingTimeout(ax, 0.45)
    func restoreHidden() {
        app.hide()
        for _ in 0..<8 {
            RunLoop.current.run(until: Date().addingTimeInterval(0.04))
            if app.isHidden { break }
        }
        if !app.isHidden && !app.isTerminated {
            AXUIElementSetAttributeValue(ax, "AXHidden" as CFString, kCFBooleanTrue)
        }
    }
    defer { restoreHidden() }
    guard reopenExisting(app) else { return blocked("微信窗口不可用，请检查是否已登录。") }
    try? await Task.sleep(nanoseconds: 180_000_000)
    guard let window = WeChatWindow(app) else { return blocked("无法读取微信窗口。") }
    let title = window.current
    let matching = window.entries.filter { $0.title == title }
    guard matching.count == 1, let row = matching.first, !title.isEmpty else {
        return blocked("当前聊天无法唯一确认，请按 ⌘O 查看。")
    }
    if sending {
        guard request.ids.count == 2, request.ids.first == row.id, let message = request.message,
              window.current == title else { return blocked("微信当前聊天已变化，未发送。") }
        var result = reply(row.id, message)
        result.instance = instance
        return result
    }
    let messages = window.latest(for: title)
    guard !messages.isEmpty, window.current == title else { return blocked("暂时没有可读取的消息。") }
    let sides = await inferSides(window, app, title, messages)
    guard window.current == title else { return blocked("当前聊天已变化，请重新刷新。") }
    return ChatResult(chats: [Chat(id: row.id, title: title, subtitle: row.summary)],
                      messages: messages, sides: sides, replyHint: window.replyIssue(app), instance: instance)
}

func result(for id: String?) async -> ChatResult {
    guard let app = application else { return ChatResult(notice: "微信未运行。") }
    let instance = identity(app)
    if app.isHidden {
        return ChatResult(notice: "微信已隐藏 · 回车短暂显示并读取当前聊天", instance: instance, hidden: true)
    }
    guard let window = WeChatWindow(app) else {
        if !AXIsProcessTrusted() {
            return ChatResult(notice: "Allow Spark in System Settings → Privacy & Security → Accessibility.")
        }
        return ChatResult(notice: "请先在本机打开微信聊天窗口。")
    }
    let rows = window.entries
    guard let id else {
        let active = window.current
        let ordered = rows.filter { $0.title == active } + rows.filter { $0.title != active }
        let chats = ordered.map {
            Chat(id: $0.id, title: $0.title, subtitle: ($0.title == active ? "当前聊天 · ↩ 回复 · " : "") + $0.summary)
        }
        return ChatResult(chats: chats, notice: chats.isEmpty ? "No visible chats in WeChat." : nil, instance: instance)
    }
    let matching = rows.filter { $0.id == id }
    guard matching.count == 1, let target = matching.first else {
        return ChatResult(notice: "会话有重名或位置已变化，请重新打开 wx。")
    }
    guard window.current == target.title else {
        return ChatResult(notice: target.summary + "\n\n⌘O 打开这个微信聊天，再回到 Spark 预览并回复。")
    }
    let texts = window.latest(for: target.title)
    let sides = await inferSides(window, app, target.title, texts)
    guard window.current == target.title else { return ChatResult(notice: "聊天已变化，请重新选择。") }
    return ChatResult(messages: texts, notice: texts.isEmpty ? "暂时没有可见消息。" : nil,
                      sides: sides, replyHint: window.replyIssue(app), instance: instance)
}

do {
    switch operation {
    case "list": try emit([Chat]())
    case "refreshHidden", "replyHidden":
        let request = try JSONDecoder().decode(Request.self, from: FileHandle.standardInput.readDataToEndOfFile())
        try emit(await whileRevealed(request, sending: operation == "replyHidden"))
    case "open":
        let request = try JSONDecoder().decode(Request.self, from: FileHandle.standardInput.readDataToEndOfFile())
        guard request.ids.count <= 1 else { exit(1) }
        try emit(jump(request.ids.first ?? ""))
    case "reply":
        let request = try JSONDecoder().decode(Request.self, from: FileHandle.standardInput.readDataToEndOfFile())
        guard request.ids.count == 1, let id = request.ids.first, let message = request.message else { exit(1) }
        try emit(reply(id, message))
    case "contacts": try emit(await result(for: nil))
    case "messages":
        let request = try JSONDecoder().decode(Request.self, from: FileHandle.standardInput.readDataToEndOfFile())
        guard let id = request.ids.first else { exit(1) }
        try emit(await result(for: id))
    default: exit(1)
    }
} catch { exit(1) }
