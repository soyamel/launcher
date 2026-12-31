import Carbon

// Select by ID in both directions. A simulated input-switch shortcut can
// instead launch another app (for example, Skydive on Control-Space).
struct PanelInputSource {
    private var change: (original: String, selected: String)?
    private static let layouts = ["com.apple.keylayout.ABC", "com.apple.keylayout.US",
                                  "com.apple.keylayout.Australian"]

    static func currentID() -> String? {
        guard let source = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue(),
              let id = TISGetInputSourceProperty(source, kTISPropertyInputSourceID) else { return nil }
        return Unmanaged<CFString>.fromOpaque(id).takeUnretainedValue() as String
    }

    static func select(_ id: String) -> Bool {
        let filter = [kTISPropertyInputSourceID: id] as CFDictionary
        guard let list = TISCreateInputSourceList(filter, false)?.takeRetainedValue() as? [TISInputSource],
              let source = list.first else { return false }
        return TISSelectInputSource(source) == noErr
    }

    mutating func begin(current: String? = currentID(), choose: (String) -> Bool = select) {
        guard change == nil, let current, !Self.layouts.contains(current) else { return }
        if let selected = Self.layouts.first(where: choose) {
            change = (current, selected)
        }
    }

    mutating func end(current: String? = currentID(), choose: (String) -> Bool = select) {
        guard let change else { return }
        self.change = nil
        // Leave a manual or per-app input source change alone.
        if current == change.selected { _ = choose(change.original) }
    }
}
