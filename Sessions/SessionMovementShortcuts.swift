import AppKit
import Carbon.HIToolbox

// Handle ⇧⌘H/J/K/L before a system-wide shortcut can transfer focus to another app.
// Only attached while the board or live preview is displayed. If the tap is
// unavailable the normal AppKit binding still works for locally delivered keys.
final class SessionMovementShortcuts {
    private weak var panel: NSPanel?
    private var tap: CFMachPort?
    private var onMove: ((SessionCommand.Direction) -> Void)?
    private var directions: [Int64: SessionCommand.Direction] = [:]
    private var handled = Set<Int64>()

    func attach(to panel: NSPanel, bindings: SessionBindings,
                onMove: @escaping (SessionCommand.Direction) -> Void) {
        guard tap == nil else { return }
        let keys = [(kVK_ANSI_H, "h"), (kVK_ANSI_J, "j"), (kVK_ANSI_K, "k"), (kVK_ANSI_L, "l")]
        for (code, key) in keys {
            directions[Int64(code)] = bindings.movement(for: "cmd+shift+" + key)
        }
        guard !directions.isEmpty else { return }
        let mask = (1 << CGEventType.keyDown.rawValue) | (1 << CGEventType.keyUp.rawValue)
        guard let port = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap,
            options: .defaultTap, eventsOfInterest: CGEventMask(mask),
            callback: { _, type, event, context in
                guard let context else { return Unmanaged.passUnretained(event) }
                let shortcut = Unmanaged<SessionMovementShortcuts>.fromOpaque(context).takeUnretainedValue()
                if shortcut.process(type, event) { return nil }
                return Unmanaged.passUnretained(event)
            }, userInfo: Unmanaged.passUnretained(self).toOpaque()) else { return }
        self.panel = panel
        self.onMove = onMove
        tap = port
        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, port, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: port, enable: true)
    }

    private func process(_ type: CGEventType, _ event: CGEvent) -> Bool {
        if type == .tapDisabledByTimeout, let tap { CGEvent.tapEnable(tap: tap, enable: true) }
        guard type == .keyDown || type == .keyUp else { return false }
        let code = event.getIntegerValueField(.keyboardEventKeycode)
        guard let direction = directions[code], let panel, panel.isVisible,
              panel.isKeyWindow, NSApp.isActive else { return false }
        if type == .keyUp { return handled.remove(code) != nil }
        let flags = event.flags.intersection([.maskCommand, .maskShift, .maskControl, .maskAlternate])
        guard flags == [.maskCommand, .maskShift],
              (panel.firstResponder as? NSTextView)?.hasMarkedText() != true else {
            handled.remove(code)
            return false
        }
        handled.insert(code)
        if event.getIntegerValueField(.keyboardEventAutorepeat) == 0 {
            DispatchQueue.main.async { [weak self, weak panel, tap] in
                guard let self, let panel, let tap, self.tap === tap, self.panel === panel,
                      panel.isVisible, panel.isKeyWindow, NSApp.isActive else { return }
                self.onMove?(direction)
            }
        }
        return true
    }

    func detach() {
        if let tap { CFMachPortInvalidate(tap) }
        tap = nil
        panel = nil
        onMove = nil
        directions.removeAll()
        handled.removeAll()
    }

    deinit { detach() }
}
