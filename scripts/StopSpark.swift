import AppKit

// Match the installed bundle, independent of the process's argv[0].
// A different app or a development copy must not be stopped by an upgrade.
let bundleID = CommandLine.arguments[1]
let installs = Set(CommandLine.arguments.dropFirst(2).map {
    URL(fileURLWithPath: $0).standardizedFileURL.path
})
let running = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).filter {
    guard let path = $0.bundleURL?.standardizedFileURL.path else { return false }
    return installs.contains(path)
}
for app in running { app.terminate() }
let deadline = Date().addingTimeInterval(5)
while running.contains(where: { !$0.isTerminated }) {
    if Date() >= deadline {
        print("Spark is still running. Keeping the existing installation.")
        exit(1)
    }
    RunLoop.current.run(until: Date().addingTimeInterval(0.05))
}
