import Foundation
import Darwin

// The optional file is a change signal only. The provider remains the sole
// reader of chat data. Coalesce writes and never overlap preview requests.
final class SessionUpdates {
    private final class Signal {
        let path: String
        let source: DispatchSourceFileSystemObject
        init?(_ path: String, changed: @escaping () -> Void) {
            guard path.hasPrefix("/") else { return nil }
            let fd = open(path, O_EVTONLY | O_CLOEXEC | O_NOFOLLOW)
            guard fd >= 0 else { return nil }
            self.path = path
            source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd,
                eventMask: [.write, .extend, .rename, .delete, .revoke], queue: .main)
            source.setCancelHandler { close(fd) }
            source.setEventHandler { [weak self] in
                guard let self else { return }
                if !self.source.data.intersection([.rename, .delete, .revoke]).isEmpty {
                    self.source.cancel()
                }
                changed()
            }
            source.resume()
        }
        deinit { source.cancel() }
    }

    private var signals: [SessionID: Signal] = [:]
    private var timer: Timer?
    private var lastStart: TimeInterval = 0
    private var pending = false
    private var running = Set<SessionID>()
    private var busy = false
    var reload: (() -> Void)?

    func clear() {
        timer?.invalidate()
        timer = nil
        signals.removeAll()
        running.removeAll()
        pending = false
        busy = false
        lastStart = 0
    }

    func begin(_ keys: [SessionID]) {
        timer?.invalidate()
        timer = nil
        signals = signals.filter { keys.contains($0.key) }
        running.formIntersection(keys)
        lastStart = ProcessInfo.processInfo.systemUptime
        pending = false
        busy = true
    }

    func observe(_ key: SessionID, row: SessionPlugin.Session?) {
        if row?.state == "Running" { running.insert(key) } else { running.remove(key) }
        guard let path = row?.watchPath else { signals[key] = nil; return }
        if let current = signals[key], current.path == path, !current.source.isCancelled { return }
        signals[key] = Signal(path) { [weak self] in
            guard let self else { return }
            self.pending = true
            if !self.busy { self.schedule() }
        }
    }

    func finish() {
        busy = false
        schedule()
    }

    private func schedule() {
        let fallback: TimeInterval = running.contains(where: { signals[$0] == nil }) ? 1.5 : 5
        let delay = pending ? max(0.08, lastStart + 0.45 - ProcessInfo.processInfo.systemUptime) : fallback
        if let timer, timer.fireDate.timeIntervalSinceNow <= delay { return }
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: delay, repeats: false) { [weak self] _ in
            self?.timer = nil
            self?.reload?()
        }
    }

    deinit { timer?.invalidate() }
}
