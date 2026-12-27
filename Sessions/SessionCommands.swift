import AppKit

// Actions are shared by panel controls, command routing and the keyboard.
enum SessionCommand: Equatable {
    case select, overview, choose, reply, open, send, back, remove
    case slot(Int)

    enum Context { case list, board, editor }

    struct Binding {
        let id: String
        let command: SessionCommand
        let contexts: [Context]
        let chord: String
    }

    static let defaults: [Binding] = [
        Binding(id: "select", command: .select, contexts: [.list], chord: "return"),
        Binding(id: "preview", command: .overview, contexts: [.list], chord: "cmd+p"),
        Binding(id: "reply", command: .reply, contexts: [.list], chord: "tab"),
        Binding(id: "choose", command: .choose, contexts: [.board], chord: "p"),
        Binding(id: "remove", command: .remove, contexts: [.board], chord: "backspace"),
        Binding(id: "open", command: .open, contexts: [.board, .editor], chord: "cmd+return"),
        Binding(id: "openSelected", command: .open, contexts: [.board], chord: "return"),
        Binding(id: "send", command: .send, contexts: [.editor], chord: "return"),
        Binding(id: "back", command: .back, contexts: [.editor, .board, .list], chord: "esc")
    ] + (0..<4).flatMap { index in
        [Binding(id: "slot\(index + 1)", command: .slot(index), contexts: [.list, .board, .editor], chord: "opt+\(index + 1)"),
         Binding(id: "focus\(index + 1)", command: .slot(index), contexts: [.board], chord: "\(index + 1)")]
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
        for context in [SessionCommand.Context.list, .board, .editor] {
            let keys = mapped.filter { $0.contexts.contains(context) }.map { $0.chord }
            guard !keys.contains(""), Set(keys).count == keys.count else {
                bindings = defaults
                return
            }
        }
        bindings = mapped
    }

    func label(_ id: String) -> String {
        let chord = bindings.first { $0.id == id }?.chord ?? ""
        return chord.replacingOccurrences(of: "cmd+", with: "⌘").replacingOccurrences(of: "opt+", with: "⌥")
            .replacingOccurrences(of: "shift+", with: "⇧").replacingOccurrences(of: "ctrl+", with: "⌃")
            .replacingOccurrences(of: "return", with: "↵").replacingOccurrences(of: "backspace", with: "⌫").uppercased()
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
