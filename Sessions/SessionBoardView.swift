import AppKit

private let amber = NSColor(srgbRed: 0.98, green: 0.74, blue: 0.33, alpha: 1)
private let cream = NSColor(srgbRed: 0.92, green: 0.86, blue: 0.70, alpha: 1)
private let muted = NSColor(srgbRed: 0.74, green: 0.69, blue: 0.6, alpha: 1)

private func label(_ size: CGFloat, _ color: NSColor, bold: Bool = false) -> NSTextField {
    let field = NSTextField(labelWithString: "")
    field.font = .systemFont(ofSize: size, weight: bold ? .semibold : .regular)
    field.textColor = color
    field.lineBreakMode = .byTruncatingTail
    return field
}

final class SessionCard: NSView {
    private let number = label(15, amber, bold: true)
    private let source = label(12, muted)
    private let state = label(12, muted, bold: true)
    private let title = label(17, cream, bold: true)
    private let body = label(14, cream)
    var clicked: (() -> Void)?

    init(index: Int) {
        super.init(frame: .zero)
        number.stringValue = String(index + 1)
        state.alignment = .right
        body.cell?.wraps = true
        body.lineBreakMode = .byWordWrapping
        body.maximumNumberOfLines = 0
        for field in [number, source, state, title, body] { addSubview(field) }
        wantsLayer = true
        layer?.cornerRadius = 12
        layer?.backgroundColor = NSColor(white: 0.19, alpha: 1).cgColor
    }
    required init?(coder: NSCoder) { fatalError() }

    override func hitTest(_ point: NSPoint) -> NSView? { frame.contains(point) ? self : nil }
    override func mouseDown(with event: NSEvent) { clicked?() }

    func highlight(_ selected: Bool) {
        layer?.borderWidth = selected ? 2 : 1
        layer?.borderColor = selected ? amber.cgColor : NSColor(white: 0.32, alpha: 1).cgColor
    }
    func update(title: String, source: String, state: String, text: String) {
        self.title.stringValue = title
        self.source.stringValue = source
        self.state.stringValue = state
        self.state.textColor = state.hasPrefix("Need") ? amber : state.hasPrefix("Running") ? .systemTeal :
            state.hasPrefix("Done") ? .systemGreen : muted
        body.stringValue = text
    }
    override func layout() {
        super.layout()
        let w = bounds.width, h = bounds.height
        let statusWidth = min(155, w * 0.49)
        number.frame = NSRect(x: 15, y: h - 35, width: 20, height: 21)
        source.frame = NSRect(x: 37, y: h - 33, width: max(0, w - statusWidth - 56), height: 18)
        state.frame = NSRect(x: w - statusWidth - 15, y: h - 33, width: statusWidth, height: 18)
        title.frame = NSRect(x: 15, y: h - 65, width: w - 30, height: 24)
        body.frame = NSRect(x: 15, y: 13, width: w - 30, height: max(0, h - 85))
    }
}

final class SessionBoardView: NSView {
    let cards = (0..<4).map { SessionCard(index: $0) }
    let field = NSTextField()
    private let target = label(14, amber, bold: true)
    private let note = label(12, muted)
    private let hint = label(12, muted)
    private let primary = NSButton()
    private let jump = NSButton()
    private var editing = false
    var perform: ((SessionCommand) -> Void)?
    override var acceptsFirstResponder: Bool { true }

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = NSColor(white: 0.15, alpha: 1).cgColor
        for (index, card) in cards.enumerated() {
            card.clicked = { [weak self] in self?.perform?(.slot(index)) }
            addSubview(card)
        }
        field.font = .monospacedSystemFont(ofSize: 17, weight: .regular)
        field.textColor = cream
        field.backgroundColor = NSColor(white: 0.23, alpha: 1)
        field.focusRingType = .none
        field.isBordered = false
        field.drawsBackground = true
        field.cell?.usesSingleLineMode = true
        note.alignment = .right
        for button in [primary, jump] {
            button.bezelStyle = .rounded
            button.target = self
            button.action = #selector(pressed(_:))
        }
        for v in [target, note, hint, field, primary, jump] as [NSView] { addSubview(v) }
    }
    required init?(coder: NSCoder) { fatalError() }

    @objc private func pressed(_ sender: NSButton) {
        if sender === jump { perform?(.open) }
        else { perform?(editing ? .send : .choose) }
    }

    func configure(index: Int, title: String, editing: Bool, canSend: Bool,
                   note: String?, bindings: SessionBindings) {
        self.editing = editing
        target.stringValue = "SS  /  \(index + 1)   " + (title.isEmpty ? "Choose a conversation" : title)
        self.note.stringValue = note ?? ""
        field.isEditable = editing && canSend
        field.placeholderString = editing ? (canSend ? "Reply to \(title)" : "Reply unavailable") : "Select a slot to reply"
        primary.title = editing ? "Send " + bindings.label("send") : "Pin " + bindings.label("choose")
        primary.isEnabled = !editing || (canSend && note != "Sending…")
        jump.title = "Open " + bindings.label("open")
        let keys = (1...4).map { bindings.label((editing ? "slot" : "focus") + String($0)) }.joined(separator: " ")
        hint.stringValue = editing ? "\(keys)  Switch       \(bindings.label("back"))  Overview" :
            "\(keys)  Reply       \(bindings.label("remove"))  Unpin       \(bindings.label("back"))  Close"
        needsLayout = true
    }
    override func layout() {
        super.layout()
        let w = bounds.width, h = bounds.height
        let cw = (w - 42) / 2, ch = (h - 146) / 2
        for (i, card) in cards.enumerated() {
            card.frame = NSRect(x: i % 2 == 0 ? 14 : w - 14 - cw, y: i < 2 ? h - 14 - ch : 14,
                                width: cw, height: ch)
        }
        let width = min(w - 42, 800), x = (w - width) / 2, y = h / 2
        let reserved = min(width / 2, note.intrinsicContentSize.width + 12)
        target.frame = NSRect(x: x, y: y + 22, width: width - reserved, height: 22)
        note.frame = NSRect(x: x + width - reserved, y: y + 22, width: reserved, height: 20)
        field.frame = NSRect(x: x, y: y - 14, width: width - 205, height: 29)
        primary.frame = NSRect(x: x + width - 200, y: y - 17, width: 98, height: 35)
        jump.frame = NSRect(x: x + width - 100, y: y - 17, width: 100, height: 35)
        hint.frame = NSRect(x: x, y: y - 45, width: width, height: 20)
    }
}
