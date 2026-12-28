import AppKit

// Mirror the search table's selection without borrowing its field editor.
// NSMenu would start a modal tracking loop and interrupt typing and previews.
final class SessionDropdown: NSScrollView, NSTableViewDataSource, NSTableViewDelegate {
    struct Choice: Equatable {
        let row: Int
        let number: Int?
        let title: String
        let project: String
        let status: String
        let state: String
        let unread: Bool
        var projectColor: NSColor? = nil
    }

    private final class List: NSTableView {
        override var acceptsFirstResponder: Bool { false }
        var clicked: ((Int) -> Void)?
        override func mouseDown(with event: NSEvent) {
            let index = row(at: convert(event.locationInWindow, from: nil))
            if index >= 0 { clicked?(index) }
        }
    }

    private let list = List()
    private var choices: [Choice] = []
    private var highlight = -1
    var choose: ((Int) -> Void)?
    var count: Int { choices.count }

    func row(at point: NSPoint) -> Int? {
        guard !isHidden else { return nil }
        let local = list.convert(point, from: nil)
        guard list.visibleRect.contains(local) else { return nil }
        let i = list.row(at: local)
        return choices.indices.contains(i) ? choices[i].row : nil
    }
    static let step: CGFloat = 34

    init() {
        super.init(frame: .zero)
        isHidden = true
        wantsLayer = true
        layer?.cornerRadius = 9
        layer?.borderWidth = 1
        hasVerticalScroller = true
        autohidesScrollers = true
        list.style = .plain
        list.headerView = nil
        list.intercellSpacing = .zero
        list.rowHeight = Self.step
        list.selectionHighlightStyle = .none
        list.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        list.addTableColumn(NSTableColumn(identifier: .init("choice")))
        list.dataSource = self
        list.delegate = self
        list.clicked = { [weak self] index in
            guard let self, self.choices.indices.contains(index) else { return }
            self.choose?(self.choices[index].row)
        }
        documentView = list
        applyTheme()
    }

    func applyTheme() {
        layer?.borderColor = SparkTheme.colors.border.cgColor
        backgroundColor = SparkTheme.colors.surface
        list.backgroundColor = SparkTheme.colors.surface
        list.reloadData()
    }
    required init?(coder: NSCoder) { fatalError() }

    func replace(_ items: [Choice], selected: Int) {
        if choices != items {
            choices = items
            highlight = -1
            list.reloadData()
        }
        select(selected)
    }

    func select(_ row: Int) {
        let i = choices.firstIndex { $0.row == row } ?? -1
        let previous = highlight
        highlight = i
        for index in [previous, i] where choices.indices.contains(index) {
            (list.view(atColumn: 0, row: index, makeIfNecessary: false) as? ChoiceCell)?.highlight(index == i)
        }
        reveal()
    }

    func reveal() {
        if !isHidden && !choices.isEmpty { list.scrollRowToVisible(max(0, highlight)) }
    }

    func numberOfRows(in tableView: NSTableView) -> Int { count }
    func tableView(_ tableView: NSTableView, viewFor column: NSTableColumn?, row: Int) -> NSView? {
        let identifier = NSUserInterfaceItemIdentifier("session-choice")
        let cell = tableView.makeView(withIdentifier: identifier, owner: self) as? ChoiceCell ?? ChoiceCell()
        cell.identifier = identifier
        cell.configure(choices[row])
        cell.highlight(row == highlight)
        return cell
    }

    private final class ChoiceCell: NSTableCellView {
        private let number = NSTextField(labelWithString: "")
        private let title = NSTextField(labelWithString: "")
        private let project = NSTextField(labelWithString: "")
        private let status = NSTextField(labelWithString: "")
        private var showsPath = false
        private var projectColor: NSColor?

        init() {
            super.init(frame: .zero)
            wantsLayer = true
            for label in [number, title, project, status] {
                label.lineBreakMode = .byTruncatingTail
                label.font = .systemFont(ofSize: 13)
                addSubview(label)
            }
            number.font = .monospacedDigitSystemFont(ofSize: 14, weight: .semibold)
            title.font = .systemFont(ofSize: 15, weight: .medium)
            status.alignment = .right
        }
        required init?(coder: NSCoder) { fatalError() }

        func configure(_ item: Choice) {
            let colors = SparkTheme.colors
            number.textColor = colors.accent
            number.stringValue = item.number.map { "#" + String($0) } ?? String(item.row + 1)
            title.stringValue = item.title
            project.stringValue = item.project
            showsPath = item.number == nil
            projectColor = item.projectColor
            project.textColor = showsPath ? colors.muted : (projectColor ?? colors.muted)
            status.stringValue = item.status
            status.textColor = colors.status(item.state, unread: item.unread)
            toolTip = showsPath ? item.project : item.title
            project.lineBreakMode = showsPath ? .byTruncatingHead : .byTruncatingTail
            needsLayout = true
        }

        func highlight(_ active: Bool) {
            layer?.backgroundColor = active ? SparkTheme.colors.selection.cgColor : nil
            let normal = active ? SparkTheme.colors.accent : SparkTheme.colors.text
            title.textColor = showsPath ? (projectColor ?? normal) : normal
        }

        override func layout() {
            super.layout()
            let w = bounds.width, end = w - 20
            number.frame = NSRect(x: 12, y: 7, width: 60, height: 20)
            let pathWidth = showsPath ? max(140, w - 490) : 140
            title.frame = NSRect(x: 76, y: 7, width: max(0, w - 260 - pathWidth), height: 21)
            project.frame = NSRect(x: w - 170 - pathWidth, y: 7, width: pathWidth, height: 20)
            status.frame = NSRect(x: end - 146, y: 7, width: 146, height: 20)
        }
    }
}
