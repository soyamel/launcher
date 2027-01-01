import AppKit

@main
enum WindowTilingTests {
    @MainActor static func main() async {
        _ = NSApplication.shared
        let initial = CGRect(x: 1103, y: 325, width: 1280, height: 820)
        let desktop = CGRect(x: 46, y: 30, width: 3394, height: 1410)

        // Keep an actual AppKit window off the window list. Model enhanced AX
        // announcing its destination before the backing frame has moved.
        let window = NSWindow(contentRect: initial, styleMask: [.borderless, .resizable],
                              backing: .buffered, defer: false)
        window.setFrame(initial, display: false)
        var reported = initial
        var writes = [String]()
        let placed = await WindowTiling.place(at: desktop, side: "full", animated: true, read: { reported },
            move: { point in
                writes.append("move")
                reported.origin = point
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { window.setFrameOrigin(point) }
                return true
            }, resize: { size in
                writes.append("resize")
                precondition(window.frame.origin == desktop.origin, "Resize interrupted the pending move")
                window.setFrame(CGRect(origin: window.frame.origin, size: size), display: false)
                reported = window.frame
                return true
            })
        precondition(placed && window.frame == desktop && writes == ["move", "resize"])

        var rect = desktop
        for side in ["right", "left", "bottom", "top", "center", "left3", "right3", "center3", "full", "max"] {
            let goal = WindowTiling.frame(side, in: desktop)
            let ok = await WindowTiling.place(at: goal, side: side, read: { rect }, move: { point in
                precondition(point.x + rect.width <= desktop.maxX && point.y + rect.height <= desktop.maxY)
                rect.origin = point
                return true
            }, resize: { size in
                rect.size = CGSize(width: min(size.width, desktop.maxX - rect.minX),
                                   height: min(size.height, desktop.maxY - rect.minY))
                return true
            })
            precondition(ok && rect == goal, side)
        }

        // An acknowledged write can be ignored. Retry only the outstanding step.
        rect = initial
        var moves = 0
        let recovered = await WindowTiling.place(at: desktop, side: "full", read: { rect }, move: { point in
            moves += 1
            if moves == 2 { rect.origin = point }
            return true
        }, resize: { size in rect.size = size; return true })
        precondition(recovered && moves == 2 && rect == desktop)

        rect = initial
        var attempts = 0
        let refused = await WindowTiling.place(at: desktop, side: "full", read: { rect }, move: { _ in
            attempts += 1
            return true
        }, resize: { _ in fatalError("Must not resize at the old origin") })
        precondition(!refused && attempts == 2)

        // A new command or a Space change cancels any remaining writes.
        let pending = Task { @MainActor in
            await WindowTiling.place(at: desktop, side: "full", read: { rect }, move: { point in
                rect.origin = point
                return true
            }, resize: { _ in fatalError("Stale resize") })
        }
        while rect.origin != desktop.origin { await Task.yield() }
        pending.cancel()
        let cancelled = await pending.value
        precondition(!cancelled)

        let a = CGRect(x: 45, y: 0, width: 3395, height: 1409)
        let b = CGRect(x: -1440, y: 900, width: 1440, height: 880)
        for n in 2...4 {
            let tiles = WindowTiling.grid(n, in: a)
            precondition(tiles.count == n && tiles.reduce(CGRect.null) { $0.union($1) } == a)
            precondition(tiles.reduce(CGFloat.zero) { $0 + $1.width * $1.height } == a.width * a.height)
        }
        precondition(WindowTiling.portal(a, from: 0, to: nil, areas: [a,b]) == b)
        precondition(WindowTiling.portal(b, from: 1, to: 1, areas: [a,b]) == a)
        precondition(WindowTiling.portal(a, from: 0, to: 3, areas: [a,b]) == nil)
        let offscreen = a.offsetBy(dx: 1000, dy: -220)
        precondition(WindowTiling.portal(offscreen, from: 0, to: 2, areas: [a,b]) == b)
        print("PASS: delayed AppKit move, tiling directions, verification, retry, cancellation, grids and portal")
    }
}
