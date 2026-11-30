import AppKit
import Carbon.HIToolbox

/// Registers the three global shortcuts from Settings (Carbon hotkeys, no
/// permission needed) and re-registers them when the settings change.
final class HotkeyManager {
    static let shared = HotkeyManager()

    /// Indexed by the hotkey id the Carbon handler receives.
    private(set) var actions: [() -> Void] = []
    private var refs: [EventHotKeyRef] = []
    private(set) var failures: [String] = []

    private init() {
        var eventType = EventTypeSpec(eventClass: OSType(kEventClassKeyboard),
                                      eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, event, _ in
            var hotKeyID = EventHotKeyID()
            GetEventParameter(event, EventParamName(kEventParamDirectObject),
                              EventParamType(typeEventHotKeyID), nil,
                              MemoryLayout<EventHotKeyID>.size, nil, &hotKeyID)
            let index = Int(hotKeyID.id)
            let actions = HotkeyManager.shared.actions
            if index < actions.count { actions[index]() }
            return noErr
        }, 1, &eventType, nil, nil)
    }

    func register(_ bindings: [(Hotkey, String, () -> Void)]) {
        refs.forEach { UnregisterEventHotKey($0) }
        refs = []
        actions = bindings.map { $0.2 }
        failures = []
        for (index, (hotkey, name, _)) in bindings.enumerated() {
            var ref: EventHotKeyRef?
            let status = RegisterEventHotKey(UInt32(hotkey.keyCode), UInt32(hotkey.modifiers),
                                             EventHotKeyID(signature: OSType(0x5341_4E4B), id: UInt32(index)),
                                             GetApplicationEventTarget(), 0, &ref)
            if status == noErr, let ref { refs.append(ref) } else { failures.append("\(name) \(hotkey.label)") }
            log("register \(name) \(hotkey.label): \(status == noErr ? "ok" : "error \(status)")")
        }
    }

    // MARK: recording a new shortcut in the settings window

    static func carbonModifiers(_ flags: NSEvent.ModifierFlags) -> Int {
        var mask = 0
        if flags.contains(.command) { mask |= cmdKey }
        if flags.contains(.control) { mask |= controlKey }
        if flags.contains(.option) { mask |= optionKey }
        if flags.contains(.shift) { mask |= shiftKey }
        return mask
    }

    static func label(_ flags: NSEvent.ModifierFlags, key: String) -> String {
        var text = ""
        if flags.contains(.control) { text += "⌃" }
        if flags.contains(.option) { text += "⌥" }
        if flags.contains(.shift) { text += "⇧" }
        if flags.contains(.command) { text += "⌘" }
        return text + key.uppercased()
    }

    /// The next key press with ⌃, ⌥ or ⌘ in this app's key window; Esc cancels.
    static func record(_ completion: @escaping (Hotkey?) -> Void) {
        var monitor: Any?
        // Our own shortcuts must not fire while one is being typed.
        shared.refs.forEach { UnregisterEventHotKey($0) }
        shared.refs = []
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            let flags = event.modifierFlags.intersection([.command, .control, .option, .shift])
            if event.keyCode == UInt16(kVK_Escape) {
                finish(nil)
                return nil
            }
            guard !flags.intersection([.command, .control, .option]).isEmpty,
                  let key = event.charactersIgnoringModifiers, !key.isEmpty else { return nil }
            finish(Hotkey(keyCode: Int(event.keyCode), modifiers: carbonModifiers(flags),
                          label: label(flags, key: key)))
            return nil
        }
        func finish(_ hotkey: Hotkey?) {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
            completion(hotkey)
            Settings.shared.onHotkeysChanged?()  // re-register (also when cancelled)
        }
    }
}
