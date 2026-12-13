import ApplicationServices
import Foundation

/// Use the focused window's standard zoom menu shortcuts, not a global keystroke that
/// could affect another display. Menu equivalents also follow the app's keyboard layout.
enum AppZoom {
    static func perform(at point: CGPoint, zoomIn: Bool) {
        let system = AXUIElementCreateSystemWide()
        var hit: AXUIElement?
        guard AXUIElementCopyElementAtPosition(system, Float(point.x), Float(point.y), &hit) == .success,
              let hit, let window = element(hit, kAXWindowAttribute),
              let app = element(system, kAXFocusedApplicationAttribute),
              let focused = element(app, kAXFocusedWindowAttribute), CFEqual(window, focused),
              let bar = element(app, kAXMenuBarAttribute) else { return }
        let keys = zoomIn ? ["+", "="] : ["-"]
        guard let item = findShortcut(in: bar, keys: keys) else { return }
        let result = AXUIElementPerformAction(item, kAXPressAction as CFString)
        if result != .success { Log.debug("zoom menu action failed: \(result.rawValue)") }
    }

    private static func attribute(_ item: AXUIElement, _ name: String) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(item, name as CFString, &value) == .success else { return nil }
        return value
    }

    private static func element(_ item: AXUIElement, _ name: String) -> AXUIElement? {
        guard let value = attribute(item, name), CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return (value as! AXUIElement)
    }

    private static func findShortcut(in item: AXUIElement, keys: [String]) -> AXUIElement? {
        if let key = attribute(item, kAXMenuItemCmdCharAttribute) as? String, keys.contains(key),
           let mods = attribute(item, kAXMenuItemCmdModifiersAttribute) as? Int,
           mods == 0 || (key == "+" && mods == 1),
           attribute(item, kAXEnabledAttribute) as? Bool == true { return item }
        for child in attribute(item, kAXChildrenAttribute) as? [AXUIElement] ?? [] {
            if let match = findShortcut(in: child, keys: keys) { return match }
        }
        return nil
    }
}
