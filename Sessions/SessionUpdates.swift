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
    var pollWhileRunning = false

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
            self.request()
        }
    }

    func request() {
        pending = true
        if !busy { schedule() }
    }

    func finish() {
        busy = false
        schedule()
    }

    private func schedule() {
        let fallback: TimeInterval = running.contains(where: { pollWhileRunning || signals[$0] == nil }) ? 1.5 : 5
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

// Follow the selected transcript independently of the board's last assistant
// reply. New inputs and partial messages can arrive with identical metadata.
@MainActor
final class SessionHistory {
    private let updates = SessionUpdates()
    private var selection: SessionID?
    private var task: Task<Void, Never>?
    private var receive: (([SessionPlugin.Message]) -> Void)?

    func stop() {
        task?.cancel()
        task = nil
        selection = nil
        receive = nil
        updates.clear()
        updates.reload = nil
    }

    func follow(_ key: SessionID, row: SessionPlugin.Session, provider: SessionPlugin,
                delay: UInt64 = 0, receive: @escaping ([SessionPlugin.Message]) -> Void) {
        guard row.state != "Queued" else { stop(); return }
        let changed = selection != key
        if changed { stop() }
        selection = key
        self.receive = receive
        updates.pollWhileRunning = true
        updates.reload = { [weak self] in self?.load(key, provider: provider) }
        if changed {
            updates.observe(key, row: row)
            load(key, provider: provider, delay: delay)
        } else {
            updates.request()
        }
    }

    private func load(_ key: SessionID, provider: SessionPlugin, delay: UInt64 = 0) {
        guard selection == key, provider.enabled else { stop(); return }
        updates.begin([key])
        task = Task { [weak self] in
            if delay > 0 {
                do { try await Task.sleep(nanoseconds: delay) } catch { return }
            }
            guard !Task.isCancelled else { return }
            let row = await Task.detached(priority: .userInitiated) { () -> SessionPlugin.Session? in
                if let history = try? provider.history(id: key.id) { return history }
                return (try? provider.preview(ids: [key.id]))?.first { $0.id == key.id }
            }.value
            guard let self, !Task.isCancelled, self.selection == key else { return }
            guard provider.enabled else { self.stop(); return }
            if let row { self.updates.observe(key, row: row) }
            if provider.supports("liveStatus") { self.updates.finish() }
            else { self.updates.clear() }
            var messages = row?.messages ?? []
            if messages.isEmpty, let row {
                if let latest = row.latestMessage { messages = [latest] }
                else if let reply = row.reply { messages = [.init(role: "assistant", text: reply)] }
            }
            self.receive?(messages)
        }
    }
}
