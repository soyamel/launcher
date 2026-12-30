import AppKit
import Carbon
import ApplicationServices
import CoreServices

struct Item { var title: String; var subtitle: String; var preview: String = ""; var opensApp: Bool = false; var keepsPanelOpen: Bool = false; var session: SessionID? = nil; var projectAction: SessionProjectAction? = nil; var projectTag: SessionProjectTag? = nil; var snippetIndex: Int? = nil; var action: () -> Void }

struct SearchApp: Equatable {
    let name: String
    let path: String
    let names: [SearchName]
    let bundleID: String

    init(name: String, path: String, aliases: [String], bundleID: String) {
        self.name = name
        self.path = path
        self.bundleID = bundleID.lowercased()
        var seen = Set<String>()
        names = ([name] + aliases).compactMap { value in
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, seen.insert(trimmed).inserted else { return nil }
            return SearchName(trimmed)
        }
    }

    // Compare tiers first so usage can only break ties within a tier.
    enum Tier: Comparable {
        case identifier, subsequence, initials, wordPrefix, prefix, exact, remembered
    }
    typealias Score = (tier: Tier, quality: Int)

    func score(_ query: String, letters: [Character]) -> Score? {
        var best: Score?
        for name in names {
            guard let match = name.score(letters) else { continue }
            if let current = best, current >= match { continue }
            best = match
        }
        if let best { return best }
        // Never match across unrelated components of a bundle identifier.
        guard !bundleID.isEmpty else { return nil }
        if bundleID == query { return (.identifier, 50) }
        let parts = bundleID.split(separator: ".")
        guard let last = parts.last else { return nil }
        if last == query { return (.identifier, 40) }
        if parts.contains(Substring(query)) { return (.identifier, 30) }
        if letters.count >= 3, letters.first == last.first, letters.last == last.last {
            var remaining = last[...]
            for letter in letters {
                guard let index = remaining.firstIndex(of: letter) else { return nil }
                remaining = remaining[remaining.index(after: index)...]
            }
            return (.identifier, -last.count)
        }
        return nil
    }
}

struct SearchName: Equatable {
    let letters: [Character]
    let wordStarts: [Int]
    let initials: [Character]

    init(_ name: String) {
        var starts = [Int]()
        var text = [Character]()
        var previous: Character?
        for ch in name {
            if ch.isLetter || ch.isNumber {
                if previous == nil || (previous?.isLowercase == true && ch.isUppercase) {
                    starts.append(text.count)
                }
                previous = ch
            } else {
                previous = nil
            }
            text.append(contentsOf: ch.lowercased())
        }
        letters = text
        wordStarts = starts
        initials = starts.map { text[$0] }
    }

    func score(_ query: [Character]) -> SearchApp.Score? {
        guard query.count <= letters.count else { return nil }
        if letters.starts(with: query) {
            return (letters.count == query.count ? .exact : .prefix, -letters.count)
        }
        for start in wordStarts where start > 0 && letters[start...].starts(with: query) {
            return (.wordPrefix, -letters.count)
        }
        if initials.starts(with: query) { return (.initials, -letters.count) }

        var next = 0
        var quality = -letters.count
        var previous = -2
        for (index, ch) in letters.enumerated() where ch == query[next] {
            if index == previous + 1 { quality += 15 }
            if wordStarts.contains(index) { quality += 20 }
            previous = index
            next += 1
            if next == query.count {
                if letters.first == query.first && letters.last == query.last { quality += 25 }
                return (.subsequence, quality)
            }
        }
        return nil
    }
}

// AppKit resizes the existing field editor when ss p changes the bar height.
// Reapply the centered inset without replacing the editor or its selection.
private final class SearchBarField: NSTextField {
    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        SparkTheme.colors.drawStrip(in: bounds, flipped: isFlipped)
    }

    override func layout() {
        super.layout()
        guard let editor = currentEditor() as? NSTextView,
              let clip = editor.superview as? NSClipView, clip.superview === self,
              let rect = cell?.drawingRect(forBounds: bounds) else { return }
        if clip.frame.size != rect.size || abs(clip.frame.midY - rect.midY) > 0.5 {
            clip.frame = rect
        }
        if editor.frame.height != rect.height { editor.frame.size.height = rect.height }
    }
}

// Keep the full search bar clickable, with one centered line for both
// the placeholder and AppKit's shared field editor.
private final class SearchBarCell: NSTextFieldCell {
    override func drawingRect(forBounds bounds: NSRect) -> NSRect {
        var rect = super.drawingRect(forBounds: bounds)
        guard let font else { return rect }
        let height = min(rect.height, ceil(NSLayoutManager().defaultLineHeight(for: font)))
        rect.origin.y = bounds.midY - height / 2
        rect.size.height = height
        return rect
    }

    override func select(withFrame frame: NSRect, in view: NSView, editor: NSText,
                         delegate: Any?, start: Int, length: Int) {
        super.select(withFrame: drawingRect(forBounds: frame), in: view, editor: editor,
                     delegate: delegate, start: start, length: length)
    }

    override func edit(withFrame frame: NSRect, in view: NSView, editor: NSText,
                       delegate: Any?, event: NSEvent?) {
        super.edit(withFrame: drawingRect(forBounds: frame), in: view, editor: editor,
                   delegate: delegate, event: event)
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate, NSTextFieldDelegate, NSTableViewDataSource, NSTableViewDelegate, NSWindowDelegate, NSTextViewDelegate {
    func windowDidResignKey(_ notification: Notification) {
        if panel.isVisible { hidePanel() }
    }
    private var terminal: QuickTerminal?
    var panel: NSPanel!
    var field: NSTextField!
    var table: NSTableView!
    var listScroll: NSScrollView!
    var previewScroll: NSScrollView!
    var previewView: NSTextView!
    private var queryGeneration: UInt64 = 0
    private var gatheringFiles = false
    private var selectionConsumed = false
    var items: [Item] = [] {
        didSet { displayedAppQuery = nil; selectionConsumed = false }
    }
    private var displayedAppQuery: String?
    private var scanningApps = false
    private var refreshPending = false
    private var indexedApps: [SearchApp] = []
    private var apps: [SearchApp] = []
    private var runningPaths = Set<String>()
    private lazy var appChoices = UserDefaults.standard.dictionary(forKey: "appChoices") as? [String: String] ?? [:]
    var hotKeyRef: EventHotKeyRef?
    var translationSession: URLSession = .shared
    var translateTask: Task<Void, Never>?
    var lastQuery = ""
    private var commandTap = CommandTap()
    var translateCache: [String: String] = [:]
    var translationProfile: TranslationSettings?
    var chromeTabsApp: NSRunningApplication?
    var chromeTabsCache: [(win: Int, tab: Int, title: String, url: String)] = []
    var chromeTabsCacheAt: Date?
    var chromeTabsError = ""
    var chromeTabsLoading = false
    var eventTap: CFMachPort?
    var previousInputSourceID: String?
    private var panelGeneration = 0
    var previousApp: NSRunningApplication?
    var snippetHotKeyRef: EventHotKeyRef?
    var captureHotKeyRef: EventHotKeyRef?
    var explainHotKeyRef: EventHotKeyRef?
    var clipboardHistory: [String] = []
    var coffeeProcess: Process?
    var coffeeUntil: Date?
    var urlEditor: NSWindow?
    var urlParamFields: [(key: String, field: NSTextField)] = []
    var urlEditorComponents: URLComponents?
    var pasteQueue: [String] = []
    var usageCounts: [String: Int] {
        get { UserDefaults.standard.dictionary(forKey: "usageCounts") as? [String: Int] ?? [:] }
        set { UserDefaults.standard.set(newValue, forKey: "usageCounts") }
    }
    // Data lives in Application Support; migrates (copy, never move)
    // from the old repo folder on first run, falls back if copy fails.
    var dataDir: String {
        let fm = FileManager.default
        let dir = NSHomeDirectory() + "/Library/Application Support/Launcher"
        try? fm.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let old = NSHomeDirectory() + "/Desktop/repo/launcher"
        for name in ["config.json", "snippets.json", "snippets-trash.json",
                     "notes.json", "notes-trash.json", "ai-history.json",
                     "layouts.json", "agent-status.json"] {
            let dst = dir + "/" + name
            let src = old + "/" + name
            if !fm.fileExists(atPath: dst) && fm.fileExists(atPath: src) {
                try? fm.copyItem(atPath: src, toPath: dst)
            }
        }
        return fm.isWritableFile(atPath: dir) ? dir : old
    }
    func dataPath(_ name: String) -> String { dataDir + "/" + name }

    func recordUse(_ path: String, query: String) {
        var counts = usageCounts
        counts[path, default: 0] += 1
        usageCounts = counts
        if !query.isEmpty, appChoices[query] != path {
            appChoices[query] = path
            UserDefaults.standard.set(appChoices, forKey: "appChoices")
        }
    }
    var pasteQueueIndex = 0
    var lastChangeCount = NSPasteboard.general.changeCount
    var bookmarks: [(title: String, url: String)] = []
    var bookmarksMTime: Date?
    var flagsHandler: ((NSEvent) -> Void)?

    private var monitors: [Any] = []
    private var updateTimer: Timer?
    private var clipboardTimer: Timer?

    private func observeLocal(_ events: NSEvent.EventTypeMask, handler: @escaping (NSEvent) -> NSEvent?) {
        if let token = NSEvent.addLocalMonitorForEvents(matching: events, handler: handler) { monitors.append(token) }
    }

    private func observeGlobal(_ events: NSEvent.EventTypeMask, handler: @escaping (NSEvent) -> Void) {
        if let token = NSEvent.addGlobalMonitorForEvents(matching: events, handler: handler) { monitors.append(token) }
    }

    func applicationWillTerminate(_ notification: Notification) {
        for token in monitors { NSEvent.removeMonitor(token) }
        monitors.removeAll()
        updateTimer?.invalidate()
        clipboardTimer?.invalidate()
        if let eventTap { CFMachPortInvalidate(eventTap) }
        for hotKey in [hotKeyRef, snippetHotKeyRef, captureHotKeyRef, explainHotKeyRef].compactMap({ $0 }) {
            UnregisterEventHotKey(hotKey)
        }
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        translateTask?.cancel()
        board.hide()
    }

    func applicationDidFinishLaunching(_ n: Notification) {
        NSApp.setActivationPolicy(.accessory)
        // Edit menu so Cmd+A/C/V/X work in the search field
        let editMenu = NSMenu(title: "Edit")
        editMenu.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        editMenu.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "Z")
        editMenu.addItem(NSMenuItem.separator())
        editMenu.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        let editItem = NSMenuItem()
        editItem.submenu = editMenu
        let mainMenu = NSMenu()
        mainMenu.addItem(editItem)
        NSApp.mainMenu = mainMenu
        observeGlobal(.keyDown) { [weak self] event in
            guard let self, self.configWindow?.isVisible == true,
                  event.modifierFlags.contains(.command),
                  [30, 33].contains(event.keyCode)
                    || ["[", "]", "{", "}"].contains(event.charactersIgnoringModifiers ?? ""),
                  let tabs = self.configTabs else { return }
            DispatchQueue.main.async {
                let count = tabs.numberOfTabViewItems
                let cur = tabs.selectedTabViewItem.map { tabs.indexOfTabViewItem($0) } ?? 0
                let prev = event.keyCode == 33
                    || ["[", "{"].contains(event.charactersIgnoringModifiers ?? "")
                let next = prev ? (cur - 1 + count) % count : (cur + 1) % count
                tabs.selectTabViewItem(at: next)
            }
        }
        let config = loadConfig()
        config.theme.activate()
        indexedApps = Self.scanApps(folders: config.appFolders, usedPaths: Array(usageCounts.keys))
        updateRunningApps()
        for name in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification] {
            NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(runningAppsChanged(_:)),
                                                              name: name, object: nil)
        }
        startClipboardWatcher()
        startAutoUpdateWatcher()
        buildPanel()
        registerHotKey()
        observeLocal(.keyDown) { [weak self] event in
            guard let self else { return event }
            if self.configWindow?.isVisible == true,
               event.modifierFlags.contains(.command) || event.modifierFlags.contains(.control),
               [30, 33].contains(event.keyCode)
                 || ["[", "]", "{", "}"].contains(event.charactersIgnoringModifiers ?? ""),
               let tabs = self.configTabs {
                let count = tabs.numberOfTabViewItems
                let cur = tabs.selectedTabViewItem.map { tabs.indexOfTabViewItem($0) } ?? 0
                let prev = event.keyCode == 33
                    || ["[", "{"].contains(event.charactersIgnoringModifiers ?? "")
                let next = prev ? (cur - 1 + count) % count : (cur + 1) % count
                tabs.selectTabViewItem(at: next)
                return nil
            }
            if event.keyCode == 53, self.configWindow?.isKeyWindow == true {
                self.persistConfig()
                self.configWindow?.orderOut(nil)
                self.restorePreviousApp()
                return nil
            }
            if event.keyCode == 53, self.explainWindow?.isKeyWindow == true {
                self.explainWindow?.orderOut(nil)
                self.restorePreviousApp()
                return nil
            }
            if self.snippetEditor?.isKeyWindow == true && event.keyCode == 53 {
                let title = (self.snippetTitleField?.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                // An untitled draft has no row on disk. Its placeholder index may
                // point at a completely unrelated saved snippet.
                guard self.finishSnippetEditing() else { return nil }
                if title.isEmpty { return nil }
                // Duplicate title warning: overwrite the old one or go back and rename.
                let list = self.loadSnippets()
                let dupes = list.indices.filter {
                    $0 != self.editingSnippetIndex &&
                    list[$0].name.trimmingCharacters(in: .whitespaces).lowercased() == title.lowercased()
                }
                if !dupes.isEmpty {
                    let alert = NSAlert()
                    alert.messageText = "Snippet 标题重名：「\(title)」"
                    alert.informativeText = "已经有一条同名的 snippet。覆盖旧的，还是回去改标题？"
                    alert.addButton(withTitle: "覆盖旧的")
                    alert.addButton(withTitle: "改标题")
                    NSApp.activate(ignoringOtherApps: true)
                    if alert.runModal() == .alertFirstButtonReturn {
                        var cleaned = list
                        for i in dupes.sorted(by: >) { cleaned.remove(at: i) }
                        guard self.saveSnippets(cleaned) else { return nil }
                        self.snippetEditor?.orderOut(nil)
                        self.restorePreviousApp()
                    } else {
                        self.snippetEditor?.makeFirstResponder(self.snippetTitleField)
                        self.snippetTitleField?.selectText(nil)
                    }
                    return nil
                }
                self.snippetEditor?.orderOut(nil)
                self.restorePreviousApp()
                return nil
            }
            if event.isARepeat, event.keyCode == 51, event.modifierFlags.contains([.command, .shift]),
               event.window === self.panel { return nil }
            if event.modifierFlags.contains([.command, .shift]) && event.keyCode == 51,
               self.panel.isKeyWindow, self.displayedAppQuery == nil, !self.snippetMode,
               self.lastQuery == "ai" || self.lastQuery == "/ai" {
                self.deleteSelectedAIEntry()
                return nil
            }
            guard self.snippetMode else { return event }
            if event.modifierFlags.contains(.command) && event.charactersIgnoringModifiers == "n" {
                self.openSnippetEditor(index: nil); return nil
            }
            if event.modifierFlags.contains([.command, .shift]) && event.keyCode == 51 { // Cmd+Delete
                if self.panel.isKeyWindow { self.deleteSelectedSnippet() }
                return nil
            }
            if event.modifierFlags.contains(.command) && event.charactersIgnoringModifiers == "e" {
                if self.panel.isKeyWindow, let index = self.selectedSnippetIndex {
                    self.openSnippetEditor(index: index)
                }
                return nil
            }
            if event.keyCode == 53 { // Esc in editor handled by window close; list Esc hides
                return event
            }
            return event
        }
    }

    // Include regular apps launched directly from a project, even before a disk scan completes.
    private func updateRunningApps() {
        let indexed = Set(indexedApps.map(\.path))
        var extra = [SearchApp]()
        runningPaths.removeAll(keepingCapacity: true)
        for app in NSWorkspace.shared.runningApplications where app.activationPolicy == .regular && !app.isTerminated {
            guard let url = app.bundleURL, url.pathExtension.lowercased() == "app",
                  runningPaths.insert(url.path).inserted, !indexed.contains(url.path) else { continue }
            let file = url.deletingPathExtension().lastPathComponent
            extra.append(SearchApp(name: app.localizedName ?? file, path: url.path,
                                   aliases: [file], bundleID: app.bundleIdentifier ?? ""))
        }
        apps = indexedApps + extra.sorted { $0.name < $1.name }
    }

    @objc private func runningAppsChanged(_ note: Notification) {
        guard panel?.isVisible == true else { return }
        updateRunningApps()
        refreshVisibleAppResults()
    }

    private func refreshVisibleAppResults() {
        guard panel.isVisible, let query = displayedAppQuery else { return }
        let row = table.selectedRow
        let selected = items.indices.contains(row) ? items[row] : nil
        showAppResults(query, preserving: selected)
    }

    private func refreshApps() {
        if scanningApps {
            refreshPending = true
            return
        }
        scanningApps = true
        let folders = loadConfig().appFolders
        let usedPaths = Array(usageCounts.keys)
        DispatchQueue.global(qos: .userInitiated).async {
            let updated = AppDelegate.scanApps(folders: folders, usedPaths: usedPaths)
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.scanningApps = false
                if self.refreshPending {
                    self.refreshPending = false
                    self.refreshApps()
                    return
                }
                guard updated != self.indexedApps else { return }
                self.indexedApps = updated
                self.updateRunningApps()
                self.refreshVisibleAppResults()
            }
        }
    }

    nonisolated static func scanApps(folders: [String], usedPaths: [String] = []) -> [SearchApp] {
        let fm = FileManager.default
        let metadataKeys = [kMDItemKeywords as String, "kMDItemAlternateNames"]
        var apps = [SearchApp]()
        var seen = Set<String>()
        for folder in folders {
            let dir = NSString(string: folder).expandingTildeInPath
            guard let files = try? fm.contentsOfDirectory(atPath: dir) else { continue }
            for file in files where file.hasSuffix(".app") {
                if dir.hasSuffix("CoreServices") && file != "Finder.app" { continue }
                let name = String(file.dropLast(4))
                guard seen.insert(name.lowercased()).inserted else { continue }
                let path = dir + "/" + file
                var aliases = [String]()
                var bundleID = ""
                if let bundle = Bundle(path: path) {
                    let keys = ["CFBundleDisplayName", "CFBundleName"]
                    bundleID = bundle.bundleIdentifier ?? ""
                    for key in keys {
                        if let value = bundle.infoDictionary?[key] as? String { aliases.append(value) }
                        if let value = bundle.object(forInfoDictionaryKey: key) as? String { aliases.append(value) }
                    }
                    // Index English and Chinese names even when macOS uses another language.
                    for language in bundle.localizations {
                        let code = language.prefix { $0 != "-" && $0 != "_" }
                        guard code == "zh" || code == "en",
                              let url = bundle.url(forResource: "InfoPlist", withExtension: "strings",
                                                   subdirectory: nil, localization: language),
                              let data = try? Data(contentsOf: url),
                              let info = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
                        else { continue }
                        aliases += keys.compactMap { info[$0] as? String }
                    }
                }
                if let item = MDItemCreate(nil, path as CFString),
                   let metadata = MDItemCopyAttributes(item, metadataKeys as CFArray) as? [String: Any] {
                    for key in metadataKeys {
                        if let values = metadata[key] as? [String] { aliases += values }
                    }
                }
                apps.append(SearchApp(name: name, path: path, aliases: aliases, bundleID: bundleID))
            }
        }
        // Reuse existing launch history for local builds without crawling source directories.
        let indexed = Set(apps.map(\.path))
        for path in usedPaths where !indexed.contains(path) && path.hasSuffix(".app") {
            guard path.hasPrefix("/"), !path.hasPrefix("/Volumes/"), !path.contains("/.Trash/"),
                  !path.contains("/AppTranslocation/"), let bundle = Bundle(path: path),
                  let executable = bundle.executablePath, fm.isExecutableFile(atPath: executable) else { continue }
            let aliases = ["CFBundleDisplayName", "CFBundleName"].compactMap { bundle.object(forInfoDictionaryKey: $0) as? String }
            apps.append(SearchApp(name: URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent,
                                  path: path, aliases: aliases, bundleID: bundle.bundleIdentifier ?? ""))
        }
        return apps.sorted { $0.name.lowercased() < $1.name.lowercased() }
    }

    private func makeSearchPanel() -> NSPanel {
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 640, height: 420),
                            styleMask: [.titled, .fullSizeContentView], backing: .buffered, defer: false)
        panel.titlebarAppearsTransparent = true
        panel.titleVisibility = .hidden
        panel.isFloatingPanel = true
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        panel.hidesOnDeactivate = false
        panel.isMovableByWindowBackground = true
        panel.acceptsMouseMovedEvents = true
        panel.delegate = self
        return panel
    }

    func buildPanel() {
        panel = makeSearchPanel()
        field = SearchBarField(frame: NSRect(x: 16, y: 356, width: 608, height: 48))
        field.cell = SearchBarCell(textCell: "")
        field.isEditable = true
        field.usesSingleLineMode = true
        field.cell?.isScrollable = true
        field.font = NSFont.monospacedSystemFont(ofSize: 24, weight: .regular)
        field.isBordered = false
        field.drawsBackground = true
        field.placeholderString = "Search"
        field.delegate = self
        field.focusRingType = .none
        field.wantsLayer = true
        panel.contentView?.addSubview(field)

        let scroll = NSScrollView(frame: NSRect(x: 16, y: 16, width: 608, height: 328))
        table = NSTableView(frame: scroll.bounds)
        let col = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("main"))
        col.width = 600
        table.addTableColumn(col)
        table.headerView = nil
        table.dataSource = self
        table.delegate = self
        table.rowHeight = 44
        scroll.drawsBackground = true
        table.target = self
        table.doubleAction = #selector(activateSelected)
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        panel.contentView?.addSubview(scroll)
        listScroll = scroll
        previewScroll = NSScrollView(frame: NSRect(x: 640, y: 16, width: 324, height: 328))
        previewView = NSTextView(frame: previewScroll.bounds)
        previewView.isEditable = false
        previewView.font = NSFont.monospacedSystemFont(ofSize: 13, weight: .regular)
        previewView.textContainerInset = NSSize(width: 10, height: 10)
        previewScroll.documentView = previewView
        previewScroll.hasVerticalScroller = true
        previewScroll.isHidden = true
        panel.contentView?.addSubview(previewScroll)
        applyPanelColors()
        observeLocal([.mouseMoved, .leftMouseDown]) { [weak self] event in
            guard let self, event.window === self.panel, self.board.sidebar.superview != nil else { return event }
            if event.type == .leftMouseDown { self.board.sidebar.cancelHover(); return event }
            guard self.projectPrompt == nil, !self.board.reader.visible, !self.board.editing,
                  event.deltaX != 0 || event.deltaY != 0 else { return event }
            let location = event.locationInWindow
            self.board.sidebar.scheduleHover { [weak self] in
                guard let self, self.panel.isVisible else { return }
                if self.board.visible || self.board.live.visible {
                    self.board.hover(at: location)
                } else if self.board.sidebar.inList {
                    let point = self.table.convert(location, from: nil)
                    let row = self.table.row(at: point)
                    if self.table.visibleRect.contains(point), row != self.table.selectedRow,
                       self.items.indices.contains(row), self.items[row].session != nil {
                        self.table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
                    }
                }
            }
            return event
        }
        observeLocal(.keyDown) { [weak self] event in
            guard let self, self.panel.isVisible else { return event }
            self.cancelCommandTap()
            if event.window === self.panel, event.isARepeat, [36, 76].contains(event.keyCode),
               self.field.currentEditor() === self.panel.firstResponder { return nil }
            if let terminal = self.terminal, !terminal.isHidden, event.window === self.panel {
                let consumed = terminal.handle(event) {
                    terminal.removeFromSuperview()
                    self.terminal = nil
                    self.hidePanel()
                }
                return consumed ? nil : event
            }
            self.board.sidebar.cancelHover()
            if self.chatReader.handle(event) { return nil }
            if self.handleSessionKey(event) { return nil }
            if self.board.visible { return event }
            guard event.window === self.panel, self.previewScroll?.isHidden == false else { return event }
            // The read-only answer bypasses the search field's cancelOperation.
            if event.keyCode == kVK_Escape, self.panel.firstResponder === self.previewView {
                self.hidePanel()
                return nil
            }
            if event.keyCode == kVK_Tab {
                if self.panel.firstResponder === self.previewView {
                    self.panel.makeFirstResponder(self.field)
                } else {
                    self.panel.makeFirstResponder(self.previewView)
                }
                self.refreshFocusHint()
                return nil
            }
            return event
        }
        update(query: "")
    }

    func registerHotKey() {
        // Double-tap Command to return to the command bar. Needs Accessibility permission
        // (System Settings > Privacy & Security > Accessibility) for the
        // global monitor to receive events while other apps are active.
        let handler: (NSEvent) -> Void = { [weak self] event in
            guard let self else { return }
            let flags = event.modifierFlags
            if self.commandTap.flags(at: event.timestamp, command: flags.contains(.command),
                                     otherModifiers: !flags.intersection([.shift, .option, .control]).isEmpty) {
                DispatchQueue.main.async { self.handleDoubleCommand() }
            }
        }
        flagsHandler = handler
        // Ask for Accessibility permission if not granted yet
        let opts = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(opts)
        observeGlobal(.flagsChanged, handler: handler)
        // CGEventTap as a second, lower-level path for flagsChanged
        let tapCallback: CGEventTapCallBack = { _, _, event, userData in
            let me = Unmanaged<AppDelegate>.fromOpaque(userData!).takeUnretainedValue()
            if let nsEvent = NSEvent(cgEvent: event) {
                DispatchQueue.main.async { me.handleFlags(nsEvent) }
            }
            return Unmanaged.passUnretained(event)
        }
        if let tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap,
                                       options: .listenOnly,
                                       eventsOfInterest: CGEventMask(1 << CGEventType.flagsChanged.rawValue),
                                       callback: tapCallback,
                                       userInfo: Unmanaged.passUnretained(self).toOpaque()) {
            let src = CFMachPortCreateRunLoopSource(nil, tap, 0)
            CFRunLoopAddSource(CFRunLoopGetMain(), src, .commonModes)
            CGEvent.tapEnable(tap: tap, enable: true)
            eventTap = tap
        }
        // Fallback hotkey: Control + Option + Space (no permission needed)
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, event, userData -> OSStatus in
            let me = Unmanaged<AppDelegate>.fromOpaque(userData!).takeUnretainedValue()
            var hkID = EventHotKeyID()
            GetEventParameter(event, EventParamName(kEventParamDirectObject),
                              EventParamType(typeEventHotKeyID), nil,
                              MemoryLayout<EventHotKeyID>.size, nil, &hkID)
            DispatchQueue.main.async {
                if hkID.id == 2 { me.toggleSnippetPanel() } else if hkID.id == 3 { me.captureSelectionAsSnippet() } else if hkID.id == 4 { me.explainSelection() } else { me.togglePanel() }
            }
            return noErr
        }, 1, &spec, Unmanaged.passUnretained(self).toOpaque(), nil)
        let hid = EventHotKeyID(signature: OSType(0x4C4E4348), id: 1)
        RegisterEventHotKey(UInt32(kVK_ANSI_L), UInt32(controlKey | optionKey), hid,
                            GetApplicationEventTarget(), 0, &hotKeyRef)
        // Snippet mode: Control+Y (his SnippetsLab habit)
        let hid2 = EventHotKeyID(signature: OSType(0x4C4E4348), id: 2)
        RegisterEventHotKey(UInt32(kVK_ANSI_Y), UInt32(controlKey), hid2,
                            GetApplicationEventTarget(), 0, &snippetHotKeyRef)
        let hid3 = EventHotKeyID(signature: OSType(0x4C4E4348), id: 3)
        RegisterEventHotKey(UInt32(kVK_ANSI_Y), UInt32(controlKey | shiftKey), hid3,
                            GetApplicationEventTarget(), 0, &captureHotKeyRef)
        let hid4 = EventHotKeyID(signature: OSType(0x4C4E4348), id: 4)
        RegisterEventHotKey(UInt32(kVK_ANSI_E), UInt32(controlKey | shiftKey), hid4,
                            GetApplicationEventTarget(), 0, &explainHotKeyRef)
        observeLocal(.flagsChanged) { event in
            handler(event)
            return event
        }
        // Any real key press between taps cancels the double-tap
        // (e.g. two quick Cmd+V must not summon the panel).
        observeGlobal(.keyDown) { [weak self] _ in
            self?.cancelCommandTap()
        }
    }

    func cancelCommandTap() {
        commandTap.cancel()
    }


    // Auto-update: watch the source file; when it changes, rebuild + relaunch
    // so small tweaks need no manual compile/sign/restart.
    var lastSourceMTime: Date?
    private var autoUpdate: Process?
    func startAutoUpdateWatcher() {
        let src = NSHomeDirectory() + "/Desktop/repo/launcher/Launcher.swift"
        lastSourceMTime = (try? FileManager.default.attributesOfItem(atPath: src))?[.modificationDate] as? Date
        updateTimer?.invalidate()
        updateTimer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
            // Leave a newer mtime pending while the current build finishes.
            guard let self, self.autoUpdate?.isRunning != true else { return }
            let mtime = (try? FileManager.default.attributesOfItem(atPath: src))?[.modificationDate] as? Date
            guard let mtime, let last = self.lastSourceMTime, mtime > last else { return }
            self.lastSourceMTime = mtime
            let script = NSHomeDirectory() + "/Desktop/repo/launcher/install.command"
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/bin/bash")
            p.arguments = [script]
            p.terminationHandler = { [weak self] finished in
                DispatchQueue.main.async {
                    if self?.autoUpdate === finished { self?.autoUpdate = nil }
                }
            }
            p.environment = ProcessInfo.processInfo.environment.merging(["LAUNCHER_AUTO_UPDATE": "1"]) { $1 }
            do {
                try p.run()
                self.autoUpdate = p
            } catch {
                NSLog("Spark update failed to start: %@", error.localizedDescription)
            }
        }
    }

    func handleFlags(_ event: NSEvent) { flagsHandler?(event) }

    // AppKit can report a key, visible panel while WindowServer has no
    // onscreen surface for it. Query only our own window, never its contents.
    private func panelIsPresented() -> Bool {
        guard panel.isVisible, panel.isOnActiveSpace, panel.windowNumber > 0,
              NSScreen.screens.contains(where: { $0.frame.intersects(panel.frame) }) else { return false }
        let id = CGWindowID(panel.windowNumber)
        guard let rows = CGWindowListCopyWindowInfo(.optionIncludingWindow, id) as? [[String: Any]]
        else { return panel.occlusionState.contains(.visible) }
        return rows.first?[kCGWindowIsOnscreen as String] as? Bool == true
    }

    // Keep the controls, query and results. Rebuilding the shell must not
    // re-register event monitors or re-run the user's current command.
    private func recoverSearchPanel() {
        guard let old = panel, let content = old.contentView else { return }
        let selection = field.currentEditor()?.selectedRange
        let responder = old.firstResponder
        old.delegate = nil
        old.orderOut(nil)
        // Session views keep references to their host while mounted.
        if !board.visible && !board.live.visible && !board.sidebar.inList && projectPrompt == nil {
            old.contentView = nil
            panel = makeSearchPanel()
            panel.setFrame(old.frame, display: false)
            panel.contentView = content
            old.close()
            applyPanelColors()
        } else {
            old.delegate = self
        }
        centerSearchPanel()
        panel.orderFrontRegardless()
        panel.makeKeyAndOrderFront(nil)
        if let selection {
            panel.makeFirstResponder(field)
            field.currentEditor()?.selectedRange = selection
        } else if let view = responder as? NSView, view.window === panel {
            panel.makeFirstResponder(view)
        } else if let terminal, !terminal.isHidden {
            terminal.focus()
        } else {
            panel.makeFirstResponder(field)
        }
    }

    private func presentPanel() {
        if NSApp.isHidden { NSApp.unhide(nil) }
        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
        // Let AppKit finish its opening animation. Never reopen after Escape,
        // an intentional app switch, or another invocation.
        let generation = panelGeneration
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self, weak window = panel] in
            guard let self, let window, window === self.panel, generation == self.panelGeneration,
                  NSApp.isActive, window.isVisible, window.isKeyWindow,
                  (window.firstResponder as? NSTextView)?.hasMarkedText() != true,
                  !self.panelIsPresented() else { return }
            self.recoverSearchPanel()
        }
    }

    func togglePanel() {
        if !panel.isVisible { showPanel() }
        else if !panelIsPresented() { recoverSearchPanel() }
        else { hidePanel() }
    }

    // The shared field can be visible behind an overlay, or be a reply box.
    // Classify by the active view, never by the text currently in the field.
    private var primaryInputPurpose: SparkInputPurpose {
        if projectPrompt != nil { return .form }
        if terminal?.isHidden == false { return .output }
        if board.reader.visible { return .reader }
        if board.visible || board.sidebar.composing || !field.isEnabled { return .reply }
        return .command
    }

    private func handleDoubleCommand() {
        guard panel.isVisible else { showPanel(); return }
        guard (panel.firstResponder as? NSTextView)?.hasMarkedText() != true else { return }
        guard panelIsPresented() else { recoverSearchPanel(); return }
        guard panel.isKeyWindow else { return }
        let focused = panel.firstResponder === field || field.currentEditor() != nil
        let editable = field.isEditable && field.isEnabled && !field.isHiddenOrHasHiddenAncestor
        switch primaryInputPurpose.doubleCommand(focused: focused, editable: editable) {
        case .ignore: return
        case .hide: hidePanel()
        case .focus:
            board.sidebar.cancelHover()
            if board.sidebar.focused { board.sidebar.leave() }
            if field.currentEditor() == nil { panel.makeFirstResponder(field) }
            if !previewScroll.isHidden { refreshFocusHint() }
        }
    }

    // MARK: - Config & AI small functions
    struct SparkConfig: Codable {
        var apiKey = ""
        var model = "gemini-3.5-flash-lite"
        var systemPrompt = "You are a small helper. Output only the requested code or text, no explanation, no markdown fences."
        var appFolders: [String] = ["/Applications", "/System/Applications", "~/Applications",
                                    "/System/Applications/Utilities", "/Applications/Utilities",
                                    "/System/Library/CoreServices"]
        var theme: SparkTheme = .gruvbox
        var translation = TranslationSettings()
        enum CodingKeys: String, CodingKey { case apiKey, model, systemPrompt, appFolders, theme, translation }
        init() {}
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            theme = (try? c.decode(SparkTheme.self, forKey: .theme)) ?? .gruvbox
            translation = (try? c.decode(TranslationSettings.self, forKey: .translation)) ?? TranslationSettings()
            apiKey = try c.decodeIfPresent(String.self, forKey: .apiKey) ?? ""
            model = try c.decodeIfPresent(String.self, forKey: .model) ?? "gemini-3.5-flash-lite"
            systemPrompt = try c.decodeIfPresent(String.self, forKey: .systemPrompt) ?? systemPrompt
            appFolders = try c.decodeIfPresent([String].self, forKey: .appFolders) ?? appFolders
        }
    }
    func loadConfig() -> SparkConfig {
        let path = dataPath("config.json")
        if let data = try? Data(contentsOf: URL(fileURLWithPath: path)),
           let cfg = try? JSONDecoder().decode(SparkConfig.self, from: data) { return cfg }
        return SparkConfig()
    }
    func saveConfig(_ cfg: SparkConfig) throws {
        let url = URL(fileURLWithPath: dataPath("config.json"))
        try JSONEncoder().encode(cfg).write(to: url, options: .atomic)
    }
    var configThemePicker: ThemePicker?
    var configWindow: NSWindow?
    private var configPresentation = UUID()
    var configKeyField: NSTextField?
    var configModelField: NSTextField?
    var configPromptView: NSTextView?
    var configFoldersView: NSTextView?
    private var layoutEditor: LayoutEditor?
    private var translationEditor: TranslationEditor?
    var configTabs: NSTabView?
    private var pluginList: NSScrollView?
    private lazy var chatReader = ChatReader(self)
    lazy var plugins = SessionPlugin.installed()

    private func addPluginsTab(to tabs: NSTabView) {
        let tab = NSTabViewItem(identifier: "plugins")
        tab.label = "Plugins"
        let view = NSView(frame: NSRect(x: 0, y: 0, width: 440, height: 380))
        let install = NSButton(title: "Install…", target: self, action: #selector(installPlugin))
        install.frame = NSRect(x: 8, y: 330, width: 96, height: 32)
        view.addSubview(install)
        let hint = NSTextField(wrappingLabelWithString: "Choose an extracted .launcherplugin folder. Enabled plugins run local programs when you use their commands.")
        hint.frame = NSRect(x: 12, y: 278, width: 400, height: 46)
        hint.font = .systemFont(ofSize: 12)
        view.addSubview(hint)
        let scroll = NSScrollView(frame: NSRect(x: 8, y: 12, width: 416, height: 260))
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        view.addSubview(scroll)
        pluginList = scroll
        tab.view = view
        tabs.addTabViewItem(tab)
    }

    private func refreshPlugins() {
        plugins = SessionPlugin.installed()
        sessionResults = nil
        let list = NSView(frame: NSRect(x: 0, y: 0, width: 392, height: max(260, plugins.count * 40)))
        for (index, plugin) in plugins.enumerated() {
            let y = list.frame.height - CGFloat(index + 1) * 40
            let toggle = NSButton(checkboxWithTitle: "\(plugin.manifest.name)   v\(plugin.manifest.version)",
                                  target: self, action: #selector(togglePlugin(_:)))
            toggle.tag = index
            toggle.state = plugin.enabled ? .on : .off
            toggle.frame = NSRect(x: 4, y: y, width: 280, height: 32)
            list.addSubview(toggle)
            let remove = NSButton(title: "Uninstall", target: self, action: #selector(uninstallPlugin(_:)))
            remove.tag = index
            remove.frame = NSRect(x: 290, y: y, width: 100, height: 32)
            list.addSubview(remove)
        }
        pluginList?.documentView = list
        list.scroll(NSPoint(x: 0, y: list.bounds.height))
    }

    @objc private func installPlugin() {
        guard let window = configWindow else { return }
        let picker = NSOpenPanel()
        picker.canChooseDirectories = true
        picker.canChooseFiles = false
        picker.prompt = "Install"
        picker.beginSheetModal(for: window) { [weak self] result in
            guard result == .OK, let folder = picker.url else { return }
            do {
                try SessionPlugin(folder: folder).install()
                self?.refreshPlugins()
            } catch { NSAlert(error: error).runModal() }
        }
    }

    @objc private func togglePlugin(_ sender: NSButton) {
        if sender.state == .off { board.forget(plugins[sender.tag]) }
        UserDefaults.standard.set(sender.state == .on, forKey: plugins[sender.tag].preference)
        sessionResults = nil
    }

    @objc private func uninstallPlugin(_ sender: NSButton) {
        let plugin = plugins[sender.tag]
        do {
            try FileManager.default.trashItem(at: plugin.folder, resultingItemURL: nil)
            board.forget(plugin)
            UserDefaults.standard.removeObject(forKey: plugin.preference)
            refreshPlugins()
        } catch { NSAlert(error: error).runModal() }
    }

    func openConfig(showTheme: Bool = false, showLayouts: Bool = false, showTranslation: Bool = false) {
        let cfg = loadConfig()
        if cfg.theme != SparkTheme.current { applyTheme(cfg.theme) }
        if configWindow == nil {
            let win = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 480, height: 440),
                               styleMask: [.titled, .closable], backing: .buffered, defer: false)
            win.title = "Spark 设置"
            win.isReleasedWhenClosed = false
            let tabs = NSTabView(frame: NSRect(x: 12, y: 12, width: 456, height: 416))
            let aiTab = NSTabViewItem(identifier: "ai"); aiTab.label = "AI"
            let aiView = NSView(frame: NSRect(x: 0, y: 0, width: 440, height: 380))
            aiTab.view = aiView; tabs.addTabViewItem(aiTab)
            let translationTab = NSTabViewItem(identifier: "translation")
            translationTab.label = "翻译"
            translationEditor = TranslationEditor(host: self)
            translationTab.view = translationEditor
            tabs.addTabViewItem(translationTab)
            let layoutsTab = NSTabViewItem(identifier: "layouts"); layoutsTab.label = "Layouts"
            layoutEditor = LayoutEditor(host: self, url: URL(fileURLWithPath: dataPath("layouts.json")))
            layoutsTab.view = layoutEditor
            let appsTab = NSTabViewItem(identifier: "apps"); appsTab.label = "Apps"
            let appsView = NSView(frame: NSRect(x: 0, y: 0, width: 440, height: 380))
            appsTab.view = appsView; tabs.addTabViewItem(appsTab); tabs.addTabViewItem(layoutsTab)
            win.contentView?.addSubview(tabs)
            configTabs = tabs
            addPluginsTab(to: tabs)
            addThemeTab(to: tabs)
            func label(_ text: String, _ y: CGFloat) {
                let l = NSTextField(labelWithString: text)
                l.frame = NSRect(x: 12, y: y, width: 416, height: 18)
                l.font = NSFont.systemFont(ofSize: 12)
                aiView.addSubview(l)
            }
            func field(_ y: CGFloat, secure: Bool) -> NSTextField {
                let f: NSTextField = secure ? NSSecureTextField() : NSTextField()
                f.frame = NSRect(x: 12, y: y, width: 416, height: 32)
                f.font = NSFont.monospacedSystemFont(ofSize: 14, weight: .regular)
                f.isBordered = false; f.drawsBackground = true
                f.delegate = self
                aiView.addSubview(f)
                return f
            }
            label("Gemini API Key · 用于 AI 生成、解释、布局及可选的 Gemini 翻译", 345)
            configKeyField = field(310, secure: true)
            label("模型 ID · 上述功能共用的 Gemini 模型", 275)
            configModelField = field(240, secure: false)
            label("系统提示词 · 控制 ai 命令的回答方式，翻译偏好请在「翻译」页设置", 205)
            let pscroll = NSScrollView(frame: NSRect(x: 12, y: 90, width: 416, height: 105))
            let ptv = NSTextView(frame: pscroll.bounds)
            ptv.font = NSFont.monospacedSystemFont(ofSize: 13, weight: .regular)
            ptv.delegate = self
            pscroll.documentView = ptv
            pscroll.hasVerticalScroller = true
            aiView.addSubview(pscroll)
            configPromptView = ptv
            label("此页自动保存。密钥保存在本机配置文件中。", 60)
            let fl = NSTextField(labelWithString: "App folders, one per line")
            fl.frame = NSRect(x: 12, y: 345, width: 416, height: 18)
            fl.font = NSFont.systemFont(ofSize: 12)
            appsView.addSubview(fl)
            let fscroll = NSScrollView(frame: NSRect(x: 12, y: 90, width: 416, height: 245))
            let ftv = NSTextView(frame: fscroll.bounds)
            ftv.font = NSFont.monospacedSystemFont(ofSize: 13, weight: .regular)
            ftv.delegate = self
            fscroll.documentView = ftv
            fscroll.hasVerticalScroller = true
            appsView.addSubview(fscroll)
            configFoldersView = ftv
            let fh = NSTextField(labelWithString: "Changes apply next launch. CoreServices only contributes Finder.")
            fh.frame = NSRect(x: 12, y: 60, width: 416, height: 18)
            fh.font = NSFont.systemFont(ofSize: 12)
            appsView.addSubview(fh)
            win.center()
            applyEditorColors(to: win)
            configWindow = win
        }
        if configTabs == nil {
            configTabs = configWindow?.contentView?.subviews.first { $0 is NSTabView } as? NSTabView
        }
        refreshPlugins()
        configThemePicker?.selectedTheme = cfg.theme
        if showTheme { configTabs?.selectTabViewItem(withIdentifier: "theme") }
        configKeyField?.stringValue = cfg.apiKey
        configModelField?.stringValue = cfg.model
        configPromptView?.string = cfg.systemPrompt
        configFoldersView?.string = cfg.appFolders.joined(separator: "\n")
        layoutEditor?.refresh()
        if configWindow?.isVisible != true { translationEditor?.load(cfg.translation) }
        if showTranslation { configTabs?.selectTabViewItem(withIdentifier: "translation") }
        if showLayouts { configTabs?.selectTabViewItem(withIdentifier: "layouts") }
        if panel.isVisible, let win = configWindow {
            var frame = win.frame
            frame.origin.x = panel.frame.origin.x
            frame.origin.y = panel.frame.maxY - frame.height
            win.setFrame(frame, display: false)
        }
        NSApp.activate(ignoringOtherApps: true)
        configWindow?.level = .floating
        configWindow?.makeKeyAndOrderFront(nil)
        configWindow?.orderFrontRegardless()
        if let picker = configThemePicker, picker.window != nil {
            configWindow?.makeFirstResponder(picker)
        }
        let presentation = UUID()
        configPresentation = presentation
        let generation = panelGeneration
        let selectedTab = configTabs?.selectedTabViewItem
        let responder = configWindow?.firstResponder
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in
            guard let self, self.configPresentation == presentation, self.panelGeneration == generation,
                  self.configWindow?.isVisible == true, self.configTabs?.selectedTabViewItem === selectedTab,
                  self.configWindow?.firstResponder === responder else { return }
            NSApp.activate(ignoringOtherApps: true)
            self.configWindow?.makeKeyAndOrderFront(nil)
            if self.layoutEditor?.window != nil {
                self.layoutEditor?.focusInput()
            } else if let picker = self.configThemePicker, picker.window != nil {
                self.configWindow?.makeFirstResponder(picker)
            } else {
                self.configWindow?.makeFirstResponder(self.configTabs)
            }
        }
    }
    func persistConfig() {
        var cfg = loadConfig()
        cfg.apiKey = configKeyField?.stringValue ?? cfg.apiKey
        cfg.model = configModelField?.stringValue ?? cfg.model
        cfg.systemPrompt = configPromptView?.string ?? cfg.systemPrompt
        if let folders = configFoldersView?.string {
            cfg.appFolders = folders.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        }
        try? saveConfig(cfg)
    }
    var aiResult: String = ""
    var aiLoading = false
    var aiPrompt = ""
    private var aiRequestID = UUID()
    private var aiHistoryEpoch = UUID()
    struct AIEntry: Codable, Equatable { var prompt: String; var result: String; var at: Double }
    private var displayedHistory: [AIEntry] = []
    private func deleteSelectedAIEntry() {
        // A background completion may have prepended a row since the list was shown.
        let row = table.selectedRow
        guard displayedHistory.indices.contains(row) else { return }
        var history = loadAIHistory()
        if let index = history.firstIndex(of: displayedHistory[row]) {
            history.remove(at: index)
            saveAIHistory(history)
        }
        update(query: field.stringValue)
    }
    func aiHistoryPath() -> String { dataPath("ai-history.json") }
    func loadAIHistory() -> [AIEntry] {
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: aiHistoryPath())),
              let list = try? JSONDecoder().decode([AIEntry].self, from: data) else { return [] }
        return list
    }
    func saveAIHistory(_ list: [AIEntry]) {
        if let data = try? JSONEncoder().encode(Array(list.prefix(100))) {
            try? data.write(to: URL(fileURLWithPath: aiHistoryPath()))
        }
    }

    func installAgentHooks() {
        let script = NSHomeDirectory() + "/Desktop/repo/launcher/agent-status.py"
        let py = """
        import json, os
        script = os.path.expanduser("~/Desktop/repo/launcher/agent-status.py")
        try:
            p = os.path.expanduser("~/.claude/settings.json")
            os.makedirs(os.path.dirname(p), exist_ok=True)
            cfg = {}
            if os.path.exists(p):
                with open(p) as f: cfg = json.load(f)
            hooks = cfg.setdefault("hooks", {})
            def ensure(event, state):
                cmd = f"python3 {script} claude {state}"
                lst = hooks.setdefault(event, [])
                if not any(cmd in json.dumps(h) for h in lst):
                    lst.append({"hooks": [{"type": "command", "command": cmd}]})
            ensure("Stop", "done"); ensure("Notification", "waiting"); ensure("UserPromptSubmit", "running")
            with open(p, "w") as f: json.dump(cfg, f, indent=2)
        except Exception: pass
        """
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        proc.arguments = ["-c", py]
        try? proc.run()
        _ = script
    }

    static let geminiURL = URL(string: "https://generativelanguage.googleapis.com/v1beta/openai/chat/completions")!

    func aiRequest(_ cfg: SparkConfig, system: String, prompt: String) -> URLRequest {
        chatRequest(url: Self.geminiURL, key: cfg.apiKey, model: cfg.model, system: system, prompt: prompt)
    }

    func chatRequest(url: URL, key: String, model: String, system: String, prompt: String) -> URLRequest {
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        if !key.isEmpty { req.setValue("Bearer " + key, forHTTPHeaderField: "Authorization") }
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let body: [String: Any] = ["model": model, "messages": [
            ["role": "system", "content": system],
            ["role": "user", "content": prompt]]]
        req.httpBody = try? JSONSerialization.data(withJSONObject: body)
        return req
    }

    func runAI(prompt: String) {
        let cfg = loadConfig()
        guard !cfg.apiKey.isEmpty else {
            items = [Item(title: "先 cfg 填 API key", subtitle: "AI", keepsPanelOpen: true, action: {})]
            reload()
            return
        }
        let requestID = UUID(), epoch = aiHistoryEpoch
        aiRequestID = requestID
        aiPrompt = prompt
        aiLoading = true; aiResult = "生成中…"
        items = [Item(title: "生成中…", subtitle: "AI 正在生成", keepsPanelOpen: true, action: {})]
        reload()
        let req = aiRequest(cfg, system: cfg.systemPrompt, prompt: prompt)
        URLSession.shared.dataTask(with: req) { [weak self] data, _, _ in
            var text = "生成失败"
            if let data,
               let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let choices = obj["choices"] as? [[String: Any]],
               let msg = choices.first?["message"] as? [String: Any],
               let content = msg["content"] as? String { text = content }
            DispatchQueue.main.async {
                guard let self, self.aiHistoryEpoch == epoch else { return }
                if text != "生成失败" {
                    var hist = self.loadAIHistory()
                    hist.insert(AIEntry(prompt: prompt, result: text,
                                        at: Date().timeIntervalSince1970), at: 0)
                    self.saveAIHistory(hist)
                }
                // Keep background answers in history without taking over a newer command.
                guard self.aiRequestID == requestID else { return }
                self.aiLoading = false
                self.aiResult = text
                guard !self.snippetMode, self.lastQuery == "ai " + prompt || self.lastQuery == "/ai " + prompt else { return }
                self.items = [Item(title: String(text.prefix(80)).replacingOccurrences(of: "\n", with: " "),
                                    subtitle: "回车复制结果", preview: text) { [weak self] in
                    self?.copyToClipboard(text)
                }]
                self.reload()
            }
        }.resume()
    }
    // MARK: - Snippet mode (separate interface, same app; F2)
    var snippetMode = false
    var snippetViaSemicolon = false
    func toggleSnippetPanel() {
        if panel.isVisible && snippetMode { hidePanel(); snippetMode = false; return }
        snippetMode = true
        snippetViaSemicolon = false
        aiResult = ""
        field.stringValue = ""
        field.placeholderString = "Search snippets (Cmd+N new)"
        showPanel()
        update(query: "")
    }
    struct Snippet: Codable, Equatable { var name: String; var content: String }
    var snippetEditor: NSWindow?
    var snippetTitleField: NSTextField?
    var snippetContentView: NSTextView?
    var editingSnippetIndex: Int?
    var editingNewSnippet = false
    private var editingSnapshot: Snippet?

    private var selectedSnippetIndex: Int? {
        let row = table.selectedRow
        guard items.indices.contains(row), let index = items[row].snippetIndex else { return nil }
        let list = loadSnippets()
        guard list.indices.contains(index), list[index].name == items[row].title else { return nil }
        return index
    }

    private func deleteSelectedSnippet() {
        guard let index = selectedSnippetIndex else { return }
        var list = loadSnippets()
        guard list.indices.contains(index), list[index].name == items[table.selectedRow].title else { return }
        let removed = list.remove(at: index)
        var trash = loadTrash()
        trash.insert(TrashedSnippet(name: removed.name, content: removed.content,
                                    deletedAt: Date().timeIntervalSince1970), at: 0)
        guard saveTrash(trash), saveSnippets(list) else { return }
        update(query: field.stringValue)
    }

    private func finishSnippetEditing() -> Bool {
        let title = snippetTitleField?.stringValue ?? ""
        if title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            snippetEditor?.orderOut(nil)
            restorePreviousApp()
            return true
        }
        return persistSnippetEditor()
    }

    // Never overwrite an unreadable file with the empty fallback used by search.
    private func writeSnippets<T: Codable>(_ list: [T], to path: String) -> Bool {
        let url = URL(fileURLWithPath: path)
        do {
            if FileManager.default.fileExists(atPath: path) {
                _ = try JSONDecoder().decode([T].self, from: Data(contentsOf: url))
            }
            try JSONEncoder().encode(list).write(to: url, options: .atomic)
            return true
        } catch {
            snippetEditor?.title = "Snippet · 保存失败，请检查 " + url.lastPathComponent
            return false
        }
    }

    @discardableResult
    func saveSnippets(_ list: [Snippet]) -> Bool {
        let cleaned = list.filter { !$0.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        return writeSnippets(cleaned, to: dataPath("snippets.json"))
    }
    func openSnippetEditor(index: Int?) {
        var list = loadSnippets()
        if let index, !list.indices.contains(index) { return }
        editingSnapshot = index.map { list[$0] }
        if index == nil {
            list.insert(Snippet(name: "", content: ""), at: 0)
            editingSnippetIndex = 0
            editingNewSnippet = true
        } else {
            editingSnippetIndex = index
            editingNewSnippet = false
        }
        let snip = list[editingSnippetIndex ?? 0]
        if snippetEditor == nil {
            let win = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 560, height: 420),
                               styleMask: [.titled, .closable], backing: .buffered, defer: false)
            win.title = "Snippet"
            win.isReleasedWhenClosed = false
            let title = NSTextField(frame: NSRect(x: 16, y: 360, width: 528, height: 36))
            title.font = NSFont.monospacedSystemFont(ofSize: 18, weight: .bold)
            title.isBordered = false; title.drawsBackground = true
            title.placeholderString = "title（Tab 跳到内容）"
            title.delegate = self
            win.contentView?.addSubview(title)
            snippetTitleField = title
            let scroll = NSScrollView(frame: NSRect(x: 16, y: 16, width: 528, height: 330))
            let tv = NSTextView(frame: scroll.bounds)
            tv.font = NSFont.monospacedSystemFont(ofSize: 14, weight: .regular)
            tv.delegate = self
            scroll.documentView = tv
            scroll.hasVerticalScroller = true
            win.contentView?.addSubview(scroll)
            snippetContentView = tv
            title.nextKeyView = tv
            tv.nextKeyView = title
            win.center()
            applyEditorColors(to: win)
            snippetEditor = win
        }
        snippetEditor?.title = "Snippet"
        snippetTitleField?.stringValue = snip.name
        if let tv = snippetContentView {
            let fg = SparkTheme.colors.text
            tv.isRichText = true
            tv.drawsBackground = true
            tv.textStorage?.setAttributedString(NSAttributedString(
                string: snip.content,
                attributes: [.foregroundColor: fg,
                             .font: NSFont.monospacedSystemFont(ofSize: 14, weight: .regular)]))
            tv.textColor = fg
            tv.insertionPointColor = fg
            tv.typingAttributes = [.foregroundColor: fg,
                                   .font: NSFont.monospacedSystemFont(ofSize: 14, weight: .regular)]
            if let storage = tv.textStorage, storage.length > 0 {
                storage.addAttribute(.foregroundColor, value: fg,
                                     range: NSRange(location: 0, length: storage.length))
            }
        }
        snippetEditor?.level = .floating
        if panel.isVisible, let editor = snippetEditor {
            var frame = editor.frame
            frame.origin.x = panel.frame.origin.x
            frame.origin.y = panel.frame.maxY - frame.height
            editor.setFrame(frame, display: false)
        }
        NSApp.activate(ignoringOtherApps: true)
        snippetEditor?.makeKeyAndOrderFront(nil)
        snippetEditor?.orderFrontRegardless()
        snippetEditor?.makeFirstResponder(snippetTitleField)
    }
    var explainWindow: NSWindow?
    var explainTextView: NSTextView?
    private var explanationID = UUID()
    private var selectionCaptureID = UUID()
    func explainSelection() {
        let requestID = UUID()
        explanationID = requestID
        selectionCaptureID = requestID
        let generation = queryGeneration
        let src = CGEventSource(stateID: .combinedSessionState)
        for down in [true, false] {
            if let e = CGEvent(keyboardEventSource: src, virtualKey: 8, keyDown: down) {
                e.flags = .maskCommand
                e.post(tap: .cgSessionEventTap)
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
            guard let self, self.selectionCaptureID == requestID, self.queryGeneration == generation else { return }
            let text = NSPasteboard.general.string(forType: .string) ?? ""
            if self.explainWindow == nil {
                let win = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 520, height: 340),
                                   styleMask: [.titled, .closable], backing: .buffered, defer: false)
                win.title = "AI 解释"
                win.isReleasedWhenClosed = false
                let scroll = NSScrollView(frame: NSRect(x: 16, y: 16, width: 488, height: 292))
                let tv = NSTextView(frame: scroll.bounds)
                tv.isEditable = false
                tv.font = NSFont.systemFont(ofSize: 14)
                scroll.documentView = tv
                scroll.hasVerticalScroller = true
                win.contentView?.addSubview(scroll)
                self.explainTextView = tv
                self.applyEditorColors(to: win)
                self.explainWindow = win
            }
            self.explainTextView?.string = "解释中…\n\n" + text
            self.explainWindow?.center()
            self.explainWindow?.makeKeyAndOrderFront(nil)
            let cfg = self.loadConfig()
            guard !cfg.apiKey.isEmpty else {
                self.explainTextView?.string = "先在 Spark 输入 cfg 填 API key"
                return
            }
            var req = URLRequest(url: URL(string: "https://generativelanguage.googleapis.com/v1beta/openai/chat/completions")!)
            req.httpMethod = "POST"
            req.setValue("Bearer " + cfg.apiKey, forHTTPHeaderField: "Authorization")
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            let body: [String: Any] = ["model": cfg.model, "messages": [
                ["role": "system", "content": "解释用户选中的文本。用中文，简洁。英文就翻译并解释，报错就说原因和修法，代码就讲原理。"],
                ["role": "user", "content": text]]]
            req.httpBody = try? JSONSerialization.data(withJSONObject: body)
            URLSession.shared.dataTask(with: req) { [weak self] data, _, _ in
                var out = "解释失败"
                if let data,
                   let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                   let choices = obj["choices"] as? [[String: Any]],
                   let msg = choices.first?["message"] as? [String: Any],
                   let content = msg["content"] as? String { out = content }
                DispatchQueue.main.async {
                    guard let self, self.explanationID == requestID else { return }
                    self.explainTextView?.string = out
                }
            }.resume()
        }
    }
    func captureSelectionAsSnippet() {
        // Copy current selection via synthetic Cmd+C, then open editor prefilled.
        let capture = UUID()
        selectionCaptureID = capture
        let generation = queryGeneration
        let src = CGEventSource(stateID: .combinedSessionState)
        for down in [true, false] {
            if let e = CGEvent(keyboardEventSource: src, virtualKey: 8, keyDown: down) { // C
                e.flags = .maskCommand
                e.post(tap: .cgSessionEventTap)
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
            guard let self, self.selectionCaptureID == capture, self.queryGeneration == generation else { return }
            let text = NSPasteboard.general.string(forType: .string) ?? ""
            self.snippetMode = true
            self.openSnippetEditor(index: nil)
            self.snippetContentView?.string = text
        }
    }
    @discardableResult
    func persistSnippetEditor() -> Bool {
        guard let idx = editingSnippetIndex else { return false }
        let name = snippetTitleField?.stringValue ?? ""
        guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        var list = loadSnippets()
        let entry = Snippet(name: name, content: snippetContentView?.string ?? "")
        if editingNewSnippet {
            list.insert(entry, at: 0)
        } else {
            guard list.indices.contains(idx), list[idx] == editingSnapshot else {
                snippetEditor?.title = "Snippet · 原记录已变更，未覆盖"
                return false
            }
            list[idx] = entry
        }
        guard saveSnippets(list) else { return false }
        editingSnapshot = entry
        editingNewSnippet = false
        snippetEditor?.title = "Snippet"
        return true
    }
    func loadSnippets() -> [Snippet] {
        let path = dataPath("snippets.json")
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: path)),
              let list = try? JSONDecoder().decode([Snippet].self, from: data) else { return [] }
        return list.filter { !$0.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }

    struct TrashedSnippet: Codable { var name: String; var content: String; var deletedAt: Double }
    func trashPath() -> String { dataPath("snippets-trash.json") }
    func loadTrash() -> [TrashedSnippet] {
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: trashPath())),
              let list = try? JSONDecoder().decode([TrashedSnippet].self, from: data) else { return [] }
        let cutoff = Date().timeIntervalSince1970 - 30 * 86400
        let kept = list.filter { $0.deletedAt > cutoff }
        if kept.count != list.count { saveTrash(kept) }
        return kept
    }
    @discardableResult
    func saveTrash(_ list: [TrashedSnippet]) -> Bool {
        writeSnippets(list, to: trashPath())
    }

    func restorePreviousApp() {
        if let prev = previousApp, prev.bundleIdentifier != Bundle.main.bundleIdentifier {
            prev.activate(options: [])
        }
    }

    func hidePanel(restoreFocus: Bool = true, keepPreviousApp: Bool = false) {
        queryGeneration &+= 1
        endSessionQuery()
        projectPrompt?.dismiss()
        projectPrompt = nil
        chatReader.reset()
        board.hide()
        board.sidebar.resetCache()
        sessionFilter = nil
        snippetMode = false
        snippetViaSemicolon = false
        field.placeholderString = "Search"
        panel.orderOut(nil)
        // Return focus to the app that was frontmost before Spark opened,
        // unless the action itself opened another app (then that app is
        // already frontmost and this is a no-op in practice).
        if restoreFocus, let prev = previousApp, prev.bundleIdentifier != Bundle.main.bundleIdentifier {
            prev.activate(options: [])
        }
        if !keepPreviousApp { previousApp = nil }
        if let prevID = previousInputSourceID {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
                self?.restoreInputSource(prevID)
            }
            previousInputSourceID = nil
        }
    }

    func restoreInputSource(_ prevID: String) {
        guard let current = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue(),
              let idPtr = TISGetInputSourceProperty(current, kTISPropertyInputSourceID) else { return }
        let currentID = Unmanaged<CFString>.fromOpaque(idPtr).takeUnretainedValue() as String
        guard currentID != prevID else { return }
        let src = CGEventSource(stateID: .combinedSessionState)
        for down in [true, false] {
            if let e = CGEvent(keyboardEventSource: src, virtualKey: 49, keyDown: down) {
                e.flags = .maskControl
                e.post(tap: .cgSessionEventTap)
            }
        }
    }






    private func centerSearchPanel() {
        let mouse = NSEvent.mouseLocation
        if let screen = NSScreen.screens.first(where: { $0.frame.contains(mouse) }) ?? NSScreen.main {
            let f = screen.visibleFrame
            let size = panel.frame.size
            panel.setFrameOrigin(NSPoint(x: max(f.minX, f.midX - size.width / 2),
                y: max(f.minY, min(f.midY - 80, f.maxY - size.height))))
        }
    }

    func showPanel() {
        panelGeneration += 1
        endSessionQuery()
        if let front = NSWorkspace.shared.frontmostApplication,
           front.bundleIdentifier != Bundle.main.bundleIdentifier {
            previousApp = front
        }
        chatReader.reset()
        if board.visible || board.live.visible || board.sidebar.inList { board.hide() }
        sessionResults = nil
        board.projects.resetOrder()
        updateRunningApps()
        refreshApps()
        centerSearchPanel()
        if previousInputSourceID == nil,
           let current = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue(),
           let idPtr = TISGetInputSourceProperty(current, kTISPropertyInputSourceID) {
            previousInputSourceID = Unmanaged<CFString>.fromOpaque(idPtr).takeUnretainedValue() as String
        }
        for layoutID in ["com.apple.keylayout.ABC", "com.apple.keylayout.US", "com.apple.keylayout.Australian"] {
            let filter = [kTISPropertyInputSourceID: layoutID] as CFDictionary
            if let list = TISCreateInputSourceList(filter, false)?.takeRetainedValue() as? [TISInputSource],
               let layout = list.first {
                TISSelectInputSource(layout)
                break
            }
        }
        // Hiding Spark does not discard an active command or its result.
        terminal?.isHidden = snippetMode
        if let terminal, !snippetMode {
            presentPanel()
            terminal.focus()
            return
        }
        // Keep an app search across opens, but always clear clipboard
        // mode so its history is fresh.
        if field.stringValue.lowercased().hasPrefix("/c") {
            field.stringValue = ""
        }
        update(query: field.stringValue)
        presentPanel()
        panel.makeFirstResponder(field)
        field.selectText(nil)
        if previewScroll.layer?.borderWidth == 2 { refreshFocusHint() }
    }

    func controlTextDidChange(_ obj: Notification) {
        if (obj.object as? NSTextField) === snippetTitleField { persistSnippetEditor(); return }
        if (obj.object as? NSTextField) === configKeyField || (obj.object as? NSTextField) === configModelField { persistConfig(); return }
        update(query: field.stringValue)
    }
    func textDidChange(_ notification: Notification) {
        if let tv = snippetContentView, notification.object as? NSTextView === tv {
            let fg = SparkTheme.colors.text
            tv.typingAttributes = [.foregroundColor: fg,
                                   .font: NSFont.monospacedSystemFont(ofSize: 14, weight: .regular)]
            if let storage = tv.textStorage, storage.length > 0 {
                storage.addAttribute(.foregroundColor, value: fg,
                                     range: NSRange(location: 0, length: storage.length))
            }
        }
        persistSnippetEditor(); persistConfig()
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy sel: Selector) -> Bool {
        switch sel {
        case #selector(NSResponder.insertNewline(_:)):
            if control === field, !snippetMode, let command = TerminalCommand(field.stringValue) {
                guard terminal == nil, command.runnable, lastQuery == field.stringValue.trimmingCharacters(in: .whitespaces),
                      panel.isKeyWindow, (field.currentEditor() as? NSTextView)?.hasMarkedText() != true else { return true }
                field.stringValue = ""
                lastQuery = ""
                items = []
                table.reloadData()
                terminal = QuickTerminal(command: command, panel: panel)
                return true
            }
            if sessionFilter == nil { activateSelected() }
            return true
        case #selector(NSResponder.cancelOperation(_:)):
            if sessionFilter == nil { hidePanel() }
            return true
        case #selector(NSResponder.moveDown(_:)): moveSelection(1); return true
        case #selector(NSResponder.insertTab(_:)):
            if previewScroll?.isHidden == false {
                panel.makeFirstResponder(previewView)
                return true
            }
            return false
        case #selector(NSResponder.moveUp(_:)):
            if field.stringValue.isEmpty && table.selectedRow <= 0 {
                field.stringValue = "/c "
                update(query: "/c ")
                return true
            }
            moveSelection(-1); return true
        default: return false
        }
    }

    func moveSelection(_ d: Int) {
        guard !items.isEmpty else { return }
        let cur = max(table.selectedRow, 0)
        let next = min(max(cur + d, 0), items.count - 1)
        table.selectRowIndexes(IndexSet(integer: next), byExtendingSelection: false)
        table.scrollRowToVisible(next)
    }

    @objc func activateSelected() {
        guard !gatheringFiles, !selectionConsumed else { return }
        if !snippetMode && TerminalCommand(field.stringValue) != nil { return }
        if sessionFilter != nil && loadingSessions && !previewCommand {
            pendingSessionCommand = nil
            openWhenLoaded = true
            return
        }
        let row = table.selectedRow >= 0 ? table.selectedRow : 0
        guard row < items.count else { return }
        if sessionFilter != nil {
            if let action = selectedProjectAction { showProjectPrompt(action); return }
            if !previewingLatest, board.live.visible, board.picking != nil || board.previewIndex != nil,
               let key = items[row].session {
                stageSession(key)
                return
            }
            if previewCommand { performSession(previewingLatest ? .select : .overview); return }
            if board.picking != nil {
                return
            }
            if let key = items[row].session {
                board.markRead(key)
                if sessionResults?.contains(where: { $0.plugin.key == key.provider && $0.plugin.supports("internalReader") }) == true {
                    performSession(.expand)
                    return
                }
            }
        }
        let keepOpen = items[row].keepsPanelOpen
        let opensApp = items[row].opensApp
        // A closing action can receive both a table action and a queued Return.
        // A fresh result list, even for the same input, is a new operation.
        if !keepOpen && sessionFilter == nil { selectionConsumed = true }
        if board.sidebar.inList {
            board.sidebar.unmount()
            board.sidebar.resetCache()
        }
        let generation = panelGeneration
        items[row].action()
        // Window commands already hid the panel and restored the target app.
        guard panel.isVisible else { return }
        chatReader.reset()
        if opensApp {
            snippetMode = false
            snippetViaSemicolon = false
            field.placeholderString = "Search"
            panel.orderOut(nil)
            previousApp = nil
            return
        }
        if keepOpen { return }
        // Judge by event, not a fixed delay: if another app activates
        // within 2s, focus stays there; otherwise return to previous app.
        let prev = previousApp
        snippetMode = false
        snippetViaSemicolon = false
        field.placeholderString = "Search"
        panel.orderOut(nil)
        var settled = false
        var observer: NSObjectProtocol?
        let settle: (Bool) -> Void = { [weak self] openedOther in
            guard !settled else { return }
            settled = true
            if let observer { NSWorkspace.shared.notificationCenter.removeObserver(observer) }
            guard let self, generation == self.panelGeneration else { return }
            if !openedOther, let prev, prev.bundleIdentifier != Bundle.main.bundleIdentifier {
                prev.activate(options: [])
            }
            if self.previousApp?.bundleIdentifier == prev?.bundleIdentifier {
                self.previousApp = nil
            }
        }
        observer = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil, queue: .main) { note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            if let app,
               app.bundleIdentifier != Bundle.main.bundleIdentifier,
               app.bundleIdentifier != prev?.bundleIdentifier {
                settle(true)
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { settle(false) }
    }

    func copyToClipboard(_ s: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(s, forType: .string)
    }

    func reload() {
        table.reloadData()
        if !items.isEmpty {
            table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
        }
        refreshPreview()
    }

    func sendToMuse(_ message: String) {
        let repo = NSHomeDirectory() + "/Desktop/repo/muse-client"
        let bunCandidates = ["/opt/homebrew/bin/bun", "/usr/local/bin/bun",
                             NSHomeDirectory() + "/.bun/bin/bun"]
        guard FileManager.default.fileExists(atPath: repo + "/package.json"),
              let bun = bunCandidates.first(where: { FileManager.default.isExecutableFile(atPath: $0) }) else {
            copyToClipboard("muse-client not ready: clone, bun install, bun run cli pair")
            return
        }
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: bun)
        proc.arguments = ["run", "cli", "send", message]
        proc.currentDirectoryURL = URL(fileURLWithPath: repo)
        try? proc.run()
    }

    lazy var board: SessionBoard = {
        let board = SessionBoard()
        board.dispatch = { [weak self] action in self?.performSession(action) }
        return board
    }()

    struct SessionList {
        let plugin: SessionPlugin
        let rows: [SessionPlugin.Session]?
        var indexOnly = false
        var hidden: Set<SessionID> = []
        var keys: Set<SessionID> {
            Set((rows ?? []).compactMap { row in row.id.map { SessionID(provider: plugin.key, id: $0) } })
        }
    }
    var sessionScope = SessionScope.all
    var sessionProviders: [String] = []
    var sessionLoadID = UUID()
    var sessionResults: [SessionList]?
    var sessionFilter: String?
    var previewCommand = false
    var loadingSessions = false
    var openWhenLoaded = false
    var pendingSessionCommand: SessionCommand?
    var projectPrompt: SessionProjectPrompt?

    private func endSessionQuery() {
        if loadingSessions {
            sessionLoadID = UUID()
            loadingSessions = false
        }
        board.listRefresh?.cancel()
        board.listRefresh = nil
        pendingSessionCommand = nil
        openWhenLoaded = false
    }

    func agentStatusItems(includeSetup: Bool = true) -> [Item] {
        struct AgentStatus: Codable { var source: String; var state: String; var cwd: String; var at: Double; var link: String? }
        let path = dataPath("agent-status.json")
        var entries: [AgentStatus] = []
        if let data = try? Data(contentsOf: URL(fileURLWithPath: path)),
           let list = try? JSONDecoder().decode([AgentStatus].self, from: data) {
            entries = list.filter { $0.source == "claude" && Date().timeIntervalSince1970 - $0.at < 86400 }
                .sorted { $0.at > $1.at }
        }
        if entries.isEmpty {
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/usr/bin/pgrep")
            proc.arguments = ["-fl", "claude"]
            proc.standardOutput = FileHandle.nullDevice
            if (try? proc.run()) != nil {
                proc.waitUntilExit()
                if proc.terminationStatus == 0 {
                    entries.append(AgentStatus(source: "claude", state: "running", cwd: "process detected",
                                               at: Date().timeIntervalSince1970, link: nil))
                }
            }
        }
        var items = entries.map { e in
            let mins = max(0, Int((Date().timeIntervalSince1970 - e.at) / 60))
            let icon = e.state == "waiting" ? "🟡" : (e.state == "done" ? "🟢" : "🔵")
            return Item(title: "\(icon) \(e.source) · \(e.state)",
                        subtitle: "\(e.cwd) · \(mins) 分钟前" + ((e.link?.isEmpty == false) ? " · 回车打开对话" : " · 回车打开 Terminal")) {
                if let link = e.link, !link.isEmpty, let url = URL(string: link) {
                    SessionLink.open(url)
                } else {
                    NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/Utilities/Terminal.app"))
                }
            }
        }
        if items.isEmpty && includeSetup {
            let consent = UserDefaults.standard.string(forKey: "agentHooksConsent")
            if consent == nil {
                items = [
                    Item(title: "Enable Claude Code status hooks?", subtitle: "回车同意：往 Claude Code 配置加状态钩子") { [weak self] in
                        UserDefaults.standard.set("yes", forKey: "agentHooksConsent")
                        self?.installAgentHooks()
                    },
                    Item(title: "No, process detection only", subtitle: "回车拒绝：不改任何配置") {
                        UserDefaults.standard.set("no", forKey: "agentHooksConsent")
                    },
                ]
            } else {
                items = [Item(title: "没有 agent 状态", subtitle: "Claude 完成或等输入会出现在这里", action: {})]
            }
        }
        return items
    }

    // Temporary aliases. Flag conflicts before reassigning a name and keep the /m commands.
    private static let commandShortcuts: [(alias: String, command: String, description: String)] = [
        ("/h", "/m h", "Tile window left"),
        ("/l", "/m l", "Tile window right"),
        ("/f", "/m f", "Fill available screen"),
        ("/h3", "/m h3", "Tile window in left third"),
        ("/c3", "/m c3", "Tile window in middle third"),
        ("/l3", "/m l3", "Tile window in right third"),
    ]

    // Check before trimming so deleting the separator returns to app search.
    private static func hasCommandSpace(_ raw: String) -> Bool {
        raw.drop(while: { $0.isWhitespace }).contains(" ")
    }

    func update(query raw: String) {
        queryGeneration &+= 1
        let generation = queryGeneration
        gatheringFiles = false
        displayedHistory = []
        var q = raw.trimmingCharacters(in: .whitespaces)
        let commandMode = q.hasPrefix("/") || Self.hasCommandSpace(raw)
        if !snippetMode, let shortcut = Self.commandShortcuts.first(where: { $0.alias == q.lowercased() }) {
            q = shortcut.command
        }
        // Command aliases: two-letter form + slash fallback (/bm, /b, /cb, /c, /lo ...).
        let aliasMap = ["/bm": "bm", "/b": "bm", "/cb": "cb", "/c": "cb",
                        "/tr": "tr", "/yt": "yt", "/gh": "gh", "/gg": "gg", "/ggi": "ggi",
                        "/pq": "pq", "/lo": "lo", "/po": "po", "/mp": "mp",
                        "/wi": "wi", "/rf": "rf", "/port": "port", "/vc": "vc", "/bt": "bt"]
        let lowerQ = q.lowercased()
        for (alias, canon) in aliasMap.sorted(by: { $0.key.count > $1.key.count }) {
            if lowerQ == alias { q = canon; break }
            if lowerQ.hasPrefix(alias + " ") { q = canon + String(q.dropFirst(alias.count)); break }
        }
        if commandMode && (q.lowercased() == "bm" || q.lowercased().hasPrefix("bm ")) {
            q = "/b" + String(q.dropFirst(2))
        }
        if commandMode && (q.lowercased() == "cb" || q.lowercased().hasPrefix("cb ")) {
            q = "/c" + String(q.dropFirst(2))
        }
        let scope = commandMode ? SessionScope.parse(lowerQ, plugins: plugins) : nil
        let sessionMode = scope != nil
        if !sessionMode, sessionFilter != nil || loadingSessions { endSessionQuery() }
        if board.live.visible && (!sessionMode || (board.picking == nil && lowerQ == scope?.rawValue)) { board.stopLive() }
        if board.sidebar.inList && !sessionMode { board.sidebar.unmount() }
        if board.picking != nil && !sessionMode { board.hide() }
        sessionFilter = nil
        openWhenLoaded = false
        pendingSessionCommand = nil
        if board.live.visible { board.live.pendingMoves.removeAll() }
        lastQuery = q
        translateTask?.cancel()
        translateTask = nil

        if snippetMode || q.hasPrefix(";") || !commandMode {
            chatReader.reset(clearInput: false)
        } else if chatReader.route(q) { return }

        // Semicolon enters snippet search (same interface/flow as Control+Y):
        // ";" lists snippets, ";title" searches by title/content, Cmd+N new, Cmd+E edit.
        if q == ";;" {
            // Two semicolons: straight into creating a new snippet, no Enter needed.
            snippetMode = true
            snippetViaSemicolon = true
            DispatchQueue.main.async { [weak self] in
                guard let self, self.queryGeneration == generation else { return }
                self.field.stringValue = ";"
                self.hidePanel(restoreFocus: false, keepPreviousApp: true)
                self.snippetMode = true
                self.openSnippetEditor(index: nil)
            }
            items = [Item(title: "新建 snippet…", subtitle: "打开编辑器", action: {})]
            reload(); return
        }
        if q.hasPrefix(";") {
            snippetMode = true
            snippetViaSemicolon = true
            q = String(q.dropFirst()).trimmingCharacters(in: .whitespaces)
        } else if snippetViaSemicolon {
            snippetMode = false
            snippetViaSemicolon = false
        }
        if snippetMode {
            let kw = q.lowercased()
            if kw == "recovery" || kw.hasPrefix("recovery ") {
                let trash = loadTrash()
                items = trash.map { t in
                    let days = max(0, 30 - Int((Date().timeIntervalSince1970 - t.deletedAt) / 86400))
                    return Item(title: t.name,
                                subtitle: "已删除 · 还可恢复 \(days) 天 · 回车恢复") { [weak self] in
                        guard let self else { return }
                        var list = self.loadSnippets()
                        list.insert(Snippet(name: t.name, content: t.content), at: 0)
                        guard self.saveSnippets(list) else { return }
                        var tr = self.loadTrash()
                        tr.removeAll { $0.name == t.name && $0.deletedAt == t.deletedAt }
                        self.saveTrash(tr)
                    }
                }
                if items.isEmpty {
                    items = [Item(title: "回收站是空的", subtitle: "删除的 snippet 在这里保留 30 天", action: {})]
                }
                table.reloadData()
                table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
                return
            }
            let all = loadSnippets()
            let filtered = all.indices.filter { index in
                let snip = all[index]
                return kw.isEmpty || fuzzyScore(query: kw, target: (snip.name + " " + snip.content).lowercased()) != nil
            }
            items = filtered.prefix(30).map { index in
                let snip = all[index]
                return Item(title: snip.name, subtitle: String(snip.content.prefix(80)).replacingOccurrences(of: "\n", with: " ") + " · 回车复制", snippetIndex: index) { [weak self] in
                    self?.copyToClipboard(snip.content)
                }
            }
            if items.isEmpty {
                items = [Item(title: "没有 snippet", subtitle: "Cmd+N 新建 · Control+Shift+Y 捕获选中文字", action: {})]
            }
            table.reloadData()
            table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
            return
        }
        if let command = TerminalCommand(raw) {
            let hint = command.runnable ? "回车运行 · 独立 zsh · 主目录 ~ · 无交互输入" :
                (command.command.isEmpty ? "在 t: 后输入命令，例如 t: pwd" : "请输入单行命令")
            items = [Item(title: command.runnable ? "$ " + command.command : "临时终端", subtitle: hint, action: {})]
            reload()
            return
        }
        guard commandMode else {
            showAppResults(raw)
            return
        }
        if q.lowercased() == "/help" || q.lowercased().hasPrefix("/help ") {
            let kw = String(q.dropFirst(5)).trimmingCharacters(in: .whitespaces).lowercased()
            let sessionCommands: [(String, String, String)] = SessionScope.shortcuts(plugins).map {
                ($0.rawValue + " [keyword]", $0.name + " sessions", $0.rawValue + " ")
            }
            let commands: [(String, String, String)] = [
                ("t: <command>", "Run once in zsh · Esc closes output", "t: "),
                ("tr <text>", "Translate text · 翻译", "tr "),
                ("cfg tr", "Translation service and language · 翻译设置", "cfg tr"),
                ("bm <keyword>", "Chrome bookmarks", "bm "),
                ("bt [keyword]", "Chrome tabs", "bt "),
                ("ss [keyword]", "Sessions and agent status", "ss "),
                ("ss alias [project]", "Project aliases · Tab to edit · ⌘N for new chat", "ss alias "),
                ("ss pre", "Pinned conversations · HJKL move · ⌘N new chat in a free slot", "ss pre"),
                ("ss pp [project]", "Latest four · Keep pinned positions · S switch projects · Return to pin", "ss pp"),
                ("cb", "Clipboard history", "cb "),
                ("pq [n]", "Paste queue: paste last n items in order", "pq "),
                ("hide [app]", "Hide a running app (⌘H)", "hide "),
                ("quit [app]", "Quit a running app", "quit "),
                ("; <title>", "Snippets: search by title", ";"),
                (";;", "Snippets: create new", ";;"),
                ("j <note>", "Quick note with timestamp", "j "),
                ("todo <text>", "Todo note", "todo "),
                ("j clear / j trash", "Clear notes to trash (7 days) / view trash", "j "),
                ("coffee [minutes]", "Stay awake: caffeinate -dim [-t seconds]", "coffee "),
                ("coffee off", "Stop caffeinate", "coffee off"),
                ("port <n>", "Who is using port n", "port "),
                ("port <n> kill", "Kill the process on port n", "port "),
                ("lo <name>", "Window layout template", "lo "),
                ("cfg lo", "Create or edit layouts with AI", "cfg lo"),
                ("/m h/l/k/j/f", "Tile window left/right/top/bottom or fill screen", "/m "),
            ] + sessionCommands + Self.commandShortcuts.map {
                ("\($0.command) · alias \($0.alias)", $0.description, $0.alias)
            } + [
                ("wi <keyword>", "Switch window", "wi "),
                ("po [n]", "Move window to screen n", "po "),
                ("mp [n]", "Move mouse to screen n", "mp "),
                ("rf <keyword>", "Recent files", "rf "),
                ("vc <keyword>", "VS Code projects", "vc "),
                ("yt / gh / gg <keyword>", "YouTube / GitHub / Google search", "gg "),
                ("ggi <keyword>", "Google search in Chrome Incognito · 无痕搜索", "ggi "),
                ("ai [prompt]", "AI history or generation", "ai "),
                ("cfg", "Settings: theme, AI, apps, layouts and plugins", "cfg "),
                ("cfg theme", "Preview and switch color themes", "cfg theme"),
                ("<url>?a=1&b=2", "Open URL, edit query params below", ""),
                ("lock / sleep / restart", "System commands · press Space after the name", ""),
            ]
            let shown = kw.isEmpty ? commands : commands.filter {
                $0.0.lowercased().contains(kw) || $0.1.lowercased().contains(kw)
            }
            items = shown.map { cmd in
                let name = cmd.2.prefix { $0 != " " }
                let hint = !name.isEmpty && name.allSatisfy(\.isLetter) ? " · \(name) + Space" : ""
                return Item(title: cmd.0, subtitle: cmd.1 + hint) { [weak self] in
                    guard !cmd.2.isEmpty else { return }
                    DispatchQueue.main.async {
                        guard let self, self.queryGeneration == generation else { return }
                        self.showPanel()
                        self.field.stringValue = cmd.2
                        self.update(query: cmd.2)
                    }
                }
            }
            reload(); return
        }
        if q.lowercased() == "j" || q.lowercased().hasPrefix("j ") ||
           q.lowercased() == "todo" || q.lowercased().hasPrefix("todo ") {
            let isTodo = q.lowercased().hasPrefix("todo")
            let rest = String(q.dropFirst(isTodo ? 4 : 1)).trimmingCharacters(in: .whitespaces)
            if rest.lowercased() == "clear" && !isTodo {
                let count = loadJNotes().count
                items = [Item(title: "Clear all notes (\(count))", subtitle: "Move to trash, kept for 7 days") { [weak self] in
                    guard let self else { return }
                    let fmt = ISO8601DateFormatter()
                    var trash = self.loadJNotes(trash: true)
                    trash = self.loadJNotes().map { var n = $0; n.deletedAt = fmt.string(from: Date()); return n } + trash
                    self.saveJNotes(trash, trash: true)
                    self.saveJNotes([])
                }]
            } else if rest.lowercased() == "trash" && !isTodo {
                let trash = loadJNotes(trash: true)
                items = trash.isEmpty
                    ? [Item(title: "Trash is empty", subtitle: "Cleared notes stay here for 7 days", action: {})]
                    : trash.prefix(30).map { note in
                        Item(title: note.text, subtitle: "Trash · " + jNoteSubtitle(note)) { [weak self] in
                            self?.copyToClipboard(note.text)
                        }
                    }
            } else if rest.isEmpty {
                let notes = loadJNotes()
                items = notes.isEmpty
                    ? [Item(title: "Type j <note> to start", subtitle: "e.g. j login failure may be cookie SameSite config", action: {})]
                    : notes.prefix(30).map { note in
                        Item(title: note.text, subtitle: jNoteSubtitle(note)) { [weak self] in
                            self?.copyToClipboard(note.text)
                        }
                    }
            } else {
                let kind = isTodo ? "todo" : "note"
                let appName = previousApp?.localizedName ?? ""
                var rows: [Item] = [Item(title: "Save: \(rest)",
                                         subtitle: "\(kind) · timestamp auto-saved\(appName.isEmpty ? "" : " · " + appName)") { [weak self] in
                    self?.addJNote(text: rest, kind: kind)
                }]
                let kw = rest.lowercased()
                let hits = loadJNotes().filter { $0.text.lowercased().contains(kw) }
                for note in hits.prefix(20) {
                    rows.append(Item(title: note.text, subtitle: jNoteSubtitle(note)) { [weak self] in
                        self?.copyToClipboard(note.text)
                    })
                }
                items = rows
            }
            reload(); return
        }
        if q.lowercased() == "coffee" || q.lowercased().hasPrefix("coffee ") {
            let arg = String(q.dropFirst(6)).trimmingCharacters(in: .whitespaces).lowercased()
            if arg == "off" || arg == "stop" {
                items = [Item(title: "Coffee 关", subtitle: "kill caffeinate") { [weak self] in
                    self?.coffeeProcess?.terminate()
                    self?.coffeeProcess = nil
                    self?.coffeeUntil = nil
                }]
            } else if !arg.isEmpty && arg != "inf" && arg != "0" && !(1...(Int.max / 60)).contains(Int(arg) ?? 0) {
                items = [Item(title: "coffee 30 / coffee inf / coffee off", subtitle: "caffeinate -dim [-t 秒]", action: {})]
            } else {
                let minutes = Int(arg)
                let infinite = arg.isEmpty || arg == "inf" || arg == "0"
                let cmd = infinite ? "caffeinate -dim" : "caffeinate -dim -t \((minutes ?? 30) * 60)"
                let title = infinite ? "Coffee 无限（不休眠）" : "Coffee \(minutes ?? 30) 分钟"
                items = [Item(title: title, subtitle: cmd) { [weak self] in
                    guard let self else { return }
                    self.coffeeProcess?.terminate()
                    let proc = Process()
                    proc.executableURL = URL(fileURLWithPath: "/usr/bin/caffeinate")
                    proc.arguments = infinite ? ["-dim"] : ["-dim", "-t", String((minutes ?? 30) * 60)]
                    try? proc.run()
                    self.coffeeProcess = proc
                    self.coffeeUntil = infinite ? nil : Date().addingTimeInterval(Double((minutes ?? 30) * 60))
                }]
                if let until = coffeeUntil, until > Date(), coffeeProcess?.isRunning == true {
                    let remain = Int(until.timeIntervalSinceNow / 60)
                    items.append(Item(title: "Coffee 还剩约 \(remain) 分钟", subtitle: "coffee off 可关", action: {}))
                } else if coffeeProcess?.isRunning == true {
                    items.append(Item(title: "Coffee 无限运行中", subtitle: "coffee off 可关", action: {}))
                }
            }
            reload(); return
        }
        let showTheme = lowerQ == "cfg theme" || lowerQ == "/cfg theme"
        if lowerQ == "cfg tr" || lowerQ == "/cfg tr" {
            items = [Item(title: "翻译设置", subtitle: "选择翻译服务、目标语言和翻译偏好") { [weak self] in
                self?.openConfig(showTranslation: true)
            }]
            reload(); return
        }
        if lowerQ == "cfg lo" || lowerQ == "/cfg lo" {
            items = [Item(title: "窗口布局", subtitle: "用 AI 创建或修改 lo 布局") { [weak self] in
                self?.openConfig(showLayouts: true)
            }]
            reload(); return
        }
        if lowerQ == "cfg" || lowerQ == "/cfg" || showTheme {
            let subtitle = showTheme ? "回车预览和切换主题" : "回车打开设置（AI / 翻译 / 应用 / 布局 / 插件 / 主题）"
            items = [Item(title: showTheme ? "Spark 主题" : "Spark 设置", subtitle: subtitle) { [weak self] in
                self?.openConfig(showTheme: showTheme)
            }]
            reload(); return
        }
        if q == "ai --clear" || q == "/ai --clear" {
            items = [Item(title: "Clear all AI history", subtitle: "回车清空全部 AI 记录") { [weak self] in
                self?.aiHistoryEpoch = UUID()
                self?.aiLoading = false
                self?.aiResult = ""
                self?.saveAIHistory([])
            }]
            reload(); return
        }
        if q == "ai" || q == "/ai" {
            let hist = loadAIHistory()
            displayedHistory = hist
            items = hist.map { e in
                Item(title: e.prompt, subtitle: String(e.result.prefix(80)).replacingOccurrences(of: "\n", with: " "),
                     preview: e.result) { [weak self] in
                    self?.copyToClipboard(e.result)
                }
            }
            if items.isEmpty {
                items = [Item(title: "还没有 AI 记录", subtitle: "ai 后面跟问题生成", action: {})]
            }
            reload(); return
        }
        if q.hasPrefix("ai ") || q.hasPrefix("/ai ") {
            let prompt = String(q.dropFirst(q.hasPrefix("/ai ") ? 4 : 3))
            if (aiResult.isEmpty && !aiLoading) || prompt != aiPrompt {
                items = [Item(title: "AI 生成: " + prompt, subtitle: "回车生成", keepsPanelOpen: true) { [weak self] in self?.runAI(prompt: prompt) }]
            } else if aiLoading {
                items = [Item(title: "生成中…", subtitle: "AI 正在生成", keepsPanelOpen: true, action: {})]
            } else {
                let result = aiResult
                items = [Item(title: String(result.prefix(80)).replacingOccurrences(of: "\n", with: " "),
                              subtitle: "回车复制结果", preview: result) { [weak self] in
                    self?.copyToClipboard(result)
                }]
            }
            reload(); return
        }
        if q.lowercased() == "muse" || q.lowercased().hasPrefix("muse ") {
            let msg = String(q.dropFirst(4)).trimmingCharacters(in: .whitespaces)
            if msg.isEmpty {
                items = [Item(title: "muse <message>", subtitle: "Send to Muse main chat", action: {})]
            } else {
                items = [Item(title: "Send to Muse: \(msg)", subtitle: "Enter to send") { [weak self] in
                    self?.sendToMuse(msg)
                }]
            }
            table.reloadData()
            table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
            return
        }

        if q.lowercased() == "lo" || q.lowercased().hasPrefix("lo ") {
            let kw = String(q.dropFirst(2)).trimmingCharacters(in: .whitespaces).lowercased()
            let templates = loadLayouts().filter { kw.isEmpty || $0.name.lowercased().contains(kw) }
            items = templates.map { t in
                Item(title: "布局 \(t.name)", subtitle: t.layout.map { $0.app }.joined(separator: " | ")) { [weak self] in
                    self?.applyLayout(t)
                }
            }
            if items.isEmpty {
                items = [Item(title: "没有匹配的布局", subtitle: "回车打开布局设置，用 AI 创建或编辑") { [weak self] in
                    self?.openConfig(showLayouts: true)
                }]
            }
            table.reloadData()
            table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
            return
        }

        if q.lowercased() == "pq" || q.lowercased().hasPrefix("pq ") {
            let numStr = String(q.dropFirst(2)).trimmingCharacters(in: .whitespaces)
            let n = max(0, Int(numStr) ?? 10)
            let recent = Array(clipboardHistory.prefix(n).reversed())
            items = [Item(title: "顺序粘贴最近 \(recent.count) 条", subtitle: "回车开始，之后每次 Cmd+V 粘下一条，复制新内容自动取消") { [weak self] in
                self?.armPasteQueue(recent)
            }]
            // Preview rows: Enter on a row removes it from the queue.
            for (i, entry) in recent.enumerated() {
                let preview = String(entry.prefix(60)).replacingOccurrences(of: "\n", with: " ")
                items.append(Item(title: "\(i + 1). \(preview)", subtitle: "回车从队列删除这一条") { [weak self] in
                    guard let self else { return }
                    var q = recent
                    q.remove(at: i)
                    self.armPasteQueue(q)
                })
            }
            table.reloadData()
            table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
            return
        }

        if let scope {
            sessionScope = scope
            showSessions(String(q.dropFirst(2)).trimmingCharacters(in: .whitespaces))
            return
        }
        let appCommand = lowerQ.prefix { $0 != " " }
        if appCommand == "hide" || appCommand == "quit" {
            let hiding = appCommand == "hide"
            let kw = lowerQ.dropFirst(appCommand.count).trimmingCharacters(in: .whitespaces)
            let running = NSWorkspace.shared.runningApplications.filter {
                $0.activationPolicy == .regular &&
                $0.bundleIdentifier != Bundle.main.bundleIdentifier &&
                (!hiding || !$0.isHidden) &&
                (kw.isEmpty || ($0.localizedName ?? "").lowercased().contains(kw))
            }
            items = running.map { app in
                if hiding {
                    return Item(title: "Hide \(app.localizedName ?? "?")", subtitle: "回车隐藏这个 app（⌘H），保持运行") { [weak self] in
                        // Restoring focus to the app we just hid would reveal it again.
                        if self?.previousApp == app { self?.previousApp = nil }
                        app.hide()
                    }
                }
                return Item(title: "Quit \(app.localizedName ?? "?")", subtitle: "回车关闭这个 app") {
                    app.terminate()
                }
            }
            if items.isEmpty {
                let title = hiding ? "没有匹配的可隐藏 app" : "没有匹配的运行中 app"
                items = [Item(title: title, subtitle: "\(appCommand) 后面跟 app 名", action: {})]
            }
            reload(); return
        }
        if q.lowercased() == "po" || q.lowercased().hasPrefix("po ") {
            let numStr = String(q.dropFirst(2)).trimmingCharacters(in: .whitespaces)
            let targetIdx = Int(numStr)
            items = [Item(title: targetIdx.map { "传送到第 \($0) 块屏幕" } ?? "传送到下一块屏幕",
                          subtitle: NSScreen.screens.enumerated().map { "\($0.offset + 1): \(Int($0.element.frame.width))x\(Int($0.element.frame.height))" }.joined(separator: "  ")) { [weak self] in
                self?.portalCurrent(targetIndex: targetIdx)
            }]
            table.reloadData()
            table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
            return
        }

        if q.lowercased() == "/m" || q.lowercased().hasPrefix("/m ") {
            let dir = String(q.dropFirst(2)).trimmingCharacters(in: .whitespaces).lowercased()
            let map: [String: (String, String)] = ["h": ("贴左", "left"), "l": ("贴右", "right"),
                                                   "k": ("上半", "top"), "j": ("下半", "bottom"),
                                                   "h3": ("左三分之一", "left3"), "l3": ("右三分之一", "right3"),
                                                   "c3": ("中三分之一", "center3"), "c": ("居中一半", "center"), "f": ("全屏", "full")]
            if let (name, side) = map[dir] {
                let target = previousApp?.localizedName ?? "No active app"
                let detail = AXIsProcessTrusted() ? "/m \(dir) · \(target)" : "Spark needs Accessibility access"
                items = [Item(title: "窗口\(name)", subtitle: detail) { [weak self] in self?.tileCurrent(side) }]
            } else {
                items = map.sorted { $0.key < $1.key }.map { key, val in
                    Item(title: "/m \(key) 窗口\(val.0)", subtitle: "Vim 方向") { [weak self] in self?.tileCurrent(val.1) }
                }
            }
            table.reloadData()
            table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
            return
        }

        if q.lowercased() == "wi" || q.lowercased().hasPrefix("wi ") {
            let kw = String(q.dropFirst(2)).trimmingCharacters(in: .whitespaces).lowercased()
            var wins: [(app: NSRunningApplication, window: AXUIElement, title: String)] = []
            for app in NSWorkspace.shared.runningApplications where app.activationPolicy == .regular {
                let axApp = AXUIElementCreateApplication(app.processIdentifier)
                var value: CFTypeRef?
                guard AXUIElementCopyAttributeValue(axApp, kAXWindowsAttribute as CFString, &value) == .success,
                      let windows = value as? [AXUIElement] else { continue }
                for w in windows {
                    var t: CFTypeRef?
                    AXUIElementCopyAttributeValue(w, kAXTitleAttribute as CFString, &t)
                    let title = (t as? String) ?? ""
                    wins.append((app, w, title))
                }
            }
            let filtered = kw.isEmpty ? wins : wins.filter {
                fuzzyScore(query: kw, target: ($0.title + " " + ($0.app.localizedName ?? "")).lowercased()) != nil
            }
            items = filtered.prefix(30).map { entry in
                Item(title: "\(entry.app.localizedName ?? "") - \(entry.title)", subtitle: "回车切换到这个窗口") {
                    entry.app.activate()
                    AXUIElementPerformAction(entry.window, kAXRaiseAction as CFString)
                    AXUIElementSetAttributeValue(entry.window, kAXMainAttribute as CFString, kCFBooleanTrue)
                }
            }
            if items.isEmpty {
                let running = NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular }
                let matched = running.filter { app in
                    var hay = (app.localizedName ?? "").lowercased()
                    if let url = app.bundleURL, let bundle = Bundle(url: url) {
                        for key in ["CFBundleDisplayName", "CFBundleName"] {
                            if let v = bundle.object(forInfoDictionaryKey: key) as? String { hay += " " + v.lowercased() }
                        }
                        if let bid = bundle.bundleIdentifier { hay += " " + bid.lowercased() }
                    }
                    return kw.isEmpty || fuzzyScore(query: kw, target: hay) != nil
                }
                items = matched.map { app in
                    Item(title: app.localizedName ?? "", subtitle: "回车切换到这个 app", opensApp: true) {
                        app.activate(options: [.activateAllWindows])
                        let axApp = AXUIElementCreateApplication(app.processIdentifier)
                        var value: CFTypeRef?
                        if AXUIElementCopyAttributeValue(axApp, kAXWindowsAttribute as CFString, &value) == .success,
                           let windows = value as? [AXUIElement], let w = windows.first {
                            AXUIElementPerformAction(w, kAXRaiseAction as CFString)
                            AXUIElementSetAttributeValue(w, kAXMainAttribute as CFString, kCFBooleanTrue)
                        }
                        if let url = app.bundleURL { NSWorkspace.shared.open(url) }
                    }
                }
            }
            if items.isEmpty { items = [Item(title: "没找到窗口", subtitle: "wi + 标题关键词", action: {})] }
            table.reloadData()
            table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
            return
        }

        if q.lowercased() == "rf" || q.lowercased().hasPrefix("rf ") {
            let kw = String(q.dropFirst(2)).trimmingCharacters(in: .whitespaces).lowercased()
            let query = NSMetadataQuery()
            query.predicate = NSPredicate(format: "kMDItemLastUsedDate >= %@", Date(timeIntervalSinceNow: -14*24*3600) as NSDate)
            query.searchScopes = [NSMetadataQueryUserHomeScope]
            query.sortDescriptors = [NSSortDescriptor(key: "kMDItemLastUsedDate", ascending: false)]
            // The nested run loop can deliver another command or dismiss the panel.
            gatheringFiles = true
            defer {
                query.stop()
                if generation == queryGeneration { gatheringFiles = false }
            }
            query.start()
            // Wait briefly for results (metadata query is async; poll runloop).
            let deadline = Date(timeIntervalSinceNow: 0.6)
            while generation == queryGeneration && query.isGathering && Date() < deadline {
                RunLoop.current.run(mode: .default, before: Date(timeIntervalSinceNow: 0.05))
            }
            guard generation == queryGeneration else { return }
            query.disableUpdates()
            var files: [(name: String, path: String)] = []
            for i in 0..<min(query.resultCount, 200) {
                guard let item = query.result(at: i) as? NSMetadataItem,
                      let path = item.value(forAttribute: "kMDItemPath") as? String,
                      let name = item.value(forAttribute: "kMDItemDisplayName") as? String else { continue }
                if path.contains("/Library/") || path.contains("/.Trash/") { continue }
                var isDir: ObjCBool = false
                FileManager.default.fileExists(atPath: path, isDirectory: &isDir)
                if isDir.boolValue { continue }
                files.append((name, path))
                if files.count >= 50 { break }
            }
            let filtered = kw.isEmpty ? files : files.filter {
                fuzzyScore(query: kw, target: $0.name.lowercased()) != nil
            }
            items = filtered.prefix(30).map { f in
                Item(title: f.name, subtitle: f.path) {
                    NSWorkspace.shared.open(URL(fileURLWithPath: f.path))
                }
            }
            if items.isEmpty { items = [Item(title: "没找到最近文件", subtitle: "rf + 关键词", action: {})] }
            table.reloadData()
            table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
            return
        }

        if q.lowercased() == "port" || q.lowercased().hasPrefix("port ") {
            let rest = String(q.dropFirst(4)).trimmingCharacters(in: .whitespaces)
            let wantKill = rest.lowercased().hasSuffix(" kill")
            let numStr = wantKill ? String(rest.dropLast(5)).trimmingCharacters(in: .whitespaces) : rest
            if let port = Int(numStr), (1...65535).contains(port) {
                let listeners: [(name: String, pid: Int32)]
                do { listeners = try Self.portListeners(port) } catch {
                    items = [Item(title: "无法查询端口", subtitle: error.localizedDescription, action: {})]
                    reload(); return
                }
                if listeners.isEmpty {
                    items = [Item(title: "端口 \(port) 没人占", subtitle: "空闲", action: {})]
                } else {
                    items = listeners.map { listener in
                        Item(title: "\(listener.name) (PID \(listener.pid)) 占着 \(port)",
                             subtitle: wantKill ? "回车杀掉这个进程" : "要杀在后面加 kill") {
                            // The process may have exited or stopped listening while the result was visible.
                            let pidInt = listener.pid
                            guard wantKill, pidInt > 1, let current = try? Self.portListeners(port),
                                  current.contains(where: { $0.pid == pidInt && $0.name == listener.name }) else { return }
                            kill(pidInt, SIGTERM)
                        }
                    }
                }
            } else {
                items = [Item(title: "port + 端口号", subtitle: "例如 port 3000", action: {})]
            }
            table.reloadData()
            table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
            return
        }

        if q.lowercased() == "mp" || q.lowercased().hasPrefix("mp ") {
            let numStr = String(q.dropFirst(2)).trimmingCharacters(in: .whitespaces)
            let targetIdx = Int(numStr)
            items = [Item(title: targetIdx.map { "鼠标跳到第 \($0) 块屏幕" } ?? "鼠标跳到下一块屏幕",
                          subtitle: NSScreen.screens.enumerated().map { "\($0.offset + 1): \(Int($0.element.frame.width))x\(Int($0.element.frame.height))" }.joined(separator: "  ")) {
                let screens = NSScreen.screens
                guard screens.count > 1 else { return }
                let target: NSScreen
                if let idx = targetIdx, idx >= 1, idx <= screens.count {
                    target = screens[idx - 1]
                } else {
                    let mouse = NSEvent.mouseLocation
                    let cur = screens.firstIndex(where: { $0.frame.contains(mouse) }) ?? 0
                    target = screens[(cur + 1) % screens.count]
                }
                let center = CGPoint(x: target.frame.midX, y: target.frame.midY)
                // CGWarpMouseCursorPosition uses top-left origin of primary screen.
                let primaryH = screens[0].frame.height
                CGWarpMouseCursorPosition(CGPoint(x: center.x, y: primaryH - center.y))
            }]
            table.reloadData()
            table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
            return
        }

        if q.lowercased() == "vc" || q.lowercased().hasPrefix("vc ") {
            let kw = String(q.dropFirst(2)).trimmingCharacters(in: .whitespaces).lowercased()
            // VS Code recent workspaces from storage.json
            let storagePath = NSHomeDirectory() + "/Library/Application Support/Code/User/globalStorage/storage.json"
            var projects: [(name: String, path: String)] = []
            if let data = try? Data(contentsOf: URL(fileURLWithPath: storagePath)),
               let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let profile = json["profileAssociations"] as? [String: Any],
               let workspaces = profile["workspaces"] as? [String: Any] {
                for key in workspaces.keys {
                    var path = key
                    if path.hasPrefix("file://") {
                        path = URL(string: path)?.path ?? path
                    }
                    let name = (path as NSString).lastPathComponent
                    if !name.isEmpty { projects.append((name, path)) }
                }
            }
            // Fallback: scan ~/Desktop/repo
            if projects.isEmpty {
                let repoDir = NSHomeDirectory() + "/Desktop/repo"
                if let dirs = try? FileManager.default.contentsOfDirectory(atPath: repoDir) {
                    projects = dirs.map { ($0, repoDir + "/" + $0) }
                }
            }
            let filtered = kw.isEmpty ? projects : projects.filter {
                fuzzyScore(query: kw, target: $0.name.lowercased()) != nil
            }
            items = filtered.prefix(30).map { proj in
                Item(title: proj.name, subtitle: proj.path) {
                    let task = Process()
                    task.executableURL = URL(fileURLWithPath: "/usr/bin/open")
                    task.arguments = ["-a", "Visual Studio Code", proj.path]
                    try? task.run()
                }
            }
            if items.isEmpty { items = [Item(title: "没找到项目", subtitle: "vc + 项目名", action: {})] }
            table.reloadData()
            table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
            return
        }

        if q.lowercased() == "bt" || q.lowercased().hasPrefix("bt ") {
            let chrome = NSRunningApplication.runningApplications(withBundleIdentifier: "com.google.Chrome")
                .first { !$0.isTerminated }
            if chromeTabsApp != chrome {
                chromeTabsApp = chrome
                chromeTabsCache = []
                chromeTabsCacheAt = nil
                chromeTabsError = ""
                chromeTabsLoading = false
            }
            guard let chrome else {
                items = [Item(title: "Chrome 未打开", subtitle: "请先打开 Google Chrome，再搜索标签页", action: {})]
                table.reloadData()
                table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
                return
            }
            let kw = String(q.dropFirst(2)).trimmingCharacters(in: .whitespaces).lowercased()
            let stale = chromeTabsCacheAt.map { Date().timeIntervalSince($0) > 2 } ?? true
            if stale && !chromeTabsLoading {
                chromeTabsLoading = true
                DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                    let script = """
                    if application "Google Chrome" is not running then return ""
                    tell application "Google Chrome"
                        set out to ""
                        set wi to 0
                        repeat with w in windows
                            set wi to wi + 1
                            set ti to 0
                            repeat with t in tabs of w
                                set ti to ti + 1
                                set out to out & wi & "\t" & ti & "\t" & (title of t) & "\t" & (URL of t) & "\n"
                            end repeat
                        end repeat
                        return out
                    end tell
                    """
                    var tabs: [(win: Int, tab: Int, title: String, url: String)] = []
                    var scriptError = ""
                    if let appleScript = NSAppleScript(source: script) {
                        var error: NSDictionary?
                        let result = appleScript.executeAndReturnError(&error)
                        if let error { scriptError = "\(error[NSAppleScript.errorMessage] ?? error)" }
                        if let out = result.stringValue {
                            for line in out.split(separator: "\n") {
                                let parts = line.split(separator: "\t", maxSplits: 3)
                                if parts.count == 4, let wi = Int(parts[0]), let ti = Int(parts[1]) {
                                    tabs.append((wi, ti, String(parts[2]), String(parts[3])))
                                }
                            }
                        }
                    }
                    DispatchQueue.main.async {
                        guard let self, self.chromeTabsApp == chrome else { return }
                        self.chromeTabsCache = tabs
                        self.chromeTabsError = scriptError
                        self.chromeTabsCacheAt = Date()
                        self.chromeTabsLoading = false
                        let command = self.field.stringValue.lowercased().split(separator: " ").first
                        if (command == "bt" && Self.hasCommandSpace(self.field.stringValue)) || command == "/bt" {
                            self.update(query: self.field.stringValue)
                        }
                    }
                }
            }
            let tabs = chromeTabsCache
            let filtered = kw.isEmpty ? tabs : tabs.filter {
                fuzzyScore(query: kw, target: ($0.title + " " + $0.url).lowercased()) != nil
            }
            items = filtered.prefix(30).map { entry in
                Item(title: entry.title, subtitle: entry.url, opensApp: true) {
                    let jump = """
                    tell application "Google Chrome"
                        activate
                        set active tab index of window \(entry.win) to \(entry.tab)
                        set index of window \(entry.win) to 1
                    end tell
                    """
                    NSAppleScript(source: jump)?.executeAndReturnError(nil)
                }
            }
            if items.isEmpty {
                items = [Item(title: chromeTabsLoading ? "Loading tabs..." : "没找到标签页",
                              subtitle: chromeTabsError.isEmpty ? "bt + 关键词（Chrome 需在运行）" : chromeTabsError,
                              action: {})]
            }
            table.reloadData()
            table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
            return
        }

        // Keep private search separate from quicklinks so it cannot fall back to a regular window.
        if q.lowercased() == "ggi" || q.lowercased().hasPrefix("ggi ") {
            let keywords = String(q.dropFirst(3)).trimmingCharacters(in: .whitespacesAndNewlines)
            if keywords.isEmpty {
                items = [Item(title: "Google 无痕搜索", subtitle: "请输入搜索关键词", action: {})]
            } else {
                items = [Item(title: "Google 无痕搜索：\(keywords)", subtitle: "回车在 Chrome 无痕窗口中搜索",
                              opensApp: true) { [weak self] in
                    self?.field.stringValue = ""
                    self?.lastQuery = ""
                    self?.items = []
                    DispatchQueue.main.async { self?.openIncognitoSearch(keywords) }
                }]
            }
            reload()
            return
        }

        // Quicklinks: yt / gh / gg + space + keyword
        let quicklinks: [(String, String, String)] = [
            ("yt", "YouTube 搜索", "https://www.youtube.com/results?search_query="),
            ("gh", "GitHub 搜索", "https://github.com/search?q="),
            ("gg", "Google 搜索", "https://www.google.com/search?q="),
        ]
        for (prefix, name, base) in quicklinks {
            if q.lowercased() == prefix {
                items = [Item(title: name, subtitle: "请输入搜索关键词", action: {})]
                reload()
                return
            }
            guard q.lowercased().hasPrefix(prefix + " ") else { continue }
            let kw = String(q.dropFirst(prefix.count + 1))
            if !kw.isEmpty {
                guard let encoded = Self.encodedSearchTerm(kw) else { continue }
                items = [Item(title: "\(name)：\(kw)", subtitle: "回车用默认浏览器打开") {
                    if let url = URL(string: base + encoded) { NSWorkspace.shared.open(url) }
                }]
                table.reloadData()
                table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
                return
            }
        }

        if q.lowercased() == "/c" || q.lowercased().hasPrefix("/c ") {
            let kw = String(q.dropFirst(2)).trimmingCharacters(in: .whitespaces).lowercased()
            let matched = kw.isEmpty ? clipboardHistory :
                clipboardHistory.filter { $0.lowercased().contains(kw) }
            items = matched.map { text in
                let oneLine = text.replacingOccurrences(of: "\n", with: " ")
                return Item(title: String(oneLine.prefix(80)),
                            subtitle: "回车复制 · \(text.count) 字符") { [weak self] in
                    self?.copyToClipboard(text)
                }
            }
            if items.isEmpty {
                items = [Item(title: "剪贴板历史是空的", subtitle: "复制点东西再来（Spark 重启后历史清空）", action: {})]
            }
            table.reloadData()
            table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
            return
        }

        if q.lowercased() == "/b" || q.lowercased().hasPrefix("/b ") {
            let kw = String(q.dropFirst(2)).trimmingCharacters(in: .whitespaces).lowercased()
            loadBookmarks()
            let matched: [(title: String, url: String)]
            if kw.isEmpty {
                matched = Array(bookmarks.prefix(30))
            } else {
                matched = bookmarks.compactMap { bm -> (bm: (title: String, url: String), score: Int)? in
                    let s1 = fuzzyScore(query: kw, target: bm.title.lowercased())
                    let s2 = fuzzyScore(query: kw, target: bm.url.lowercased()).map { $0 - 5 }
                    guard let score = [s1, s2].compactMap({ $0 }).max() else { return nil }
                    return (bm, score)
                }.sorted { $0.score > $1.score }.prefix(30).map { $0.bm }
            }
            items = matched.map { bm in
                Item(title: bm.title.isEmpty ? bm.url : bm.title, subtitle: bm.url) {
                    if let u = URL(string: bm.url) { NSWorkspace.shared.open(u) }
                }
            }
            if items.isEmpty {
                items = [Item(title: "没找到书签", subtitle: bookmarks.isEmpty ? "Chrome 书签文件读不到" : "换个关键词", action: {})]
            }
            table.reloadData()
            table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
            return
        }

        if q.lowercased() == "tr" || q.lowercased().hasPrefix("tr ") {
            showTranslation(query: q)
            return
        }

        showAppResults(raw)
    }

    private func showAppResults(_ raw: String, preserving selected: Item? = nil) {
        let q = raw.trimmingCharacters(in: .whitespaces)
        var result: [Item] = []
        if let url = detectURL(q) {
            result.append(Item(title: "打开 \(url.absoluteString)", subtitle: "回车用默认浏览器打开") {
                NSWorkspace.shared.open(url)
            })
            // URL query params expanded below: edit them, then jump to the rebuilt URL.
            if let comps = URLComponents(url: url, resolvingAgainstBaseURL: false),
               let params = comps.queryItems, !params.isEmpty {
                result.append(Item(title: "编辑 query 参数（\(params.count) 个）", subtitle: "改完点 Open 跳转") { [weak self] in
                    DispatchQueue.main.async { self?.openURLEditor(url: url, focusIndex: nil) }
                })
                for (i, param) in params.enumerated() {
                    result.append(Item(title: "\(param.name) = \(param.value ?? "")",
                                       subtitle: "query 参数 · 回车编辑这一项") { [weak self] in
                        DispatchQueue.main.async { self?.openURLEditor(url: url, focusIndex: i) }
                    })
                }
            }
        }
        if let calc = Calculator.evaluate(q) {
            result.append(Item(title: "= \(calc)", subtitle: "回车复制结果") { [weak self] in
                self?.copyToClipboard(calc)
            })
        }
        // "safari /m h" -> open app + tile its window. Known prefixes excluded.
        var moveSide: String? = nil
        var appQuery = q
        let knownPrefixes = ["tr ", "yt ", "gh ", "gg ", "ggi ", "lo ", "pq", "po", "/b", "/c", "/m"]
        if let range = q.lowercased().range(of: " /m "),
           !knownPrefixes.contains(where: { q.lowercased().hasPrefix($0) }) {
            let dir = String(q[range.upperBound...]).trimmingCharacters(in: .whitespaces).lowercased()
            let sideMap = ["h": "left", "l": "right", "k": "top", "j": "bottom",
                           "h3": "left3", "l3": "right3", "c3": "center3", "c": "center", "f": "full"]
            if let side = sideMap[dir] {
                moveSide = side
                appQuery = String(q[..<range.lowerBound])
            }
        }
        let lower = appQuery.lowercased()
        let counts = usageCounts
        let ranked: [SearchApp]
        if lower.isEmpty {
            ranked = apps.map { app in
                (app, (counts[app.path] ?? 0) + (runningPaths.contains(app.path) ? 1000 : 0))
            }.sorted { $0.1 > $1.1 }.map { $0.0 }
        } else {
            let letters = Array(lower)
            let preferred = appChoices[lower]
            ranked = apps.compactMap { app -> (app: SearchApp, score: SearchApp.Score)? in
                guard var score = app.score(lower, letters: letters) else { return nil }
                if app.path == preferred { score.tier = .remembered }
                // Prefer the running copy on exact ties, above the capped usage bonus.
                if score.tier == .exact && runningPaths.contains(app.path) { score.quality += 21 }
                score.quality += min(counts[app.path] ?? 0, 20)
                return (app, score)
            }.sorted { $0.score > $1.score }.map { $0.app }
        }
        let limit = 30
        var matched = Array(ranked.prefix(limit))
        // A new match can push the selected app just below the display limit.
        if let selected, selected.opensApp, ranked.count > limit,
           let displaced = ranked.dropFirst(limit).first(where: { $0.path == selected.subtitle }) {
            matched[limit - 1] = displaced
        }
        for app in matched {
            result.append(Item(title: app.name + (moveSide != nil ? " + 移动窗口" : ""), subtitle: app.path, opensApp: true) { [weak self] in
                self?.recordUse(app.path, query: lower)
                if let running = NSWorkspace.shared.runningApplications.first(where: { $0.bundleURL?.path == app.path }) {
                    running.unhide()
                    running.activate(options: [.activateAllWindows])
                    let axApp = AXUIElementCreateApplication(running.processIdentifier)
                    var value: CFTypeRef?
                    if AXUIElementCopyAttributeValue(axApp, kAXWindowsAttribute as CFString, &value) == .success,
                       let windows = value as? [AXUIElement], let w = windows.first {
                        AXUIElementPerformAction(w, kAXRaiseAction as CFString)
                        AXUIElementSetAttributeValue(w, kAXMainAttribute as CFString, kCFBooleanTrue)
                    }
                    NSWorkspace.shared.open(URL(fileURLWithPath: app.path))
                } else {
                    NSWorkspace.shared.open(URL(fileURLWithPath: app.path))
                }
                if let side = moveSide { self?.tileApp(path: app.path, side: side) }
            })
        }
        if !lower.isEmpty && Self.hasCommandSpace(raw) {
            for cmd in systemCommands {
                if fuzzyScore(query: lower, target: cmd.keywords) != nil {
                    result.append(Item(title: cmd.title, subtitle: cmd.subtitle, action: cmd.action))
                }
            }
        }
        if result.isEmpty {
            result = [Item(title: "没找到", subtitle: "试试 tr + 文字翻译，或输入算式", action: {})]
        }
        items = result
        displayedAppQuery = raw
        table.reloadData()
        let row = selected.flatMap { previous in
            items.firstIndex { $0.title == previous.title && $0.subtitle == previous.subtitle }
        } ?? 0
        table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        if selected != nil { table.scrollRowToVisible(row) }
    }

    // Subsequence fuzzy match: chars must appear in order.
    // Score: consecutive matches and word-start matches rank higher.
    func fuzzyScore(query: String, target: String) -> Int? {
        let q = Array(query), t = Array(target)
        var qi = 0, score = 0, lastMatch = -2
        for (ti, ch) in t.enumerated() {
            guard qi < q.count else { break }
            if ch == q[qi] {
                score += 10
                if ti == lastMatch + 1 { score += 15 }              // consecutive
                if ti == 0 || t[ti - 1] == " " || t[ti - 1] == "-" { score += 20 }  // word start
                lastMatch = ti
                qi += 1
            }
        }
        guard qi == q.count else { return nil }
        return score - t.count  // shorter names rank higher
    }

    // Clipboard history: poll changeCount every 0.5s, keep last 50 texts
    // in memory only. Skips concealed content (password managers mark it
    // org.nspasteboard.ConcealedType).
    // pq: put first item on clipboard; each Cmd+V advances to the next.
    func armPasteQueue(_ queue: [String]) {
        pasteQueue = queue
        pasteQueueIndex = 0
        advancePasteQueue()
    }
    func advancePasteQueue() {
        guard pasteQueueIndex < pasteQueue.count else { pasteQueue = []; pasteQueueIndex = 0; return }
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(pasteQueue[pasteQueueIndex], forType: .string)
        lastChangeCount = pb.changeCount
        pasteQueueIndex += 1
    }
    func installPasteQueueMonitor() {
        observeGlobal(.keyDown) { [weak self] event in
            guard let self, !self.pasteQueue.isEmpty,
                  event.modifierFlags.contains(.command),
                  event.charactersIgnoringModifiers?.lowercased() == "v" else { return }
            self.schedulePasteAdvance()
        }
    }

    private func schedulePasteAdvance() {
        let change = lastChangeCount
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in
            guard let self, !self.pasteQueue.isEmpty, self.lastChangeCount == change,
                  NSPasteboard.general.changeCount == change else { return }
            self.advancePasteQueue()
        }
    }

    func startClipboardWatcher() {
        guard clipboardTimer == nil else { return }
        installPasteQueueMonitor()
        clipboardTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            guard let self else { return }
            let pb = NSPasteboard.general
            guard pb.changeCount != self.lastChangeCount else { return }
            self.lastChangeCount = pb.changeCount
            if !self.pasteQueue.isEmpty { self.pasteQueue = []; self.pasteQueueIndex = 0 }
            let types = pb.types?.map { $0.rawValue } ?? []
            if types.contains("org.nspasteboard.ConcealedType") { return }
            guard let text = pb.string(forType: .string),
                  !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  text.count <= 10000 else { return }
            self.clipboardHistory.removeAll { $0 == text }
            self.clipboardHistory.insert(text, at: 0)
            if self.clipboardHistory.count > 50 {
                self.clipboardHistory = Array(self.clipboardHistory.prefix(50))
            }
        }
    }

    func visibleWindows() -> [AXUIElement] {
        var result: [AXUIElement] = []
        for app in NSWorkspace.shared.runningApplications where app.activationPolicy == .regular {
            if app.bundleIdentifier == Bundle.main.bundleIdentifier { continue }
            let axApp = AXUIElementCreateApplication(app.processIdentifier)
            var value: CFTypeRef?
            if AXUIElementCopyAttributeValue(axApp, kAXWindowsAttribute as CFString, &value) == .success,
               let windows = value as? [AXUIElement] {
                for w in windows {
                    var minVal: CFTypeRef?
                    AXUIElementCopyAttributeValue(w, kAXMinimizedAttribute as CFString, &minVal)
                    if (minVal as? Bool) != true { result.append(w) }
                }
            }
        }
        return result
    }
    func setWindow(_ w: AXUIElement, frame: NSRect, screen: NSScreen) {
        // AX coords top-left origin
        var pos = WindowTiling.flip(frame, primaryTop: NSScreen.screens.first?.frame.maxY ?? screen.frame.maxY).origin
        var size = CGSize(width: frame.width, height: frame.height)
        if let pv = AXValueCreate(.cgPoint, &pos) {
            AXUIElementSetAttributeValue(w, kAXPositionAttribute as CFString, pv)
        }
        if let sv = AXValueCreate(.cgSize, &size) {
            AXUIElementSetAttributeValue(w, kAXSizeAttribute as CFString, sv)
        }
    }
    func tile(count: Int) {
        guard let screen = NSScreen.main else { return }
        let area = screen.visibleFrame
        let windows = Array(visibleWindows().prefix(count))
        guard !windows.isEmpty else { return }
        let frames: [NSRect]
        switch count {
        case 2:
            frames = [NSRect(x: area.minX, y: area.minY, width: area.width/2, height: area.height),
                      NSRect(x: area.midX, y: area.minY, width: area.width/2, height: area.height)]
        case 3: // 1 left + 2 right stacked
            frames = [NSRect(x: area.minX, y: area.minY, width: area.width/2, height: area.height),
                      NSRect(x: area.midX, y: area.midY, width: area.width/2, height: area.height/2),
                      NSRect(x: area.midX, y: area.minY, width: area.width/2, height: area.height/2)]
        default: // 4 grid
            frames = [NSRect(x: area.minX, y: area.midY, width: area.width/2, height: area.height/2),
                      NSRect(x: area.midX, y: area.midY, width: area.width/2, height: area.height/2),
                      NSRect(x: area.minX, y: area.minY, width: area.width/2, height: area.height/2),
                      NSRect(x: area.midX, y: area.minY, width: area.width/2, height: area.height/2)]
        }
        for (w, f) in zip(windows, frames) { setWindow(w, frame: f, screen: screen) }
    }
    func portalCurrent(targetIndex: Int? = nil) {
        guard NSScreen.screens.count > 1, let prev = previousApp else { return }
        let axApp = AXUIElementCreateApplication(prev.processIdentifier)
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(axApp, kAXFocusedWindowAttribute as CFString, &value) == .success,
              let w = value as! AXUIElement? else { return }
        var posVal: CFTypeRef?; var sizeVal: CFTypeRef?
        AXUIElementCopyAttributeValue(w, kAXPositionAttribute as CFString, &posVal)
        AXUIElementCopyAttributeValue(w, kAXSizeAttribute as CFString, &sizeVal)
        var pos = CGPoint.zero; var size = CGSize.zero
        if let pv = posVal { AXValueGetValue(pv as! AXValue, .cgPoint, &pos) }
        if let sv = sizeVal { AXValueGetValue(sv as! AXValue, .cgSize, &size) }
        // AX top-left -> Cocoa bottom-left (primary screen height)
        let primaryH = NSScreen.screens[0].frame.height
        let cocoaRect = NSRect(x: pos.x, y: primaryH - pos.y - size.height, width: size.width, height: size.height)
        guard let current = NSScreen.screens.first(where: { $0.frame.intersects(cocoaRect) }) else { return }
        let target: NSScreen
        if let idx = targetIndex, idx >= 1, idx <= NSScreen.screens.count {
            target = NSScreen.screens[idx - 1]
        } else if let curIdx = NSScreen.screens.firstIndex(of: current) {
            target = NSScreen.screens[(curIdx + 1) % NSScreen.screens.count]
        } else { return }
        let ca = current.visibleFrame, ta = target.visibleFrame
        let relX = (cocoaRect.minX - ca.minX) / ca.width
        let relY = (cocoaRect.minY - ca.minY) / ca.height
        let relW = cocoaRect.width / ca.width
        let relH = cocoaRect.height / ca.height
        let frame = NSRect(x: ta.minX + relX * ta.width, y: ta.minY + relY * ta.height,
                           width: relW * ta.width, height: relH * ta.height)
        setWindow(w, frame: frame, screen: target)
    }
    func tileApp(path: String, side: String) {
        // Wait for the app's window (up to ~5s), locked to this app only.
        var attempts = 0
        func tryTile() {
            attempts += 1
            if let running = NSWorkspace.shared.runningApplications.first(where: { $0.bundleURL?.path == path }) {
                let axApp = AXUIElementCreateApplication(running.processIdentifier)
                var value: CFTypeRef?
                if AXUIElementCopyAttributeValue(axApp, kAXWindowsAttribute as CFString, &value) == .success,
                   let windows = value as? [AXUIElement], let w = windows.first,
                   let screen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? NSScreen.main {
                    let frame = WindowTiling.frame(side, in: screen.visibleFrame)
                    let top = NSScreen.screens.first?.frame.maxY ?? screen.frame.maxY
                    running.activate()
                    _ = WindowTiling.place(w, at: WindowTiling.flip(frame, primaryTop: top), side: side)
                    return
                }
            }
            if attempts < 25 { DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { tryTile() } }
        }
        tryTile()
    }
    func tileCurrent(_ side: String) {
        let target = previousApp
        let current = panelGeneration
        let fallbackScreen = panel.screen ?? NSScreen.main
        hidePanel()
        guard AXIsProcessTrusted() else {
            showNotice("Allow Spark in Privacy & Security → Accessibility.")
            return
        }
        guard let target, !target.isTerminated, target.processIdentifier != getpid() else {
            showNotice("Select a window before opening Spark.")
            return
        }
        let app = AXUIElementCreateApplication(target.processIdentifier)
        AXUIElementSetMessagingTimeout(app, 0.3)

        // Some apps publish AXFocusedWindow only after they regain focus.
        // Retry against this PID only, never the next app the user clicks.
        func apply(_ attempts: Int) {
            guard current == panelGeneration, !panel.isVisible, !target.isTerminated else { return }
            // Activation can be declined. On the final attempt still check the
            // original application's own windows, never the new frontmost app.
            guard target.isActive || attempts == 0, let window = WindowTiling.target(app) else {
                if attempts > 0 {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { apply(attempts - 1) }
                } else {
                    showNotice("No active window found for \(target.localizedName ?? "this app").")
                }
                return
            }
            guard !WindowTiling.isFullScreen(window) else {
                showNotice("Exit full screen before tiling this window.")
                return
            }
            let screens = NSScreen.screens
            guard let primary = screens.first else { return }
            let top = primary.frame.maxY
            let index = WindowTiling.bounds(window).flatMap {
                WindowTiling.screenIndex(for: WindowTiling.flip($0, primaryTop: top), screens: screens.map(\.frame))
            }
            let screen = index.map { screens[$0] } ?? fallbackScreen ?? primary
            let frame = WindowTiling.frame(side, in: screen.visibleFrame)
            if !WindowTiling.place(window, at: WindowTiling.flip(frame, primaryTop: top), side: side) {
                showNotice("This window could not be moved or resized.")
            }
        }
        DispatchQueue.main.async { apply(4) }
    }

    private static func encodedSearchTerm(_ keywords: String) -> String? {
        // Only unreserved URL characters may appear literally in the quoted AppleScript string.
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))
        return keywords.addingPercentEncoding(withAllowedCharacters: allowed)
    }

    private static func incognitoSearchScript(_ keywords: String) -> String? {
        guard let query = encodedSearchTerm(keywords), !query.isEmpty else { return nil }
        return """
        tell application id "com.google.Chrome"
            set privateWindow to make new window with properties {mode:"incognito"}
            if (mode of privateWindow) is not "incognito" then return false
            set URL of active tab of privateWindow to "https://www.google.com/search?q=\(query)"
            activate
            return true
        end tell
        """
    }

    private func openIncognitoSearch(_ keywords: String) {
        guard NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.google.Chrome") != nil else {
            showNotice("未找到 Google Chrome，无法使用无痕搜索。")
            return
        }
        var error: NSDictionary?
        guard let source = Self.incognitoSearchScript(keywords),
              let script = NSAppleScript(source: source),
              script.executeAndReturnError(&error).booleanValue else {
            if error?[NSAppleScript.errorNumber] as? Int == -1743 {
                showNotice("请在系统设置 → 隐私与安全性 → 自动化中允许 Spark 控制 Chrome。")
            } else {
                showNotice("Chrome 无痕搜索失败，请检查无痕模式和自动化权限。")
            }
            return
        }
    }

    private func showNotice(_ message: String) {
        guard let area = NSScreen.main?.visibleFrame else { return }
        let label = NSTextField(labelWithString: message)
        label.sizeToFit()
        let width = label.frame.width + 36
        let notice = NSPanel(contentRect: NSRect(x: area.midX - width/2, y: area.minY + 64,
                                                 width: width, height: 44),
                             styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        notice.level = .statusBar
        notice.hidesOnDeactivate = false
        notice.ignoresMouseEvents = true
        notice.backgroundColor = SparkTheme.colors.background
        label.textColor = SparkTheme.colors.text
        label.setFrameOrigin(NSPoint(x: 18, y: (44 - label.frame.height)/2))
        notice.contentView?.addSubview(label)
        notice.orderFrontRegardless()
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { notice.orderOut(nil) }
    }

    func layoutApps() -> [SearchApp] {
        updateRunningApps()
        return apps
    }

    func layoutAppContext() -> LayoutAppContext {
        updateRunningApps()
        return LayoutAppContext(installed: indexedApps.map(\.name),
                                running: apps.compactMap { runningPaths.contains($0.path) ? $0.name : nil })
    }

    func loadLayouts() -> [LayoutTemplate] {
        let path = dataPath("layouts.json")
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: path)),
              let templates = try? JSONDecoder().decode([LayoutTemplate].self, from: data) else { return [] }
        return templates
    }
    @discardableResult
    func applyLayout(_ template: LayoutTemplate) -> [String] {
        let mouse = NSEvent.mouseLocation
        let screens = NSScreen.screens
        let mouseScreen = screens.first { $0.frame.contains(mouse) } ?? NSScreen.main
        let catalog = layoutApps()
        let running = NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular }
        var skipped = [String]()
        for slot in template.layout {
            let screen = slot.screen.flatMap { screens.indices.contains($0) ? screens[$0] : nil } ?? mouseScreen
            guard slot.isValid, let screen else { skipped.append(slot.app); continue }
            let app: NSRunningApplication?
            if let match = catalog.layoutApp(slot.app) {
                app = running.first { $0.bundleURL?.path == match.path ||
                    (!match.bundleID.isEmpty && $0.bundleIdentifier?.lowercased() == match.bundleID) }
            } else {
                // Keep fuzzy matching for existing hand-written templates, but never guess between apps.
                let want = slot.app.lowercased()
                let matches = running.filter {
                    guard let name = $0.localizedName?.lowercased(), !name.isEmpty else { return false }
                    return name.contains(want) || want.contains(name)
                        || ($0.bundleIdentifier ?? "").lowercased().contains(want.replacingOccurrences(of: " ", with: ""))
                }
                app = matches.count == 1 ? matches[0] : nil
            }
            guard let app, let window = WindowTiling.target(AXUIElementCreateApplication(app.processIdentifier)),
                  !WindowTiling.isFullScreen(window) else { skipped.append(slot.app); continue }
            let frame = slot.frame(in: screen.visibleFrame)
            let target = WindowTiling.flip(frame, primaryTop: screens.first?.frame.maxY ?? screen.frame.maxY)
            app.activate(options: [])
            if !WindowTiling.place(window, at: target, side: "") { skipped.append(slot.app) }
        }
        return skipped
    }

    // System commands: lock / sleep / restart / shutdown / logout / empty trash.
    // Restart, shutdown and logout go through Finder, which prompts to save
    // open documents first, so a stray Enter cannot lose work silently.
    private static func portListeners(_ port: Int) throws -> [(name: String, pid: Int32)] {
        let task = Process(), pipe = Pipe()
        task.executableURL = URL(fileURLWithPath: "/usr/sbin/lsof")
        task.arguments = ["-nP", "-iTCP:\(port)", "-sTCP:LISTEN"]
        task.standardOutput = pipe
        try task.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        task.waitUntilExit()
        return String(decoding: data, as: UTF8.self).split(separator: "\n").dropFirst().compactMap { row in
            let fields = row.split(maxSplits: 2, whereSeparator: { $0.isWhitespace })
            guard fields.count >= 2, let pid = Int32(fields[1]) else { return nil }
            return (String(fields[0]), pid)
        }
    }

    func runShell(_ path: String, _ args: [String]) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = args
        try? p.run()
    }
    func appleScript(_ src: String) {
        runShell("/usr/bin/osascript", ["-e", src])
    }
    var systemCommands: [(title: String, subtitle: String, keywords: String, action: () -> Void)] {
        [
            ("左右分屏 Tile 2", "前两个窗口左右各半", "tile2 fenping 分屏 zuoyou", { [weak self] in self?.tile(count: 2) }),
            ("左一右二 Tile 3", "左边一个，右边上下两个", "tile3 fenping 分屏", { [weak self] in self?.tile(count: 3) }),
            ("四宫格 Tile 4", "四个窗口田字格", "tile4 fenping 分屏 sigongge", { [weak self] in self?.tile(count: 4) }),
            ("窗口贴左 Left Half", "当前窗口占左半屏", "left half zuo 左半", { [weak self] in self?.tileCurrent("left") }),
            ("窗口贴右 Right Half", "当前窗口占右半屏", "right half you 右半", { [weak self] in self?.tileCurrent("right") }),
            ("窗口最大化 Maximize", "当前窗口铺满", "max maximize zuida 最大化", { [weak self] in self?.tileCurrent("max") }),
            ("窗口传送门 Portal", "当前窗口扔到另一块屏幕", "portal chuansong 传送门", { [weak self] in self?.portalCurrent() }),
            ("锁定屏幕 Lock", "立即锁屏", "lock suoping 锁屏 锁定", { [weak self] in
                self?.runShell("/usr/bin/pmset", ["displaysleepnow"])
            }),
            ("睡眠 Sleep", "让 Mac 睡眠", "sleep shuimian 睡眠 休眠", { [weak self] in
                self?.runShell("/usr/bin/pmset", ["sleepnow"])
            }),
            ("重启 Restart", "通过 Finder 重启，会提示保存", "restart reboot chongqi 重启", { [weak self] in
                self?.appleScript("tell application \"Finder\" to restart")
            }),
            ("关机 Shut Down", "通过 Finder 关机，会提示保存", "shutdown poweroff guanji 关机", { [weak self] in
                self?.appleScript("tell application \"Finder\" to shut down")
            }),
            ("注销 Log Out", "退出登录，会提示保存", "logout log out zhuxiao 注销 退出登录", { [weak self] in
                self?.appleScript("tell application \"System Events\" to log out")
            }),
            ("清空废纸篓 Empty Trash", "永久删除废纸篓内容", "empty trash qingkong 清空 废纸篓 垃圾桶", { [weak self] in
                self?.appleScript("tell application \"Finder\" to empty trash")
            }),
            ("屏幕保护 Screen Saver", "启动屏幕保护", "screensaver screen saver pingbao 屏保 屏幕保护", { [weak self] in
                self?.runShell("/usr/bin/open", ["-a", "ScreenSaverEngine"])
            }),
        ]
    }

    // Chrome bookmarks: ~/Library/Application Support/Google/Chrome/Default/Bookmarks
    // Reload only when the file's mtime changes.
    func loadBookmarks() {
        // Scan every Chrome profile (Default, Profile 1, ...) and merge.
        let chromeDir = NSHomeDirectory() + "/Library/Application Support/Google/Chrome"
        let fm = FileManager.default
        let profiles = (try? fm.contentsOfDirectory(atPath: chromeDir)) ?? []
        let paths = profiles.map { chromeDir + "/" + $0 + "/Bookmarks" }
            .filter { fm.fileExists(atPath: $0) }
        let mtime = paths.compactMap {
            (try? fm.attributesOfItem(atPath: $0))?[.modificationDate] as? Date
        }.max()
        if let mtime, let last = bookmarksMTime, mtime == last, !bookmarks.isEmpty { return }
        bookmarksMTime = mtime
        var out: [(title: String, url: String)] = []
        var seen = Set<String>()
        func walk(_ node: Any) {
            guard let dict = node as? [String: Any] else { return }
            if dict["type"] as? String == "url",
               let url = dict["url"] as? String, seen.insert(url).inserted {
                out.append((dict["name"] as? String ?? "", url))
            }
            if let children = dict["children"] as? [Any] {
                children.forEach(walk)
            }
        }
        for path in paths {
            guard let data = try? Data(contentsOf: URL(fileURLWithPath: path)),
                  let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let roots = root["roots"] as? [String: Any] else { continue }
            roots.values.forEach(walk)
        }
        bookmarks = out
    }

    // Detect URLs without needing a prefix: http(s)://..., www....,
    // or a bare domain like github.com/user/repo (no spaces, has a dot,
    // TLD is 2+ letters). Returns URL with https:// added when missing.
    struct JNote: Codable { var text: String; var time: String; var kind: String; var app: String; var deletedAt: String? }
    func jNotesPath(trash: Bool) -> String {
        dataPath(trash ? "notes-trash.json" : "notes.json")
    }
    func loadJNotes(trash: Bool = false) -> [JNote] {
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: jNotesPath(trash: trash))),
              let list = try? JSONDecoder().decode([JNote].self, from: data) else { return [] }
        if trash {
            // Trash keeps 7 days, then purge.
            let cutoff = Date().addingTimeInterval(-7 * 24 * 3600)
            let fmt = ISO8601DateFormatter()
            let kept = list.filter { note in
                guard let d = note.deletedAt, let date = fmt.date(from: d) else { return true }
                return date > cutoff
            }
            if kept.count != list.count { saveJNotes(kept, trash: true) }
            return kept
        }
        return list
    }
    func saveJNotes(_ list: [JNote], trash: Bool = false) {
        if let data = try? JSONEncoder().encode(list) {
            try? data.write(to: URL(fileURLWithPath: jNotesPath(trash: trash)))
        }
    }
    func addJNote(text: String, kind: String) {
        var list = loadJNotes()
        let fmt = ISO8601DateFormatter()
        list.insert(JNote(text: text, time: fmt.string(from: Date()), kind: kind,
                          app: previousApp?.localizedName ?? "", deletedAt: nil), at: 0)
        saveJNotes(list)
    }
    func jNoteSubtitle(_ note: JNote) -> String {
        let fmt = ISO8601DateFormatter()
        var when = note.time
        if let date = fmt.date(from: note.time) {
            let df = DateFormatter(); df.dateFormat = "MM-dd HH:mm"
            when = df.string(from: date)
        }
        let tag = note.kind == "todo" ? "todo · " : ""
        let app = note.app.isEmpty ? "" : " · \(note.app)"
        return "\(tag)\(when)\(app) · Enter to copy"
    }

    func openURLEditor(url: URL, focusIndex: Int?) {
        guard let comps = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let params = comps.queryItems else { return }
        urlEditorComponents = comps
        let rowH: CGFloat = 34
        let height = min(CGFloat(params.count) * rowH + 110, 560)
        let win = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 620, height: height),
                           styleMask: [.titled, .closable], backing: .buffered, defer: false)
        win.title = "Edit URL Query"
        let content = NSView(frame: NSRect(x: 0, y: 0, width: 620, height: height))
        let base = NSTextField(labelWithString: "\(comps.scheme ?? "https")://\(comps.host ?? "")\(comps.path)")
        base.frame = NSRect(x: 20, y: height - 38, width: 580, height: 22)
        base.font = NSFont.monospacedSystemFont(ofSize: 13, weight: .medium)
        content.addSubview(base)
        urlParamFields = []
        for (i, param) in params.enumerated() {
            let y = height - 72 - CGFloat(i) * rowH
            let label = NSTextField(labelWithString: param.name)
            label.frame = NSRect(x: 20, y: y, width: 170, height: 24)
            label.font = NSFont.monospacedSystemFont(ofSize: 13, weight: .regular)
            label.alignment = .right
            content.addSubview(label)
            let field = NSTextField(string: param.value ?? "")
            field.frame = NSRect(x: 200, y: y, width: 400, height: 24)
            field.font = NSFont.monospacedSystemFont(ofSize: 13, weight: .regular)
            content.addSubview(field)
            urlParamFields.append((key: param.name, field: field))
        }
        let openBtn = NSButton(title: "Open", target: self, action: #selector(urlEditorOpen))
        openBtn.frame = NSRect(x: 500, y: 16, width: 100, height: 30)
        openBtn.keyEquivalent = "\r"
        content.addSubview(openBtn)
        let copyBtn = NSButton(title: "Copy URL", target: self, action: #selector(urlEditorCopy))
        copyBtn.frame = NSRect(x: 390, y: 16, width: 100, height: 30)
        content.addSubview(copyBtn)
        win.contentView = content
        applyEditorColors(to: win)
        urlEditor = win
        win.center()
        NSApp.activate(ignoringOtherApps: true)
        win.makeKeyAndOrderFront(nil)
        if let i = focusIndex, i < urlParamFields.count {
            win.makeFirstResponder(urlParamFields[i].field)
            urlParamFields[i].field.selectText(nil)
        } else if let first = urlParamFields.first {
            win.makeFirstResponder(first.field)
        }
    }

    func rebuiltURL() -> URL? {
        guard var comps = urlEditorComponents else { return nil }
        comps.queryItems = urlParamFields.map { URLQueryItem(name: $0.key, value: $0.field.stringValue) }
        return comps.url
    }

    @objc func urlEditorOpen() {
        if let url = rebuiltURL() { NSWorkspace.shared.open(url) }
        urlEditor?.orderOut(nil)
    }

    @objc func urlEditorCopy() {
        if let url = rebuiltURL() { copyToClipboard(url.absoluteString) }
        urlEditor?.orderOut(nil)
        restorePreviousApp()
    }

    func detectURL(_ q: String) -> URL? {
        guard !q.isEmpty, !q.contains(" ") else { return nil }
        let lower = q.lowercased()
        if lower.hasPrefix("http://") || lower.hasPrefix("https://") {
            return URL(string: q)
        }
        let hostPart = q.split(separator: "/").first.map(String.init) ?? q
        let hostNoPort = hostPart.split(separator: ":").first.map(String.init) ?? hostPart
        let labels = hostNoPort.split(separator: ".")
        guard labels.count >= 2,
              let tld = labels.last, tld.count >= 2,
              tld.allSatisfy({ $0.isLetter }),
              labels.allSatisfy({ !$0.isEmpty && $0.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" } })
        else { return nil }
        return URL(string: "https://" + q)
    }

    func numberOfRows(in tableView: NSTableView) -> Int { items.count }

    func refreshFocusHint() {
        let inPreview = panel.firstResponder === previewView
        previewScroll?.wantsLayer = true
        previewScroll?.layer?.borderWidth = inPreview ? 2 : 0
        previewScroll?.layer?.borderColor = SparkTheme.colors.accent.cgColor
        field.layer?.borderWidth = inPreview ? 0 : 2
        field.layer?.borderColor = SparkTheme.colors.accent.withAlphaComponent(0.6).cgColor
    }

    func refreshPreview() {
        guard !board.visible, !board.live.visible else { return }
        let row = table.selectedRow
        if sessionFilter != nil, items.contains(where: { $0.session != nil }) {
            previewScroll.isHidden = true
            board.sidebar.mountList(in: panel, field: field, list: listScroll)
            let key = items.indices.contains(row) ? items[row].session : nil
            let plugin = sessionResults?.first { $0.plugin.key == key?.provider }?.plugin
            board.previewSelection(key, plugin: plugin)
            return
        }
        if board.sidebar.inList { board.sidebar.unmount() }
        let text = (row >= 0 && row < items.count) ? items[row].preview : ""
        let show = !text.isEmpty
        previewScroll?.isHidden = !show
        if show { previewView?.string = text }
        var frame = panel.frame
        let target: CGFloat = show ? 980 : 640
        if frame.width != target {
            frame.size.width = target
            panel.setFrame(frame, display: true)
        }
        field.frame.size.width = target - 32
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        if board.live.visible, notification.object as? NSTableView === table {
            let row = table.selectedRow
            board.highlightCandidate(items.indices.contains(row) ? items[row].session : nil)
        }
        refreshPreview()
        chatReader.changed()
        let rows = table.rows(in: table.visibleRect)
        if rows.length > 0 {
            table.reloadData(forRowIndexes: IndexSet(integersIn: rows.location..<(rows.location + rows.length)),
                             columnIndexes: IndexSet(integer: 0))
        }
    }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        SparkResultRow()
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let id = NSUserInterfaceItemIdentifier("cell")
        var cell = tableView.makeView(withIdentifier: id, owner: self) as? NSTableCellView
        if cell == nil {
            cell = NSTableCellView()
            cell?.identifier = id
            let title = NSTextField(labelWithString: "")
            title.font = NSFont.monospacedSystemFont(ofSize: 16, weight: .regular)
            title.frame = NSRect(x: 8, y: 20, width: 590, height: 22)
            title.tag = 1
            let sub = NSTextField(labelWithString: "")
            sub.font = NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)
            sub.frame = NSRect(x: 8, y: 2, width: 590, height: 16)
            sub.tag = 2
            cell?.addSubview(title)
            cell?.addSubview(sub)
        }
        let item = items[row]
        let tag = item.projectTag ?? item.projectAction.map { board.projects.tag($0.project) }
        let title = cell?.viewWithTag(1) as? NSTextField
        title?.textColor = SparkTheme.colors.text
        title?.setSessionLabel(item.title, project: tag)
        let sub = cell?.viewWithTag(2) as? NSTextField
        sub?.textColor = SparkTheme.colors.muted
        sub?.stringValue = items[row].subtitle
        let instruction = items[row].subtitle.contains("回车") || items[row].subtitle.contains("Cmd+") || items[row].subtitle.contains("Control+")
        sub?.isHidden = instruction && row != tableView.selectedRow
        return cell
    }
}

@main
enum SparkMain {
    static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }
}
