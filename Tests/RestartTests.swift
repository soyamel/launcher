extension AppRestart {
    private static func timedOut(_ pid: pid_t) async -> Bool {
        precondition(pid == 42)
        TestApp.probes += 1
        return TestApp.probes <= TestApp.hungChecks
    }
    private static func confirmForceQuit(_ name: String) -> Bool {
        precondition(TestApp.probes >= 3)
        TestApp.confirmations += 1
        return TestApp.approve
    }
    private static func report(_ title: String, _ detail: String) { TestApp.errors += 1 }
}

@MainActor
final class TestApp: NSObject {
    static let current = TestApp()
    static var now = 0.0
    static var probes = 0, hungChecks = 0, confirmations = 0, errors = 0
    static var approve = false
    static var opened: [URL] = []
    let bundleURL: URL? = URL(fileURLWithPath: "/fixture/Only.app")
    let localizedName: String? = "Only"
    var processIdentifier: pid_t = 42
    var isTerminated = false
    var reply: Int32 = 0
    var exitAfter = 100.0
    var requests = 0, forced = 0
    func unhide() {}
    func activate(options: [String]) {}
    func quitReply() -> Int32 { requests += 1; return reply }
    func forceTerminate() -> Bool {
        precondition(Self.approve && Self.confirmations == 1 && Self.probes >= 4)
        forced += 1
        isTerminated = true
        return true
    }
    static func tick(_ app: TestApp) async {
        now += 0.5
        precondition(now < 40, "Restart did not finish")
        if now >= app.exitAfter { app.isTerminated = true }
        try? await Task.sleep(nanoseconds: 1_000_000)
    }
    static func open(_ url: URL) throws { opened.append(url) }
}

@main
enum RestartTests {
    @MainActor static func main() async {
        await AppRestart.start(.current)
        precondition(TestApp.current.requests == 0)
        let invalid = TestApp()
        invalid.processIdentifier = 0
        await AppRestart.start(invalid)
        precondition(invalid.requests == 0)
        for scenario in ["normal", "cancel", "denied", "slow", "responding", "decline", "recovered", "force"] {
            TestApp.now = 0
            TestApp.opened = []
            TestApp.confirmations = 0
            TestApp.probes = 0
            TestApp.errors = 0
            TestApp.hungChecks = 0
            TestApp.approve = false
            let app = TestApp()
            switch scenario {
            case "normal": app.exitAfter = 2
            case "cancel": app.reply = Int32(userCanceledErr)
            case "denied": app.reply = -1743
            case "slow": app.exitAfter = 10
            case "decline": TestApp.hungChecks = 4
            case "recovered": TestApp.hungChecks = 3; TestApp.approve = true
            case "force": TestApp.hungChecks = 4; TestApp.approve = true
            default: break
            }
            let first = Task { await AppRestart.start(app) }
            for _ in 0..<500 where app.requests == 0 { await Task.yield() }
            precondition(app.requests == 1, "No quit request")
            if scenario == "normal" { await AppRestart.start(app) }
            await first.value
            let shouldOpen = ["normal", "slow", "force"].contains(scenario)
            precondition(app.requests == 1 && app.isTerminated == shouldOpen)
            precondition(TestApp.opened == (shouldOpen ? [app.bundleURL!] : []))
            precondition(app.forced == (scenario == "force" ? 1 : 0))
            precondition(TestApp.confirmations == (TestApp.hungChecks >= 3 ? 1 : 0))
            precondition(TestApp.errors == (["denied", "responding"].contains(scenario) ? 1 : 0))
            print("PASS: restart \(scenario)")
        }
    }
}
