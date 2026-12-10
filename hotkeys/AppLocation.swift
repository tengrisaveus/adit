import AppKit

/// One Adit at a time. Opened again while it runs (a second copy, say one on
/// the disk image and one in Applications, or two launches at once), the
/// newer process asks the one already running to show itself and quits.
enum SingleInstance {
    private static let showNote = Notification.Name((Bundle.main.bundleIdentifier ?? "local.adit") + ".show")

    static func handOverIfRunning() {
        guard let id = Bundle.main.bundleIdentifier else { return }
        let me = NSRunningApplication.current
        let myStart = me.launchDate ?? Date()
        let older = NSRunningApplication.runningApplications(withBundleIdentifier: id).first { other in
            guard other.processIdentifier != me.processIdentifier, !other.isTerminated else { return false }
            let start = other.launchDate ?? Date()
            return start < myStart || (start == myStart && other.processIdentifier < me.processIdentifier)
        }
        guard let older else { return }
        log("already running (pid \(older.processIdentifier)): handing over and quitting")
        DistributedNotificationCenter.default().postNotificationName(showNote, object: nil, userInfo: nil,
                                                                     deliverImmediately: true)
        older.activate()
        exit(0)
    }

    /// In the running Adit: another copy was opened.
    static func listen(_ handler: @escaping () -> Void) {
        DistributedNotificationCenter.default().addObserver(forName: showNote, object: nil, queue: .main) { _ in handler() }
    }
}

/// Opened straight from the disk image (or from Downloads, where macOS runs
/// it from a hidden read-only copy): offer to put Adit in Applications and
/// open it from there, so there is one Adit and its permissions stick.
enum AppLocation {
    private static var path: String { Bundle.main.bundlePath }

    static var outsideApplications: Bool {
        path.hasPrefix("/Volumes/") || path.contains("/AppTranslocation/")
    }

    /// True when Adit is being moved and will open again from Applications.
    static func offerMove() -> Bool {
        guard outsideApplications else { return false }
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = T("Adit’i Uygulamalar klasörüne taşı", "Move Adit to Applications")
        alert.informativeText = T("Adit şu an disk görüntüsünden açıldı. Uygulamalar klasörüne kopyalayıp oradan açayım mı? Böylece tek bir Adit olur ve izinler kalıcı olur.",
                                  "Adit was opened from the disk image. Copy it to Applications and open it from there? Then there is one Adit and its permissions stay.")
        alert.addButton(withTitle: T("Uygulamalar’a taşı", "Move to Applications"))
        alert.addButton(withTitle: T("Şimdi değil", "Not now"))
        guard alert.runModal() == .alertFirstButtonReturn else { return false }

        let files = FileManager.default
        let destination = URL(fileURLWithPath: "/Applications").appendingPathComponent(URL(fileURLWithPath: path).lastPathComponent)
        do {
            // An older Adit there is replaced (it goes to the Trash).
            if files.fileExists(atPath: destination.path) { try files.trashItem(at: destination, resultingItemURL: nil) }
            try files.copyItem(at: URL(fileURLWithPath: path), to: destination)
        } catch {
            log("move to Applications failed: \(error.localizedDescription)")
            let failed = NSAlert()
            failed.messageText = T("Adit taşınamadı", "Adit could not be moved")
            failed.informativeText = T("Adit’i disk görüntüsünden Uygulamalar klasörüne sürükle ve oradan aç.",
                                       "Drag Adit from the disk image to the Applications folder and open it from there.")
            failed.runModal()
            return false
        }
        // You already chose to open this copy; the one in Applications should
        // not be stopped again as a download (that is what Finder does too).
        _ = SetupModel.run("/usr/bin/xattr", ["-dr", "com.apple.quarantine", destination.path])
        log("moved to \(destination.path)")
        Adit.relaunchAfterExit(at: destination.path, resumeSetup: false)
        Adit.userQuit = true
        NSApp.terminate(nil)
        return true
    }
}
