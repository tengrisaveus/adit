import AppKit
import SwiftUI

/// Adit lives in the menu bar. While Setup or Settings is open it also shows
/// in the Dock and in ⌘Tab, with a menu bar of its own, so a minimized or
/// hidden window can be found again. When they are all closed Adit leaves
/// the Dock, and after Setup a hint points at the menu bar icon.
enum DockIcon {
    private static var windows: [NSWindow] = []

    static func show(_ window: NSWindow, hintOnClose: Bool = false) {
        if !windows.contains(window) {
            windows.append(window)
            NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: window, queue: .main) { _ in
                DispatchQueue.main.async {
                    guard !windows.contains(where: { $0.isVisible || $0.isMiniaturized }) else { return }
                    NSApp.setActivationPolicy(.accessory)
                    if hintOnClose { MenuBarHint.show() }
                }
            }
        }
        if NSApp.activationPolicy() != .regular {
            NSApp.mainMenu = mainMenu()
            NSApp.setActivationPolicy(.regular)
        }
    }

    static var hasWindows: Bool { windows.contains { $0.isVisible || $0.isMiniaturized } }

    /// Dock icon clicked: bring the windows back.
    static func reopen() {
        for window in windows where window.isMiniaturized { window.deminiaturize(nil) }
        windows.first { $0.isVisible }?.makeKeyAndOrderFront(nil)
    }

    private static func mainMenu() -> NSMenu {
        let bar = NSMenu()
        func menu(_ title: String, _ items: [NSMenuItem]) {
            let menu = NSMenu(title: title)
            items.forEach(menu.addItem)
            let holder = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            holder.submenu = menu
            bar.addItem(holder)
        }
        func item(_ title: String, _ action: Selector, _ key: String, _ modifiers: NSEvent.ModifierFlags = .command) -> NSMenuItem {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
            item.keyEquivalentModifierMask = modifiers
            return item
        }
        menu("Adit", [
            item(T("Adit’i gizle", "Hide Adit"), #selector(NSApplication.hide(_:)), "h"),
            .separator(),
            item(T("Çıkış", "Quit"), #selector(AppDelegate.quit(_:)), "q"),
        ])
        menu(T("Düzen", "Edit"), [
            item(T("Geri al", "Undo"), Selector(("undo:")), "z"),
            item(T("Yinele", "Redo"), Selector(("redo:")), "z", [.command, .shift]),
            .separator(),
            item(T("Kes", "Cut"), #selector(NSText.cut(_:)), "x"),
            item(T("Kopyala", "Copy"), #selector(NSText.copy(_:)), "c"),
            item(T("Yapıştır", "Paste"), #selector(NSText.paste(_:)), "v"),
            item(T("Tümünü seç", "Select All"), #selector(NSText.selectAll(_:)), "a"),
        ])
        menu(T("Pencere", "Window"), [
            item(T("Küçült", "Minimize"), #selector(NSWindow.performMiniaturize(_:)), "m"),
            item(T("Kapat", "Close"), #selector(NSWindow.performClose(_:)), "w"),
        ])
        return bar
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showAgain(hasVisibleWindows: flag)
        return true
    }

    /// Adit opened again (Finder, Launchpad, a second copy) while it runs:
    /// an unfinished setup comes back, otherwise its windows or Settings.
    func showAgain(hasVisibleWindows: Bool) {
        if hasVisibleWindows { DockIcon.reopen(); NSApp.activate(ignoringOtherApps: true) }
        else if !SetupWindow.completed { SetupWindow.shared.resume() }
        else { SettingsWindow.shared.show() }
    }

    /// Quit from Adit's own menu: stay closed.
    @objc func quit(_ sender: Any?) {
        Adit.userQuit = true
        NSApp.terminate(sender)
    }

    /// After Screen Recording is allowed, macOS asks to "Quit & Reopen" but
    /// does not always open a menu bar app again. Quit by anything but Adit's
    /// own menu while setup waits for that permission: open again at that step.
    func applicationWillTerminate(_ notification: Notification) {
        if !Adit.userQuit, SetupWindow.shared.waitingForScreenPermission {
            Adit.relaunchAfterExit(resumeSetup: true)
        }
    }
}

/// "Adit is up here": a small note right under the menu bar icon, once,
/// the first time Setup is closed. A panel placed from the icon's own frame
/// (an NSPopover opened while Adit leaves the Dock lands in the wrong place).
enum MenuBarHint {
    private static var panel: NSPanel?
    private static var monitor: Any?
    private static let shownKey = "menuBarHintShown"

    static func show() {
        #if !ADIT_TEST
        guard !UserDefaults.standard.bool(forKey: shownKey) else { return }
        #endif
        // Let the menu bar settle after Adit leaves the Dock.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { present() }
    }

    private static func present() {
        guard let button = statusItem.button, let window = button.window,
              let screen = window.screen ?? NSScreen.main else { return }
        UserDefaults.standard.set(true, forKey: shownKey)
        close()
        let icon = window.convertToScreen(button.convert(button.bounds, to: nil))
        let host = NSHostingView(rootView: MenuBarHintView())
        let size = host.fittingSize
        // Centered under the icon, just below the menu bar, kept on screen.
        var x = icon.midX - size.width / 2
        x = min(max(x, screen.visibleFrame.minX + 8), screen.visibleFrame.maxX - size.width - 8)
        let y = screen.visibleFrame.maxY - size.height - 6
        let panel = NSPanel(contentRect: NSRect(x: x, y: y, width: size.width, height: size.height),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .transient]
        host.rootView = MenuBarHintView(caretX: icon.midX - x)
        panel.contentView = host
        panel.orderFrontRegardless()
        self.panel = panel
        monitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { _ in close() }
        DispatchQueue.main.asyncAfter(deadline: .now() + 7) { [weak panel] in if panel === self.panel { close() } }
    }

    static func close() {
        panel?.orderOut(nil)
        panel = nil
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }
}

private struct MenuBarHintView: View {
    var caretX: CGFloat = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // A small caret pointing up at the icon.
            Triangle().fill(Color(nsColor: .windowBackgroundColor))
                .frame(width: 16, height: 8)
                .offset(x: max(14, caretX - 8))
            HStack(alignment: .top, spacing: 10) {
                AditMark(size: 22)
                VStack(alignment: .leading, spacing: 3) {
                    Text(T("Adit burada çalışıyor", "Adit keeps running up here")).font(.system(size: 13, weight: .semibold))
                    Text(SetupWindow.completed ? T("Ayarlar ve kurulum bu simgenin menüsünde.", "Settings and setup are in this icon’s menu.")
                                               : T("Kurulumu bu simgenin menüsünden tamamlayabilirsin.", "You can finish setup from this icon’s menu."))
                        .font(.system(size: 12)).foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 14).padding(.vertical, 11)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color(nsColor: .windowBackgroundColor)))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.5))
        }
        .fixedSize()
        .padding(.horizontal, 1)
    }
}

private struct Triangle: Shape {
    func path(in rect: CGRect) -> Path {
        Path { p in
            p.move(to: CGPoint(x: rect.midX, y: rect.minY))
            p.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
            p.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
            p.closeSubpath()
        }
    }
}
