// Adit: menu bar app with a settings window. Runs while it is open
// unless "Oturum açılınca başlat" is switched on in the settings.
//
//   lookup shortcut (default ctrl-cmd-D, or tap Shift)
//       popup dictionary for the word under the pointer, in any app (OCR)
//   Safari shortcuts (default ctrl-cmd-I / ctrl-cmd-E)
//       add the word selected in Safari (ITA / EN)
//
// Shortcuts, picture size, sentence length, decks and permissions are set in
// the settings window (Settings.swift, SettingsView.swift).

import ApplicationServices
import Carbon.HIToolbox
import Cocoa

Adit.bootstrap()

/// Safari selection -> note (the script reads the selection itself).
func run(_ profile: String) {
    DispatchQueue.global(qos: .userInitiated).async {
        let result = Adit.runMiner(profile)
        log("safari \(profile): \(result)")
    }
}

let lookup = Lookup()
let settings = Settings.shared

func registerHotkeys() {
    HotkeyManager.shared.register([
        (settings.lookupKey, "lookup", { lookup.trigger() }),
        (settings.italianKey, "safari-it", { run("it") }),
        (settings.englishKey, "safari-en", { run("en") }),
    ])
    rebuildMenu()
}

// Tap Shift alone (press and release, no other key, under half a second):
// look up. Esc closes the popup. Global key events need Accessibility.
var shiftDown: Date?
var otherKeySinceShift = false
NSEvent.addGlobalMonitorForEvents(matching: [.flagsChanged, .keyDown]) { event in
    if event.type == .keyDown {
        otherKeySinceShift = true
        if event.keyCode == 53, lookup.isShowing { lookup.close() }  // Esc
        return
    }
    guard settings.shiftLookup else { return }
    let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        .subtracting([.capsLock, .numericPad, .function])
    if flags == .shift {
        shiftDown = Date()
        otherKeySinceShift = false
    } else if flags.isEmpty, let start = shiftDown {
        if !otherKeySinceShift && Date().timeIntervalSince(start) < 0.5 { lookup.trigger() }
        shiftDown = nil
    } else {
        shiftDown = nil
    }
}

final class MenuTarget: NSObject {
    @objc func lookupNow() { lookup.trigger() }
    @objc func addItalian() { run("it") }
    @objc func addEnglish() { run("en") }
    @objc func openSettings() { SettingsWindow.shared.show() }
    @objc func openSetup() { SetupWindow.shared.show() }
    @objc func openLog() {
        NSWorkspace.shared.open(Adit.runsLog)
    }
}

let target = MenuTarget()
let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
if let button = statusItem.button {
    button.image = aditStatusImage()
}

/// Menu titles show the current shortcuts, so it is rebuilt when they change.
func rebuildMenu() {
    let menu = NSMenu()
    let items: [(String, Selector, Hotkey?)] = [
        ("Açılır sözlük", #selector(MenuTarget.lookupNow), settings.lookupKey),
        ("Safari seçimini ekle (ITA)", #selector(MenuTarget.addItalian), settings.italianKey),
        ("Safari seçimini ekle (EN)", #selector(MenuTarget.addEnglish), settings.englishKey),
    ]
    for (title, action, hotkey) in items {
        let item = NSMenuItem(title: hotkey.map { "\(title)    \($0.label)" } ?? title, action: action, keyEquivalent: "")
        item.target = target
        menu.addItem(item)
    }
    if !HotkeyManager.shared.failures.isEmpty {
        menu.addItem(withTitle: "Kısayol çakışması: \(HotkeyManager.shared.failures.joined(separator: ", "))",
                     action: nil, keyEquivalent: "")
    }
    menu.addItem(NSMenuItem.separator())
    let prefs = NSMenuItem(title: "Ayarlar…", action: #selector(MenuTarget.openSettings), keyEquivalent: ",")
    prefs.target = target
    menu.addItem(prefs)
    let setup = NSMenuItem(title: "Kurulum…", action: #selector(MenuTarget.openSetup), keyEquivalent: "")
    setup.target = target
    menu.addItem(setup)
    let logItem = NSMenuItem(title: "Çalışma kaydını göster", action: #selector(MenuTarget.openLog), keyEquivalent: "")
    logItem.target = target
    menu.addItem(logItem)
    menu.addItem(NSMenuItem.separator())
    menu.addItem(withTitle: "Çıkış", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
    statusItem.menu = menu
}

settings.onHotkeysChanged = { registerHotkeys() }
registerHotkeys()

signal(SIGUSR1, SIG_IGN)
signal(SIGUSR2, SIG_IGN)
let usr1 = DispatchSource.makeSignalSource(signal: SIGUSR1, queue: .main)
usr1.setEventHandler { run("it") }
usr1.resume()
let usr2 = DispatchSource.makeSignalSource(signal: SIGUSR2, queue: .main)
usr2.setEventHandler { run("en") }
usr2.resume()

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
// Open the setup checklist if anything required is missing (new Mac).
DispatchQueue.main.async { SetupWindow.shared.showIfNeeded() }
app.run()
