// Adit: menu bar app with a settings window. Runs while it is open
// unless "Oturum açılınca başlat" is switched on in the settings.
//
//   tap Shift alone
//       popup dictionary for the word under the pointer, in any app (OCR)
//
// Picture size, sentence length, decks and permissions are set in
// the settings window (Settings.swift, SettingsView.swift).

import ApplicationServices
import Cocoa

// `--check-screen`: a fresh process sees Screen Recording permission given
// after Adit started (the running one only sees it after a restart).
if CommandLine.arguments.contains("--check-screen") {
    print(CGPreflightScreenCaptureAccess() ? "yes" : "no")
    exit(0)
}
// `--ocr-worker`: the text recognition helper Adit starts for itself (OCR.swift).
if CommandLine.arguments.contains("--ocr-worker") {
    OCR.serve()
}
// Writing to a helper that died must not end Adit.
signal(SIGPIPE, SIG_IGN)

SingleInstance.handOverIfRunning()
Adit.bootstrap()

let lookup = Lookup()
let settings = Settings.shared
// The card labels are in the app language: a new one updates the note type
// the next time a card is added.
NotificationCenter.default.addObserver(forName: Settings.languageChanged, object: nil, queue: .main) { _ in
    SetupModel.notetypeChecked = false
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
    let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        .subtracting([.capsLock, .numericPad, .function])
    if flags == .shift {
        shiftDown = Date()
        otherKeySinceShift = false
    } else if flags.isEmpty, let start = shiftDown {
        if settings.shiftLookup && !otherKeySinceShift && Date().timeIntervalSince(start) < 0.5 { lookup.trigger() }
        shiftDown = nil
    } else {
        shiftDown = nil
    }
}

final class MenuTarget: NSObject {
    /// Before setup is finished once, "Settings" leads back to setup.
    @objc func openSettings() {
        if SetupWindow.completed { SettingsWindow.shared.show() } else { SetupWindow.shared.resume() }
    }
    @objc func openSetup() { SetupWindow.shared.show() }
    @objc func openTour() { TourWindow.shared.show() }
    @objc func checkUpdates() { Updater.shared.check(userInitiated: true) }
    @objc func openLog() {
        NSWorkspace.shared.open(Adit.runsLog)
    }
}

let target = MenuTarget()
let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
if let button = statusItem.button {
    button.image = aditStatusImage()
}

/// Rebuilt when the language, setup state or the Shift lookup changes.
func rebuildMenu() {
    let menu = NSMenu()
    // How Adit is used, as a grey hint rather than a button: a lookup started
    // from the menu would read the menu itself, not the word on screen.
    let hint = settings.shiftLookup
        ? T("Sözlük: kelimenin üstünde ⇧ Shift’e dokun", "Dictionary: tap ⇧ Shift over a word")
        : T("Sözlük: Shift ile arama kapalı (Ayarlar)", "Dictionary: Shift lookup is off (Settings)")
    menu.addItem(NSMenuItem(title: hint, action: nil, keyEquivalent: ""))
    menu.addItem(NSMenuItem.separator())
    if SetupWindow.completed {
        let prefs = NSMenuItem(title: T("Ayarlar…", "Settings…"), action: #selector(MenuTarget.openSettings), keyEquivalent: ",")
        prefs.target = target
        menu.addItem(prefs)
        let setup = NSMenuItem(title: T("Kurulum…", "Setup…"), action: #selector(MenuTarget.openSetup), keyEquivalent: "")
        setup.target = target
        menu.addItem(setup)
        let tour = NSMenuItem(title: T("Kısa tur…", "Quick tour…"), action: #selector(MenuTarget.openTour), keyEquivalent: "")
        tour.target = target
        menu.addItem(tour)
    } else {
        let finish = NSMenuItem(title: T("Kurulumu tamamla…", "Finish setup…"), action: #selector(MenuTarget.openSettings), keyEquivalent: ",")
        finish.target = target
        menu.addItem(finish)
    }
    let update = NSMenuItem(title: T("Güncellemeleri denetle…", "Check for Updates…"), action: #selector(MenuTarget.checkUpdates), keyEquivalent: "")
    update.target = target
    menu.addItem(update)
    let logItem = NSMenuItem(title: T("Çalışma kaydını göster", "Show log"), action: #selector(MenuTarget.openLog), keyEquivalent: "")
    logItem.target = target
    menu.addItem(logItem)
    menu.addItem(NSMenuItem.separator())
    let quit = NSMenuItem(title: T("Çıkış", "Quit"), action: #selector(AppDelegate.quit(_:)), keyEquivalent: "q")
    quit.target = appDelegate
    menu.addItem(quit)
    statusItem.menu = menu
}

settings.onShiftLookupChanged = { rebuildMenu() }
NotificationCenter.default.addObserver(forName: Settings.languageChanged, object: nil, queue: .main) { _ in rebuildMenu() }
NotificationCenter.default.addObserver(forName: SetupWindow.completedChanged, object: nil, queue: .main) { _ in rebuildMenu() }
rebuildMenu()
// Text recognition helper, warmed up now so the first lookup is quick.
OCR.shared.warmUp(languages: settings.pairs.map(\.source))
// Python for the dictionary scripts: the system's, or fetched quietly once.
PythonRuntime.shared.ensure()
// Sentence audio from videos: keep the last seconds of sound in memory.
if settings.videoAudio { SystemAudio.shared.start() }
// New releases from GitHub.
Updater.shared.start()

// SIGUSR2 opens the popup: testable without a keyboard.
signal(SIGUSR2, SIG_IGN)
let usr2 = DispatchSource.makeSignalSource(signal: SIGUSR2, queue: .main)
usr2.setEventHandler { lookup.trigger() }
usr2.resume()

let app = NSApplication.shared
let appDelegate = AppDelegate()
app.delegate = appDelegate
app.setActivationPolicy(.accessory)
#if ADIT_TEST
Snapshot.runIfAsked()
DispatchQueue.global().async { log("pair options: " + Languages.options().map(\.id).joined(separator: ", ")) }
#endif
// Open the setup checklist if anything required is missing (new Mac).
// `open Adit.app --args --setup` / `--settings` / `--tour` opens a window directly.
SingleInstance.listen { appDelegate.showAgain(hasVisibleWindows: DockIcon.hasWindows) }
DispatchQueue.main.async {
    if AppLocation.offerMove() { return }
    if CommandLine.arguments.contains("--settings") { SettingsWindow.shared.show() }
    if CommandLine.arguments.contains("--tour") { TourWindow.shared.show(); return }
    if CommandLine.arguments.contains("--resume-setup") { SetupWindow.shared.show(step: SetupModel.Page.permissions) }
    else if CommandLine.arguments.contains("--setup") { SetupWindow.shared.show() } else { SetupWindow.shared.showIfNeeded() }
}
app.run()
