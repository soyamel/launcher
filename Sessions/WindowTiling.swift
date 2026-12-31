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

    // Resize before moving. macOS can clamp the position of a wide window
    // against the screen edge if it is moved to the right half first.
    static func place(_ window: AXUIElement, at target: CGRect, side: String) -> Bool {
        var size = target.size
        guard let sizeValue = AXValueCreate(.cgSize, &size) else { return false }
        let resized = AXUIElementSetAttributeValue(window, kAXSizeAttribute as CFString, sizeValue)
        var origin = target.origin
        let actual = bounds(window)
        if let actual {
            // Only oversized windows need an offset to keep the outside edge flush.
            if side == "right" || side == "right3" { origin.x = target.maxX - max(actual.width, target.width) }
            if side == "bottom" { origin.y = target.maxY - max(actual.height, target.height) }
        }
        guard let pos = AXValueCreate(.cgPoint, &origin) else { return false }
        let moved = AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, pos)
        guard moved == .success, resized == .success else { return false }

        // AppKit can cap the first resize at the space below or to the right
        // of the old origin. Once positioned, the full tile fits.
        if let actual, actual.height < target.height || actual.width < target.width {
            return AXUIElementSetAttributeValue(window, kAXSizeAttribute as CFString, sizeValue) == .success
        }
        return true
    }
}
