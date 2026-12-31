import Foundation

enum BoundaryTests {
    private static func checkPanelInputSource() {
        let pinyin = "com.sogou.inputmethod.sogou.pinyin"
        let english = "com.apple.keylayout.Australian"
        var input = PanelInputSource()
        var selections = [String]()
        func choose(_ id: String) -> Bool {
            guard id == english || id == pinyin else { return false }
            selections.append(id)
            return true
        }
        for _ in 0..<2 {
            input.begin(current: pinyin, choose: choose)
            input.begin(current: english, choose: choose)
            input.end(current: english, choose: choose)
            input.end(current: english, choose: choose)
        }
        precondition(selections == [english, pinyin, english, pinyin])

        selections.removeAll()
        input.begin(current: english, choose: choose)
        input.end(current: pinyin, choose: choose)
        input.begin(current: pinyin, choose: { _ in false })
        input.end(current: english, choose: choose)
        precondition(selections.isEmpty)

        input.begin(current: pinyin, choose: choose)
        input.end(current: "another.user.choice", choose: choose)
        input.end(current: english, choose: choose)
        precondition(selections == [english])
        print("PASS: input source restoration, rapid reopen, unavailable layouts and manual changes")
    }

    static func run() throws {
        checkPanelInputSource()
        for (input, expected) in ["1+2*3":"7", "(1+2)*3":"9", "1/2":"0.5", "-2 * -3":"6",
                                  "2**3":"8", "2*(3+4)/7":"2", "20%50":"10", "1.5+.25":"1.75"] {
            precondition(Calculator.evaluate(input) == expected, input)
        }
        for input in ["12+", "12+(3*", "1/0", "0/0", "3..5-1", "1+2)", "1 2+3", "1+e", "100%",
                      "2**99999", String(repeating: "(", count: 500) + "1+2" + String(repeating: ")", count: 500),
                      String(repeating: "9", count: 5000) + "+1"] {
            precondition(Calculator.evaluate(input) == nil, input)
        }
        // Fixed seed makes every failure reproducible.
        var state: UInt64 = 192
        func next(_ limit: Int) -> Int {
            state = state &* 6364136223846793005 &+ 1
            return Int((state >> 32) % UInt64(limit))
        }
        let symbols = Array("0123456789+*-/.%() .+中文👩‍💻")
        for _ in 0..<20000 {
            let input = String((0..<next(48)).map { _ in symbols[next(symbols.count)] })
            if let value = Calculator.evaluate(input) { precondition(Double(value)?.isFinite == true) }
        }
        for _ in 0..<5000 {
            let a = next(100), b = next(100), c = next(100)
            precondition(Calculator.evaluate("\(a)-\(b)*\(c)") == String(a - b*c))
        }
        print("PASS: 20,000 mixed inputs and 5,000 arithmetic comparisons")

        var taps = CommandTap()
        func tap(_ t: Double, _ duration: Double = 0.06, other: Bool = false) -> Bool {
            precondition(!taps.flags(at: t, command: true, otherModifiers: other))
            precondition(!taps.flags(at: t, command: true, otherModifiers: other))
            return taps.flags(at: t + duration, command: false, otherModifiers: other)
        }
        precondition(!tap(0) && tap(0.12))
        precondition(!tap(1))
        taps.cancel()
        precondition(!tap(1.2) && !tap(1.8) && !tap(2, 0.4))
        precondition(!tap(3) && !tap(3.2, other: true) && !tap(3.4))
        for mode in [SparkInputPurpose.form, .reply, .output, .reader] {
            precondition(mode.doubleCommand(focused: true, editable: true) == .ignore)
        }
        precondition(SparkInputPurpose.command.doubleCommand(focused: true, editable: true) == .hide)
        precondition(SparkInputPurpose.command.doubleCommand(focused: false, editable: true) == .focus)
        let key = SessionID(provider: "local", id: "test")
        for query in ["p 0","p -1","p 1 #1","p 1234567890123456789012345","p 1 2 3 4 5","p ？","p 999"] {
            guard case .invalid = SessionPreview(query)!.resolve([1:key]) else { fatalError(query) }
        }
        for state in ["Need input","Need approval","Running","Queued","Done","Failed","Stopped","Unknown"] {
            let json = try JSONSerialization.data(withJSONObject: ["state":state, "title":"Demo", "project":"Test",
                                                                    "url":"demo://test", "updatedAt":1, "endsInQuestion":true])
            let row = try JSONDecoder().decode(SessionPlugin.Session.self, from: json)
            let status = SessionStatus(row, unread: true)
            let expected = ["wait":state.hasPrefix("Need "), "run":state == "Running", "done":state == "Done",
                            "unread":state == "Done", "?":state == "Done"]
            for (filter, match) in expected { precondition(status.matches(filter, text:"Demo") == match) }
        }
        print("PASS: double Command timing and cancellation, input modes, preview limits and session filters")
    }
}
