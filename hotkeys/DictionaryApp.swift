import AppKit
import ApplicationServices

/// Turns Apple dictionaries on for the user: opens Dictionary ▸ Settings,
/// searches for the dictionary so it is the only row, and ticks it (macOS
/// then downloads it). Uses the Accessibility permission; without it, or if
/// the Settings window looks different, Dictionary just opens and the user
/// ticks the box.
enum DictionaryApp {
    static let bundleID = "com.apple.Dictionary"

    /// Dictionary was not running before Adit opened it: Adit may close it.
    private(set) static var openedByAdit = false

    /// `names`: identifiers or short names. `completion` (on main): true if
    /// every dictionary was found in Settings and is now ticked.
    static func turnOn(_ names: [String], tick: Bool = true, completion: @escaping (Bool) -> Void = { _ in }) {
        turnOnEach(names, tick: tick, quietly: false) { ticked in completion(ticked.count == Set(names).count) }
    }

    /// Like turnOn, but reports which of `names` are ticked now. `quietly`:
    /// Dictionary opens in the background and hides once every box is
    /// ticked, so the user stays in Adit; if a box could not be ticked it
    /// comes to the front for the user to tick.
    static func turnOnEach(_ names: [String], tick: Bool = true, quietly: Bool,
                           completion: @escaping (Set<String>) -> Void) {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else {
            completion([]); return
        }
        if NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).isEmpty { openedByAdit = true }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = !quietly
        NSWorkspace.shared.openApplication(at: url, configuration: configuration) { app, _ in
            guard let app, AXIsProcessTrusted() else {
                DispatchQueue.main.async { app?.activate(); completion([]) }
                return
            }
            DispatchQueue.global(qos: .userInitiated).async {
                let ticked = automate(pid: app.processIdentifier, names: names, tick: tick)
                DispatchQueue.main.async {
                    if quietly {
                        if ticked.count == Set(names).count { app.hide() } else { app.activate() }
                    }
                    completion(ticked)
                }
            }
        }
    }

    /// Closes Dictionary once its downloads are done, if Adit opened it.
    static func closeIfOpenedByAdit() {
        guard openedByAdit else { return }
        openedByAdit = false
        NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).forEach { $0.terminate() }
    }

    private static func automate(pid: pid_t, names: [String], tick: Bool) -> Set<String> {
        let app = AXUIElementCreateApplication(pid)
        guard let window = settingsWindow(app),
              let field = find(window, role: kAXTextFieldRole, subrole: kAXSearchFieldSubrole) else { return [] }
        var ticked = Set<String>()
        for name in names where turnOn(Languages.dictionaryName(name), field: field, window: window, tick: tick) {
            ticked.insert(name)
        }
        // Leave the list unfiltered for anyone who looks at it.
        AXUIElementSetAttributeValue(field, kAXValueAttribute as CFString, "" as CFString)
        return ticked
    }

    /// Dictionary ▸ Settings, opened with its ⌘, menu item if needed: the
    /// window with a search field and the list of dictionaries (checkboxes).
    /// The main window has a search field too, but no checkboxes.
    private static func settingsWindow(_ app: AXUIElement) -> AXUIElement? {
        var pressed = false
        for _ in 0..<40 {   // up to ~8 s while Dictionary starts
            if let window = windows(app).first(where: {
                find($0, role: kAXTextFieldRole, subrole: kAXSearchFieldSubrole) != nil && find($0, role: kAXCheckBoxRole) != nil
            }) {
                return window
            }
            if !pressed, let item = settingsMenuItem(app) {
                pressed = AXUIElementPerformAction(item, kAXPressAction as CFString) == .success
            }
            Thread.sleep(forTimeInterval: 0.2)
        }
        return nil
    }

    private static func turnOn(_ name: String, field: AXUIElement, window: AXUIElement, tick: Bool) -> Bool {
        AXUIElementSetAttributeValue(field, kAXFocusedAttribute as CFString, kCFBooleanTrue)
        // Typed through the field editor, so the list filters as if the user typed it.
        var whole = CFRange(location: 0, length: (string(field, kAXValueAttribute) ?? "").utf16.count)
        if let range = AXValueCreate(.cfRange, &whole) {
            AXUIElementSetAttributeValue(field, kAXSelectedTextRangeAttribute as CFString, range)
        }
        guard AXUIElementSetAttributeValue(field, kAXSelectedTextAttribute as CFString, name as CFString) == .success
        else { return false }
        for _ in 0..<15 {
            Thread.sleep(forTimeInterval: 0.2)
            let boxes = findAll(window, role: kAXCheckBoxRole)
            guard boxes.count == 1 else { continue }
            if (value(boxes[0]) as? Int) == 1 { return true }
            guard tick else { return false }
            AXUIElementPerformAction(boxes[0], kAXPressAction as CFString)
            Thread.sleep(forTimeInterval: 0.3)
            return (value(boxes[0]) as? Int) == 1
        }
        return false
    }

    // MARK: accessibility helpers

    private static func value(_ element: AXUIElement, _ attribute: String = kAXValueAttribute) -> AnyObject? {
        var result: AnyObject?
        AXUIElementCopyAttributeValue(element, attribute as CFString, &result)
        return result
    }

    private static func string(_ element: AXUIElement, _ attribute: String) -> String? {
        value(element, attribute) as? String
    }

    private static func children(_ element: AXUIElement) -> [AXUIElement] {
        value(element, kAXChildrenAttribute) as? [AXUIElement] ?? []
    }

    private static func windows(_ app: AXUIElement) -> [AXUIElement] {
        value(app, kAXWindowsAttribute) as? [AXUIElement] ?? []
    }

    /// The menu item with the ⌘, shortcut (Dictionary ▸ Settings…), whatever its language.
    private static func settingsMenuItem(_ app: AXUIElement) -> AXUIElement? {
        guard let bar = value(app, kAXMenuBarAttribute) else { return nil }
        for menu in children(bar as! AXUIElement) {
            for list in children(menu) {
                for item in children(list) where string(item, kAXMenuItemCmdCharAttribute) == ","
                    && (value(item, kAXMenuItemCmdModifiersAttribute) as? Int) == 0 {
                    return item
                }
            }
        }
        return nil
    }

    private static func find(_ element: AXUIElement, role: String, subrole: String? = nil, depth: Int = 0) -> AXUIElement? {
        if string(element, kAXRoleAttribute) == role, subrole == nil || string(element, kAXSubroleAttribute) == subrole {
            return element
        }
        guard depth < 12 else { return nil }
        for child in children(element) {
            if let found = find(child, role: role, subrole: subrole, depth: depth + 1) { return found }
        }
        return nil
    }

    private static func findAll(_ element: AXUIElement, role: String, depth: Int = 0) -> [AXUIElement] {
        if string(element, kAXRoleAttribute) == role { return [element] }
        guard depth < 12 else { return [] }
        return children(element).flatMap { findAll($0, role: role, depth: depth + 1) }
    }
}
