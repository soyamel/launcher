import AppKit

// Actions are shared by panel controls, command routing and the keyboard.
enum SessionCommand: Equatable {
    case select, overview, latest, toggleDropdown, expand, choose, chooseGroup, reply, open, send, back, remove, newChat
    case switchProject, insertChat, slot(Int), focusPreview
    case move(Direction)

    enum Direction: String, CaseIterable {
        case left = "h", down = "j", up = "k", right = "l"

        func destination(from index: Int) -> Int? {
            switch self {
            case .left: return index.isMultiple(of: 2) ? nil : index - 1
            case .right: return index.isMultiple(of: 2) ? index + 1 : nil
            case .up: return index >= 2 ? index - 2 : nil
            case .down: return index < 2 ? index + 2 : nil
            }
        }
    }

    enum Context { case list, board, editor, reader }

    struct Binding {
        let id: String
        let command: SessionCommand
        let contexts: [Context]
        let chord: String
    }

    static let defaults: [Binding] = [
        Binding(id: "select", command: .select, contexts: [.list], chord: "return"),
        Binding(id: "newChat", command: .newChat, contexts: [.list, .board, .editor, .reader], chord: "cmd+n"),
        Binding(id: "dropdown", command: .toggleDropdown, contexts: [.list], chord: "cmd+d"),
        Binding(id: "preview", command: .overview, contexts: [.list], chord: "cmd+p"),
        Binding(id: "expand", command: .expand, contexts: [.list, .board, .editor, .reader], chord: "cmd+y"),
        Binding(id: "focusPreview", command: .focusPreview, contexts: [.list, .board], chord: "gd"),
        Binding(id: "reply", command: .reply, contexts: [.list, .board, .reader], chord: "tab"),
        Binding(id: "group", command: .chooseGroup, contexts: [.board], chord: "cmd+p"),
        Binding(id: "latest", command: .latest, contexts: [.board], chord: "r"),
        Binding(id: "insertChat", command: .insertChat, contexts: [.board], chord: "i"),
        Binding(id: "switchProject", command: .switchProject, contexts: [.board], chord: "s"),
        Binding(id: "choose", command: .choose, contexts: [.board], chord: "p"),
        Binding(id: "remove", command: .remove, contexts: [.board], chord: "backspace"),
        Binding(id: "open", command: .open, contexts: [.board, .editor, .reader], chord: "cmd+return"),
        Binding(id: "openSelected", command: .open, contexts: [.board], chord: "return"),
        Binding(id: "send", command: .send, contexts: [.editor], chord: "return"),
        Binding(id: "back", command: .back, contexts: [.editor, .board, .list, .reader], chord: "esc")
    ] + directions + (0..<4).flatMap { index in
        [Binding(id: "slot\(index + 1)", command: .slot(index), contexts: [.list, .board, .editor, .reader], chord: "opt+\(index + 1)"),
         Binding(id: "focus\(index + 1)", command: .slot(index), contexts: [.board, .reader], chord: "\(index + 1)")]
    }

    private static let directions = Direction.allCases.flatMap { direction in
        [Binding(id: "move.\(direction)", command: .move(direction), contexts: [.board, .editor, .reader],
                 chord: "cmd+shift+" + direction.rawValue),
         Binding(id: "vim.\(direction)", command: .move(direction), contexts: [.board],
                 chord: direction.rawValue)]
    }
}

struct SessionBindings {
    private let bindings: [SessionCommand.Binding]

    init(url: URL = SessionPlugin.directory.deletingLastPathComponent().appendingPathComponent("SessionKeys.json")) {
        let defaults = SessionCommand.defaults
        guard let data = try? Data(contentsOf: url),
              let custom = try? JSONDecoder().decode([String: String].self, from: data) else {
            bindings = defaults
            return
        }
        let mapped = defaults.map { binding in
            SessionCommand.Binding(id: binding.id, command: binding.command, contexts: binding.contexts,
                                   chord: custom[binding.id]?.lowercased() ?? binding.chord)
        }
        for context in [SessionCommand.Context.list, .board, .editor, .reader] {
            let keys = mapped.filter { $0.contexts.contains(context) }.map { $0.chord }
            guard !keys.contains(""), Set(keys).count == keys.count else {
                bindings = defaults
                return
            }
        }
        bindings = mapped
    }

    // An explicit single-key mapping wins over the two-key grid shortcut.
    var usesPreviewSequence: Bool {
        bindings.contains { $0.command == .focusPreview && $0.chord == "gd" }
            && !bindings.contains { $0.contexts.contains(.board) && ($0.chord == "g" || $0.chord == "d") }
    }

    func label(_ id: String) -> String {
        let chord = bindings.first { $0.id == id }?.chord ?? ""
        if chord == "gd" { return usesPreviewSequence ? "gd" : "←" }
        return chord.replacingOccurrences(of: "cmd+", with: "⌘").replacingOccurrences(of: "opt+", with: "⌥")
            .replacingOccurrences(of: "shift+", with: "⇧").replacingOccurrences(of: "ctrl+", with: "⌃")
            .replacingOccurrences(of: "return", with: "↵").replacingOccurrences(of: "backspace", with: "⌫").uppercased()
    }

    func movement(for chord: String) -> SessionCommand.Direction? {
        guard let binding = bindings.first(where: { $0.chord == chord && $0.contexts.contains(.editor) }),
              case .move(let direction) = binding.command else { return nil }
        return direction
    }

    func movementHint(editing: Bool) -> String {
        let prefix = editing ? "move." : "vim."
        return [("left", "←"), ("down", "↓"), ("up", "↑"), ("right", "→")]
            .map { label(prefix + $0.0) + $0.1 }.joined(separator: "  ")
    }

    func command(for event: NSEvent, in context: SessionCommand.Context) -> SessionCommand? {
        let special: [UInt16: String] = [36: "return", 76: "return", 48: "tab", 51: "backspace", 53: "esc"]
        guard let key = special[event.keyCode] ?? event.charactersIgnoringModifiers?.lowercased() else { return nil }
        var keys: [String] = []
        for (flag, name) in [(NSEvent.ModifierFlags.command, "cmd"), (.control, "ctrl"), (.option, "opt"), (.shift, "shift")] {
            if event.modifierFlags.contains(flag) { keys.append(name) }
        }
        let chord = (keys + [key]).joined(separator: "+")
        return bindings.first { $0.contexts.contains(context) && $0.chord == chord }?.command
    }
}
