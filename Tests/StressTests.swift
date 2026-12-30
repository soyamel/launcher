
@main
enum StressTests {
    static let clipboard = NSPasteboard.withUniqueName()
    private static func cpuTime() -> Double {
        var usage = rusage()
        precondition(getrusage(RUSAGE_SELF, &usage) == 0)
        return Double(usage.ru_utime.tv_sec + usage.ru_stime.tv_sec) +
               Double(usage.ru_utime.tv_usec + usage.ru_stime.tv_usec) / 1_000_000
    }
    private static func footprint() -> Double {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout.size(ofValue: info) / MemoryLayout<integer_t>.size)
        let capacity = Int(count)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: capacity) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        precondition(result == KERN_SUCCESS)
        return Double(info.phys_footprint) / 1048576
    }
    private static func descriptors() -> Int {
        (try! FileManager.default.contentsOfDirectory(atPath: "/dev/fd")).count
    }
    static func now() -> Double { ProcessInfo.processInfo.systemUptime }
    @MainActor static func main() throws {
        setbuf(stdout, nil)
        NSApplication.shared.setActivationPolicy(.accessory)
        let app = AppDelegate()
        let suite = UUID().uuidString
        defer {
            app.applicationWillTerminate(Notification(name: NSApplication.willTerminateNotification))
            UserDefaults.standard.removePersistentDomain(forName: suite)
            clipboard.releaseGlobally()
        }
        app.board = SessionBoard(defaults: UserDefaults(suiteName: suite)!)
        app.plugins = []
        app.buildPanel()
        app.clipboardHistory = (1...50).map { "fixture \($0)" }
        let queries = ["gg term", "ggi term", "12+(", "1+2", "/m l", "cb fixture", "pq 5", "/help cfg",
                       "cfg tr", "ai prompt", "coffee 10", "t: pwd", "j ", ";hello", "", "lo dev"]
        var timings: [Double] = []
        let file = URL(fileURLWithPath: CommandLine.arguments[1]).appendingPathComponent("fixture.log")
        try Data().write(to: file)
        let rowData = try JSONSerialization.data(withJSONObject: ["title":"test","project":"test","updatedAt":1,
                                                                  "url":"test://local","watchPath":file.path])
        let row = try JSONDecoder().decode(SessionPlugin.Session.self, from: rowData)
        let key = SessionID(provider: "fixture", id: "example")
        func batch(_ loops: Int) {
            for i in 0..<loops {
                weak var released: SessionUpdates?
                autoreleasepool {
                    let watch = SessionUpdates()
                    released = watch
                    watch.begin([key])
                    watch.observe(key, row: row)
                    watch.finish()
                    watch.clear()
                    for query in queries {
                        let start = now()
                        app.field.stringValue = query
                        app.update(query: query)
                        timings.append((now() - start) * 1000)
                        precondition(app.items.first != nil && app.table.selectedRow == 0)
                    }
                }
                precondition(released == nil)
                if i % 10 == 0 { RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.001)) }
            }
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.1))
        }
        batch(50)
        timings.removeAll(keepingCapacity: true)
        let before = descriptors(), base = footprint(), start = now(), cpu = cpuTime()
        var samples = [Double]()
        for _ in 0..<5 {
            batch(125)
            samples.append(footprint())
        }
        let elapsed = now() - start, active = cpuTime() - cpu
        let idle = cpuTime()
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 1))
        let idleCPU = cpuTime() - idle
        timings.sort()
        print("Queries \(timings.count), resources released for 625 watcher cycles")
        print(String(format: "Elapsed %.3fs, busy CPU %.3fs, idle CPU %.3fs/1s", elapsed, active, idleCPU))
        print(String(format: "Dispatch ms p50 %.3f p95 %.3f p99 %.3f max %.3f", timings[timings.count/2],
                     timings[timings.count*95/100], timings[timings.count*99/100], timings.last!))
        print("Footprint MiB", ([base] + samples).map { String(format: "%.2f", $0) })
        print("Open descriptors", before, descriptors())
        precondition(descriptors() <= before + 3 && samples.last! < samples[0] + 16)
        precondition(timings[timings.count*99/100] < 100 && idleCPU < 0.5)
    }
}
