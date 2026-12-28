import Foundation

// The main bar changes purpose when a preview becomes a pinned board.
enum SparkInputPurpose {
    case command, reply, reader, form, output

    enum Action { case focus, hide, ignore }

    func doubleCommand(focused: Bool, editable: Bool) -> Action {
        guard editable, self == .command else {
            return .ignore
        }
        return focused ? .hide : .focus
    }
}

// The AppKit monitor and the event tap can deliver the same transition.
// Use the event clock so a delayed copy cannot start another gesture.
struct CommandTap {
    private var lastEvent: TimeInterval = -.infinity
    private var pressed = false
    private var down: TimeInterval?
    private var firstTap: TimeInterval?

    mutating func cancel() {
        firstTap = nil
        down = nil
    }

    mutating func flags(at time: TimeInterval, command: Bool, otherModifiers: Bool) -> Bool {
        guard time > lastEvent else { return false }
        lastEvent = time
        defer { pressed = command }
        guard !otherModifiers else { cancel(); return false }
        guard command != pressed else { return false }
        if command {
            down = time
            return false
        }
        defer { down = nil }
        guard let down, time - down < 0.35 else { firstTap = nil; return false }
        if let firstTap, time - firstTap < 0.5 {
            self.firstTap = nil
            return true
        }
        firstTap = time
        return false
    }
}
