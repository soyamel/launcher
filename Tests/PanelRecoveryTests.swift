
// Model a key window AppKit still owns but that no longer belongs to the active space.
final class MissingPanel: NSPanel {
    var missing = false
    override var isOnActiveSpace: Bool { !missing && super.isOnActiveSpace }
}

extension AppDelegate {
    func runPanelTests() {
        var taps = CommandTap()
        for (index, down) in [true, false, true, false].enumerated() {
            let tick = Double(index) * 0.075
            precondition(taps.flags(at: tick, command: down, otherModifiers: false) == (index == 3))
            precondition(!taps.flags(at: tick, command: down, otherModifiers: false))
        }
        buildPanel()
        let fixture = MissingPanel(contentRect: panel.frame, styleMask: panel.styleMask, backing: .buffered, defer: false)
        let content = panel.contentView
        panel.contentView = nil
        panel = fixture
        panel.contentView = content
        panel.delegate = self
        panel.animationBehavior = .none
        centerSearchPanel()
        field.stringValue = "sysgo"
        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
        panel.makeFirstResponder(field)
        field.currentEditor()?.selectedRange = NSRange(location: 1, length: 3)
        let original = panel!
        let input = field!
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [self] in
            guard panelIsPresented(), panel.isKeyWindow else {
                print("initial", panel.isVisible, panel.isKeyWindow, NSApp.isActive, panel.isOnActiveSpace, panel.windowNumber, panel.frame)
                print(CGWindowListCopyWindowInfo(.optionIncludingWindow, CGWindowID(panel.windowNumber)) as Any)
                fail("initial presentation")
            }
            presentPanel()
            fixture.missing = true
            guard panel.isVisible, !panelIsPresented() else { fail("offscreen fixture") }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.12) { [self] in
            guard panel !== original, panelIsPresented(), panel.isKeyWindow,
                  field === input, field.window === panel, table.window === panel,
                  field.stringValue == "sysgo", field.currentEditor()?.selectedRange == NSRange(location: 1, length: 3)
            else {
                print("restored:",panel !== original, panelIsPresented(),panel.isKeyWindow,field.window === panel,table.window === panel,field.currentEditor()?.selectedRange as Any)
                fail("automatic recovery with field, results and selection intact")
            }
            let recovered = panel!
            handleDoubleCommand()
            guard !panel.isVisible else { fail("toggle off after recovery") }
            presentPanel()
            panel.makeFirstResponder(field)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [self] in
                hidePanel()
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { [self] in
                guard !panel.isVisible, panel === recovered else { fail("explicit dismissal") }
                print("PASS: gesture, recovery, focus, selection, toggle, no delayed reopening")
                NSApp.terminate(nil)
            }
        }
    }
}
func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data(("FAILED: " + message + "\n").utf8))
    exit(1)
}
@main
enum RecoveryTest {
    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let delegate = AppDelegate()
        DispatchQueue.main.async { delegate.runPanelTests() }
        DispatchQueue.main.asyncAfter(deadline: .now() + 6) { fail("timeout") }
        withExtendedLifetime(delegate) { app.run() }
    }
}
