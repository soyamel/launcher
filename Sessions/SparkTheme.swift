import AppKit

extension NSColor {
    convenience init(sparkRGB value: Int) {
        self.init(srgbRed: CGFloat(value >> 16) / 255, green: CGFloat((value >> 8) & 255) / 255,
                  blue: CGFloat(value & 255) / 255, alpha: 1)
    }
}

struct SparkPalette {
    let background, surface, input, inset, text, muted, accent, border, secondaryAccent: NSColor

    // Extra hues enable the color strip and per-slot headings on vivid themes.
    let spectrum: [NSColor]
    let gradient: NSGradient?
    let selectionGradient: NSGradient?

    init(background: Int, surface: Int, input: Int, inset: Int, text: Int,
         muted: Int, accent: Int, border: Int, secondaryAccent: Int, extra: [Int] = []) {
        self.background = NSColor(sparkRGB: background)
        self.surface = NSColor(sparkRGB: surface)
        self.input = NSColor(sparkRGB: input)
        self.inset = NSColor(sparkRGB: inset)
        self.text = NSColor(sparkRGB: text)
        self.muted = NSColor(sparkRGB: muted)
        self.accent = NSColor(sparkRGB: accent)
        self.border = NSColor(sparkRGB: border)
        self.secondaryAccent = NSColor(sparkRGB: secondaryAccent)
        spectrum = extra.isEmpty ? [] : [self.accent, self.secondaryAccent] + extra.map(NSColor.init(sparkRGB:))
        gradient = spectrum.isEmpty ? nil : NSGradient(colors: spectrum)
        selectionGradient = spectrum.isEmpty ? nil : NSGradient(colors: spectrum.map { $0.withAlphaComponent(0.13) })
    }

    func status(_ state: String?, unread: Bool) -> NSColor {
        switch state {
        case "Need input", "Need approval": return accent
        case "Running": return secondaryAccent
        case "Failed": return SparkTheme.current.isLight ? NSColor(sparkRGB: 0xB02929) : .systemRed
        case "Done":
            if unread { return SparkTheme.current.isLight ? NSColor(sparkRGB: 0x7535AC) : NSColor(sparkRGB: 0xCE9AFF) }
            return SparkTheme.current.isLight ? NSColor(sparkRGB: 0x24703B) : .systemGreen
        default: return muted
        }
    }

    var selection: NSColor { accent.withAlphaComponent(0.13) }

    func drawSelection(in rect: NSRect) {
        let path = NSBezierPath(roundedRect: rect, xRadius: 6, yRadius: 6)
        if let selectionGradient {
            selectionGradient.draw(in: path, angle: 0)
            accent.setFill()
            NSBezierPath(roundedRect: NSRect(x: rect.minX + 1, y: rect.minY + 5, width: 3, height: rect.height - 10),
                         xRadius: 1.5, yRadius: 1.5).fill()
        } else {
            selection.setFill()
            path.fill()
        }
    }

    func drawStrip(in rect: NSRect, flipped: Bool) {
        let y = flipped ? rect.maxY - 3 : rect.minY
        gradient?.draw(in: NSRect(x: rect.minX, y: y, width: rect.width, height: 3), angle: 0)
    }
}

enum SparkTheme: String, CaseIterable, Codable {
    case gruvbox, nord, dracula, paper
    case matrix, amber, cyberpunk, synthwave
    case arcade, inferno, aurora, pop

    var palette: SparkPalette {
        switch self {
        case .gruvbox:
            return SparkPalette(background: 0x282828, surface: 0x32302F, input: 0x3C3836, inset: 0x1D2021,
                                text: 0xEBDBB2, muted: 0xBDAE93, accent: 0xFABD55, border: 0x665C54, secondaryAccent: 0x8ECDBA)
        case .nord:
            return SparkPalette(background: 0x2E3440, surface: 0x373E4D, input: 0x434C5E, inset: 0x242933,
                                text: 0xECEFF4, muted: 0xC0CBDE, accent: 0x88C0D0, border: 0x54617A, secondaryAccent: 0xA3D5A3)
        case .dracula:
            return SparkPalette(background: 0x282A36, surface: 0x323442, input: 0x404356, inset: 0x20212B,
                                text: 0xF8F8F2, muted: 0xC0BDDC, accent: 0xBD93F9, border: 0x62688A, secondaryAccent: 0x8BE9FD)
        case .paper:
            return SparkPalette(background: 0xF7F5F0, surface: 0xFFFFFF, input: 0xEAE7DF, inset: 0xF0EDE6,
                                text: 0x252B36, muted: 0x515966, accent: 0x2054A3, border: 0xBCB9B1, secondaryAccent: 0x006858)
        case .matrix:
            return SparkPalette(background: 0x030D08, surface: 0x081A10, input: 0x0A2918, inset: 0x010703,
                                text: 0x82FF9B, muted: 0x65C48B, accent: 0x20FF60, border: 0x1F6A3B, secondaryAccent: 0xC5FFD1)
        case .amber:
            return SparkPalette(background: 0x160E05, surface: 0x261808, input: 0x382408, inset: 0x0D0904,
                                text: 0xFFD28B, muted: 0xE5A65A, accent: 0xFFAA17, border: 0x885724, secondaryAccent: 0xFFF3BB)
        case .cyberpunk:
            return SparkPalette(background: 0x090B18, surface: 0x13182D, input: 0x1C203E, inset: 0x040612,
                                text: 0xF4FCFF, muted: 0x9CDCE7, accent: 0xFBFF10, border: 0x345E79,
                                secondaryAccent: 0x00F5FF, extra: [0xFF50BA, 0xB6FF50])
        case .synthwave:
            return SparkPalette(background: 0x210E36, surface: 0x311549, input: 0x451860, inset: 0x150A28,
                                text: 0xFFF0FA, muted: 0xE7B4FA, accent: 0xFF63CC, border: 0x8947A5,
                                secondaryAccent: 0x56F9FF, extra: [0xC69BFF, 0xFFB672])
        case .arcade:
            return SparkPalette(background: 0x0D0C20, surface: 0x1A1934, input: 0x242044, inset: 0x08071B,
                                text: 0xFFFAF0, muted: 0xC7C4F5, accent: 0xFF6788, border: 0x514892,
                                secondaryAccent: 0xFFE65C, extra: [0x53FFC5, 0x5DC6FF, 0xBB95FF, 0xFF75EB])
        case .inferno:
            return SparkPalette(background: 0x210809, surface: 0x341011, input: 0x4D1712, inset: 0x150506,
                                text: 0xFFECDD, muted: 0xFFB4A0, accent: 0xFF7557, border: 0x923A27,
                                secondaryAccent: 0xFFC053, extra: [0xFFF28C, 0xFF82AC])
        case .aurora:
            return SparkPalette(background: 0x041724, surface: 0x0A2636, input: 0x0E3543, inset: 0x02111A,
                                text: 0xD9FFFA, muted: 0x95D5D3, accent: 0x55FFBC, border: 0x267076,
                                secondaryAccent: 0x5AE3FF, extra: [0xA7B5FF, 0xF7A6FF])
        case .pop:
            return SparkPalette(background: 0xFFF6DF, surface: 0xFFFCF3, input: 0xFFE89C, inset: 0xFFF1D0,
                                text: 0x211739, muted: 0x625174, accent: 0xB70954, border: 0xAD8191,
                                secondaryAccent: 0x2540CA, extra: [0x006C5D, 0xA33900])
        }
    }

    var index: Int { Self.allCases.firstIndex(of: self)! }
    var isLight: Bool { self == .paper || self == .pop }
    static private(set) var current = SparkTheme.gruvbox
    static private(set) var colors = current.palette

    func activate() {
        Self.current = self
        Self.colors = palette
        NSApp.appearance = NSAppearance(named: isLight ? .aqua : .darkAqua)
    }
}

final class SparkResultRow: NSTableRowView {
    override var interiorBackgroundStyle: NSView.BackgroundStyle { .normal }

    override func drawSelection(in dirtyRect: NSRect) {
        SparkTheme.colors.drawSelection(in: bounds.insetBy(dx: 1, dy: 1))
    }
}

// The sample follows menu highlights without changing the user's saved theme.
final class ThemePreview: NSView {
    var highlightedTheme: SparkTheme? { didSet { needsDisplay = true } }
    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        let colors = highlightedTheme?.palette ?? SparkTheme.colors
        func box(_ rect: NSRect, _ color: NSColor, _ radius: CGFloat) {
            color.setFill()
            NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
        }
        func label(_ text: String, x: CGFloat, y: CGFloat, size: CGFloat, color: NSColor) {
            (text as NSString).draw(at: NSPoint(x: x, y: y), withAttributes: [
                .font: NSFont.monospacedSystemFont(ofSize: size, weight: .regular), .foregroundColor: color
            ])
        }
        box(bounds, colors.background, 12)
        let input = NSRect(x: 14, y: 14, width: bounds.width - 28, height: 42)
        box(input, colors.input, 5)
        colors.drawStrip(in: input, flipped: true)
        label("ss ", x: 26, y: 22, size: 19, color: colors.text)
        box(NSRect(x: 61, y: 23, width: 2, height: 22), colors.accent, 1)
        colors.drawSelection(in: NSRect(x: 14, y: 68, width: bounds.width - 28, height: 54))
        label("Search shortcuts", x: 26, y: 75, size: 15, color: colors.text)
        label("Spark", x: 26, y: 96, size: 12, color: colors.muted)
        label("Running", x: bounds.width - 80, y: 83, size: 12, color: colors.secondaryAccent)
        label("Review window layout", x: 26, y: 135, size: 15, color: colors.text)
        label("Desktop", x: 26, y: 156, size: 12, color: colors.muted)
        label("Need input", x: bounds.width - 102, y: 143, size: 12, color: colors.accent)
    }
}

final class ThemePicker: NSPopUpButton, NSMenuDelegate {
    weak var preview: ThemePreview?
    var selectedTheme: SparkTheme {
        get { theme(for: selectedItem) ?? SparkTheme.current }
        set { selectItem(at: newValue.index) }
    }
    override var acceptsFirstResponder: Bool { true }

    init(frame: NSRect, preview: ThemePreview) {
        self.preview = preview
        super.init(frame: frame, pullsDown: false)
        preferredEdge = .maxY
        for theme in SparkTheme.allCases {
            addItem(withTitle: theme.rawValue.capitalized)
            lastItem?.representedObject = theme.rawValue
            lastItem?.image = Self.swatch(theme.palette)
        }
        menu?.delegate = self
        setAccessibilityLabel("Color theme")
    }
    required init?(coder: NSCoder) { fatalError() }

    private static func swatch(_ colors: SparkPalette) -> NSImage {
        let hues = colors.spectrum.isEmpty ? [colors.accent, colors.secondaryAccent, colors.text] : colors.spectrum
        return NSImage(size: NSSize(width: 44, height: 16), flipped: false) { rect in
            colors.background.setFill()
            NSBezierPath(roundedRect: rect, xRadius: 4, yRadius: 4).fill()
            let step = (rect.width - 8) / CGFloat(hues.count)
            for (i, color) in hues.enumerated() {
                color.setFill()
                NSRect(x: 4 + CGFloat(i) * step, y: 4, width: step, height: 8).fill()
            }
            return true
        }
    }

    private func theme(for item: NSMenuItem?) -> SparkTheme? {
        (item?.representedObject as? String).flatMap(SparkTheme.init(rawValue:))
    }

    func menu(_ menu: NSMenu, willHighlight item: NSMenuItem?) {
        preview?.highlightedTheme = theme(for: item)
    }

    func menuDidClose(_ menu: NSMenu) {
        preview?.highlightedTheme = nil
    }

    override func keyDown(with event: NSEvent) {
        guard event.modifierFlags.intersection([.command, .control, .option]).isEmpty,
              event.keyCode == 125 || event.keyCode == 126 else { super.keyDown(with: event); return }
        let delta = event.keyCode == 125 ? 1 : -1
        selectItem(at: (selectedTheme.index + delta + numberOfItems) % numberOfItems)
        sendAction(action, to: target)
    }
}

extension AppDelegate {
    func addThemeTab(to tabs: NSTabView) {
        let tab = NSTabViewItem(identifier: "theme")
        tab.label = "Theme"
        let view = NSView(frame: NSRect(x: 0, y: 0, width: 440, height: 380))
        let label = NSTextField(labelWithString: "Color theme")
        label.frame = NSRect(x: 16, y: 319, width: 150, height: 20)
        let preview = ThemePreview(frame: NSRect(x: 16, y: 96, width: 402, height: 192))
        let picker = ThemePicker(frame: NSRect(x: 210, y: 314, width: 210, height: 32), preview: preview)
        picker.target = self
        picker.action = #selector(selectTheme(_:))
        configThemePicker = picker
        let hint = NSTextField(labelWithString: "Use ↑ and ↓ to switch themes. Your choice saves automatically.")
        hint.font = .systemFont(ofSize: 12)
        hint.frame = NSRect(x: 16, y: 56, width: 402, height: 20)
        for control in [label, picker, preview, hint] as [NSView] { view.addSubview(control) }
        tab.view = view
        tab.initialFirstResponder = picker
        tabs.addTabViewItem(tab)
    }

    @objc private func selectTheme(_ sender: ThemePicker) {
        let theme = sender.selectedTheme
        guard theme != SparkTheme.current else { return }
        var config = loadConfig()
        config.theme = theme
        do {
            try saveConfig(config)
            applyTheme(theme)
        } catch {
            sender.selectedTheme = SparkTheme.current
            NSAlert(error: error).runModal()
        }
    }

    func applyTheme(_ theme: SparkTheme) {
        theme.activate()
        applyPanelColors()
        let visible = table.rows(in: table.visibleRect)
        if visible.length > 0 {
            table.reloadData(forRowIndexes: IndexSet(integersIn: visible.location..<NSMaxRange(visible)),
                             columnIndexes: IndexSet(integer: 0))
        }
        table.needsDisplay = true
        board.applyTheme()
        for window in [configWindow, snippetEditor, explainWindow, urlEditor].compactMap({ $0 }) {
            applyEditorColors(to: window)
        }
    }

    func applyPanelColors() {
        let colors = SparkTheme.colors
        panel.appearance = NSApp.appearance
        panel.backgroundColor = colors.background.withAlphaComponent(0.98)
        field.needsDisplay = true
        field.textColor = colors.text
        field.backgroundColor = colors.input
        // AppKit may retain the shared editor while the settings window is key.
        if let editor = field.currentEditor() as? NSTextView {
            if let clip = editor.superview as? NSClipView {
                clip.backgroundColor = colors.input
                clip.needsDisplay = true
            }
            editor.backgroundColor = colors.input
            editor.textColor = colors.text
            editor.insertionPointColor = colors.accent
        }
        field.layer?.borderColor = colors.accent.withAlphaComponent(0.6).cgColor
        table.backgroundColor = colors.background
        listScroll.backgroundColor = colors.background
        previewView.textColor = colors.text
        previewView.backgroundColor = colors.inset
        previewScroll.backgroundColor = colors.inset
        previewScroll.layer?.borderColor = colors.accent.cgColor
    }

    // Inactive tab views are detached from the window's view hierarchy.
    func applyEditorColors(to window: NSWindow) {
        let colors = SparkTheme.colors
        window.appearance = NSApp.appearance
        window.backgroundColor = colors.background
        func style(_ view: NSView) {
            for control in view.subviews {
                if let tabs = control as? NSTabView {
                    for tab in tabs.tabViewItems { if let page = tab.view { style(page) } }
                } else if let field = control as? NSTextField {
                    field.textColor = field.isEditable ? colors.text : colors.muted
                    if field.isEditable { field.backgroundColor = colors.input }
                } else if let scroll = control as? NSScrollView, let text = scroll.documentView as? NSTextView {
                    text.textColor = colors.text
                    text.insertionPointColor = colors.accent
                    text.backgroundColor = colors.inset
                    scroll.backgroundColor = colors.inset
                } else if control is ThemePreview || control is LayoutPreview {
                    control.needsDisplay = true
                }
            }
            (view as? TranslationEditor)?.applyColors()
        }
        if let content = window.contentView { style(content) }
    }
}
