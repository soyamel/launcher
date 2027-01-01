import AppKit
import ApplicationServices

enum WindowTiling {
    static let directions = ["h": ("贴左", "left"), "l": ("贴右", "right"),
                             "k": ("上半", "top"), "j": ("下半", "bottom"),
                             "h3": ("左三分之一", "left3"), "l3": ("右三分之一", "right3"),
                             "c3": ("中三分之一", "center3"), "c": ("居中一半", "center"), "f": ("全屏", "full")]

    // AppKit uses a bottom-left origin. AX uses the top left of display zero
    // for every display, including screens above or below the primary one.
    static func flip(_ frame: CGRect, primaryTop: CGFloat) -> CGRect {
        CGRect(x: frame.minX, y: primaryTop - frame.maxY, width: frame.width, height: frame.height)
    }

    static func screenIndex(for window: CGRect, screens: [CGRect]) -> Int? {
        let coverage = screens.map { screen -> CGFloat in
            let overlap = screen.intersection(window)
            return overlap.isNull ? 0 : overlap.width * overlap.height
        }
        guard let best = coverage.indices.max(by: { coverage[$0] < coverage[$1] }),
              coverage[best] > 0 else { return nil }
        return best
    }

    static func frame(_ side: String, in area: CGRect) -> CGRect {
        let middle = area.midX.rounded()
        let third = (area.minX + area.width / 3).rounded()
        let last = (area.maxX - area.width / 3).rounded()
        func columns(_ start: CGFloat, _ end: CGFloat) -> CGRect {
            CGRect(x: start, y: area.minY, width: end - start, height: area.height)
        }
        switch side {
        case "left": return columns(area.minX, middle)
        case "right": return columns(middle, area.maxX)
        case "left3": return columns(area.minX, third)
        case "center3": return columns(third, last)
        case "right3": return columns(last, area.maxX)
        case "center": return columns((area.minX + area.width / 4).rounded(), (area.maxX - area.width / 4).rounded())
        case "top": return area.divided(atDistance: floor(area.height / 2), from: .minYEdge).remainder
        case "bottom": return area.divided(atDistance: floor(area.height / 2), from: .minYEdge).slice
        default: return area
        }
    }

    static func grid(_ count: Int, in area: CGRect) -> [CGRect] {
        let left = frame("left", in: area), right = frame("right", in: area)
        if count == 2 { return [left, right] }
        let topRight = frame("top", in: right), bottomRight = frame("bottom", in: right)
        if count == 3 { return [left, topRight, bottomRight] }
        return [frame("top", in: left), topRight, frame("bottom", in: left), bottomRight]
    }

    // Preserve proportional placement, keeping partially offscreen windows reachable.
    static func portal(_ rect: CGRect, from index: Int, to number: Int?, areas: [CGRect]) -> CGRect? {
        guard areas.indices.contains(index) else { return nil }
        if let number, !(1...areas.count).contains(number) { return nil }
        let source = areas[index], dest = areas[number.map { $0 - 1 } ?? (index + 1) % areas.count]
        guard !source.isEmpty, !dest.isEmpty else { return nil }
        let scaleX = dest.width / source.width, scaleY = dest.height / source.height
        let width = min(dest.width, (rect.width * scaleX).rounded())
        let height = min(dest.height, (rect.height * scaleY).rounded())
        let x = dest.minX + ((rect.minX - source.minX) * scaleX).rounded()
        let y = dest.minY + ((rect.minY - source.minY) * scaleY).rounded()
        return CGRect(x: min(max(dest.minX, x), dest.maxX - width),
                      y: min(max(dest.minY, y), dest.maxY - height), width: width, height: height)
    }

    static func attribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success else { return nil }
        return value
    }

    static func target(_ app: AXUIElement) -> AXUIElement? {
        for name in [kAXFocusedWindowAttribute, kAXMainWindowAttribute] {
            if let value = attribute(app, name), CFGetTypeID(value) == AXUIElementGetTypeID() {
                return (value as! AXUIElement)
            }
        }
        // Never guess between multiple windows when focus is unavailable.
        let windows = attribute(app, kAXWindowsAttribute) as? [AXUIElement] ?? []
        let visible = windows.filter {
            attribute($0, kAXMinimizedAttribute) as? Bool != true &&
            attribute($0, kAXSubroleAttribute) as? String == kAXStandardWindowSubrole
        }
        return visible.count == 1 ? visible[0] : nil
    }

    static func isFullScreen(_ window: AXUIElement) -> Bool {
        attribute(window, "AXFullScreen") as? Bool == true
    }

    static func bounds(_ window: AXUIElement) -> CGRect? {
        var origin = CGPoint.zero
        var size = CGSize.zero
        guard let p = attribute(window, kAXPositionAttribute), CFGetTypeID(p) == AXValueGetTypeID(),
              let s = attribute(window, kAXSizeAttribute), CFGetTypeID(s) == AXValueGetTypeID(),
              AXValueGetValue(p as! AXValue, .cgPoint, &origin),
              AXValueGetValue(s as! AXValue, .cgSize, &size) else { return nil }
        return CGRect(origin: origin, size: size)
    }

    @MainActor
    static func place(_ window: AXUIElement, at target: CGRect, side: String = "") async -> Bool {
        AXUIElementSetMessagingTimeout(window, 0.3)
        // With enhanced UI, AX reports the requested frame even while the
        // window is still animating. Let that transition finish before polling.
        var pid: pid_t = 0
        let animated = AXUIElementGetPid(window, &pid) == .success &&
            attribute(AXUIElementCreateApplication(pid), "AXEnhancedUserInterface") as? Bool == true
        return await place(at: target, side: side, animated: animated, read: {
            guard !isFullScreen(window), attribute(window, kAXMinimizedAttribute) as? Bool != true else { return nil }
            return bounds(window)
        }, move: { point in
            var point = point
            guard let value = AXValueCreate(.cgPoint, &point) else { return false }
            return AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, value) == .success
        }, resize: { size in
            var size = size
            guard let value = AXValueCreate(.cgSize, &size) else { return false }
            return AXUIElementSetAttributeValue(window, kAXSizeAttribute as CFString, value) == .success
        })
    }

    // An AX write can succeed before AppKit applies it. A second write during
    // that animation can replace the first one using the old frame.
    @MainActor
    static func place(at target: CGRect, side: String, animated: Bool = false, read: () -> CGRect?,
                      move: (CGPoint) -> Bool, resize: (CGSize) -> Bool) async -> Bool {
        func near(_ a: CGFloat, _ b: CGFloat) -> Bool { abs(a - b) < 1 }
        func positioned(_ rect: CGRect, _ point: CGPoint) -> Bool {
            near(rect.minX, point.x) && near(rect.minY, point.y)
        }
        func sized(_ rect: CGRect, _ size: CGSize) -> Bool {
            near(rect.width, size.width) && near(rect.height, size.height)
        }
        func matches(_ rect: CGRect) -> Bool {
            positioned(rect, target.origin) && sized(rect, target.size)
        }
        // Require two observations so a transient frame cannot finish the command.
        func settle(_ reached: (CGRect) -> Bool) async -> CGRect? {
            if animated {
                do { try await Task.sleep(nanoseconds: 275_000_000) } catch { return nil }
            }
            var previousMatch = false
            let deadline = ProcessInfo.processInfo.systemUptime + 0.45
            repeat {
                do { try await Task.sleep(nanoseconds: 25_000_000) } catch { return nil }
                guard !Task.isCancelled, let rect = read() else { return nil }
                let match = reached(rect)
                if (previousMatch && match) || ProcessInfo.processInfo.systemUptime >= deadline { return rect }
                previousMatch = match
            } while true
        }

        guard !target.isEmpty, !Task.isCancelled, var rect = read() else { return false }
        for _ in 0..<2 {
            if matches(rect) { return true }
            // Shrink before crossing a screen edge, but defer all growth until
            // the new origin is in place. Otherwise macOS caps it at the old edge.
            let fit = CGSize(width: min(rect.width, target.width), height: min(rect.height, target.height))
            if !sized(rect, fit) {
                guard resize(fit), let actual = await settle({ sized($0, fit) }) else { return false }
                rect = actual
            }
            var origin = target.origin
            if side == "right" || side == "right3" { origin.x -= max(0, rect.width - target.width) }
            if side == "bottom" { origin.y -= max(0, rect.height - target.height) }
            if !positioned(rect, origin) {
                guard move(origin), let actual = await settle({ positioned($0, origin) }) else { return false }
                rect = actual
                if !positioned(rect, origin) { continue }
            }
            if !sized(rect, target.size) {
                guard resize(target.size), let actual = await settle(matches) else { return false }
                rect = actual
            }
            if matches(rect) { return true }
        }
        return false
    }
}
