import AppKit

extension Array where Element == SearchApp {
    func layoutApp(_ query: String) -> SearchApp? {
        let key = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !key.isEmpty else { return nil }
        if let direct = first(where: { $0.name.lowercased() == key || $0.bundleID == key }) { return direct }
        let aliases = ["vs code": "visual studio code", "vscode": "visual studio code",
                       "chrome": "google chrome", "iterm2": "iterm", "微信": "wechat", "终端": "terminal"]
        let canonical = aliases[key] ?? key
        if let app = first(where: { $0.name.lowercased() == canonical }) { return app }
        let letters = [Character](canonical)
        let exact = filter { $0.names.contains { $0.letters == letters } }
        if exact.count == 1 { return exact[0] }
        let partial = filter { $0.name.lowercased().contains(canonical) }
        return partial.count == 1 ? partial[0] : nil
    }
}

final class LayoutPreview: NSView {
    var slots = [LayoutSlot]()
    var icons = [String: NSImage]()

    func show(_ layout: LayoutTemplate, apps: [SearchApp]) {
        slots = layout.layout
        icons.removeAll()
        for slot in slots {
            if let app = apps.layoutApp(slot.app) { icons[slot.app] = NSWorkspace.shared.icon(forFile: app.path) }
        }
        let summary = slots.map { "\($0.app)  \(Int($0.w * 100))% × \(Int($0.h * 100))%" }.joined(separator: "，")
        toolTip = summary
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
        setAccessibilityLabel(summary)
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        let colors = SparkTheme.colors
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        paragraph.lineBreakMode = .byTruncatingTail
        func label(_ text: String, in rect: NSRect, secondary: Bool = false) {
            (text as NSString).draw(in: rect, withAttributes: [
                .font: NSFont.systemFont(ofSize: secondary ? 11 : 12, weight: secondary ? .regular : .medium),
                .foregroundColor: secondary ? colors.muted : colors.text, .paragraphStyle: paragraph
            ])
        }
        let displays = Dictionary(grouping: slots) { $0.screen ?? -1 }
        let count = CGFloat(max(displays.count, 1))
        let width = (bounds.width + 8) / count - 8
        guard width > 0 else { return }
        for (index, key) in displays.keys.sorted().enumerated() {
            let caption = key >= 0 || count > 1
            let available = bounds.height - (caption ? 18 : 0)
            let screen = NSScreen.screens.indices.contains(key) ? NSScreen.screens[key] : window?.screen
            let size = screen?.visibleFrame.size ?? NSSize(width: 16, height: 9)
            let scale = min(width / size.width, available / size.height)
            let midX = CGFloat(index) * (width + 8) + width / 2
            let area = NSRect(x: midX - size.width * scale / 2, y: bounds.midY - size.height * scale / 2 + (caption ? 9 : 0),
                              width: size.width * scale, height: size.height * scale)
            if caption {
                label(key < 0 ? "跟随鼠标" : "屏幕 \(key + 1)", in: NSRect(x: area.minX, y: 0, width: area.width, height: 16), secondary: true)
            }
            colors.inset.setFill()
            NSBezierPath(roundedRect: area, xRadius: 9, yRadius: 9).fill()
            for slot in displays[key] ?? [] {
                let rect = slot.frame(in: area).insetBy(dx: 2, dy: 2)
                guard rect.size.width > 2, rect.size.height > 2 else { continue }
                let tile = NSBezierPath(roundedRect: rect, xRadius: 7, yRadius: 7)
                colors.selection.setFill()
                tile.fill()
                colors.accent.withAlphaComponent(0.48).setStroke()
                tile.stroke()
                let icon = icons[slot.app]
                let hasIcon = icon != nil && rect.height >= 46 && rect.width >= 32
                let detail = rect.height >= 76 && rect.width >= 80
                let iconSize: CGFloat = hasIcon ? (detail ? 28 : 21) : 0
                let y = rect.midY + (detail ? 7 : 0) - (hasIcon ? (iconSize + 4) / 2 : 0)
                if hasIcon {
                    icon?.draw(in: NSRect(x: rect.midX - iconSize / 2, y: y + 11, width: iconSize, height: iconSize))
                }
                if rect.width > 12 && rect.height >= 16 {
                    label(slot.app, in: NSRect(x: rect.minX + 4, y: y - 8, width: rect.width - 8, height: 16))
                }
                if detail {
                    let percentage = "\(Int((slot.w * 100).rounded()))% × \(Int((slot.h * 100).rounded()))%"
                    label(percentage, in: NSRect(x: rect.minX, y: y - 24, width: rect.width, height: 15), secondary: true)
                }
            }
        }
    }
}
