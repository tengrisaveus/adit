import AppKit

/// Updates from GitHub releases: at launch and once a day (unless switched
/// off in Settings), or from the menu. A newer release's Adit.dmg is
/// downloaded, its Adit.app put in place of this one, and Adit opens again.
/// Downloaded by Adit itself it is not marked as a download, so macOS does
/// not stop it; it keeps the same signing requirement, so permissions stay.
final class Updater {
    static let shared = Updater()

    /// `ADIT_UPDATE_FEED`: another release JSON (a file:// URL), for testing.
    private let feed = URL(string: ProcessInfo.processInfo.environment["ADIT_UPDATE_FEED"]
                           ?? "https://api.github.com/repos/tengrisaveus/adit/releases/latest")!
    private var busy = false
    private var timer: Timer?

    struct Release {
        let version: String
        let notes: String
        let dmg: URL
    }

    static var currentVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
    }

    func start() {
        // A little after launch, so it does not come up together with setup.
        DispatchQueue.main.asyncAfter(deadline: .now() + 10) {
            if Settings.shared.checkUpdates { self.check(userInitiated: false) }
        }
        timer = Timer.scheduledTimer(withTimeInterval: 24 * 3600, repeats: true) { [weak self] _ in
            if Settings.shared.checkUpdates { self?.check(userInitiated: false) }
        }
    }

    // MARK: checking

    func check(userInitiated: Bool) {
        guard !busy else { return }
        busy = true
        var request = URLRequest(url: feed)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.timeoutInterval = 20
        URLSession.shared.dataTask(with: request) { data, _, error in
            let release = data.flatMap(Self.parse)
            DispatchQueue.main.async {
                self.busy = false
                guard let release else {
                    log("update check failed: \(error?.localizedDescription ?? "unreadable answer")")
                    if userInitiated {
                        self.alert(T("Güncellemeler denetlenemedi", "Could not check for updates"),
                                   T("İnternet bağlantısını kontrol edip yeniden dene.", "Check the internet connection and try again."))
                    }
                    return
                }
                log("update check: latest \(release.version), running \(Self.currentVersion)")
                if Self.isNewer(release.version, than: Self.currentVersion) {
                    self.offer(release)
                } else if userInitiated {
                    self.alert(T("Adit güncel", "Adit is up to date"),
                               String(format: T("%@ en son sürüm.", "%@ is the latest version."), Self.currentVersion))
                }
            }
        }.resume()
    }

    private static func parse(_ data: Data) -> Release? {
        guard let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let tag = json["tag_name"] as? String,
              let assets = json["assets"] as? [[String: Any]],
              let link = assets.first(where: { ($0["name"] as? String) == "Adit.dmg" })?["browser_download_url"] as? String,
              let dmg = URL(string: link) else { return nil }
        let version = tag.hasPrefix("v") ? String(tag.dropFirst()) : tag
        return Release(version: version, notes: json["body"] as? String ?? "", dmg: dmg)
    }

    /// "1.1.10" > "1.1.9"; a missing part counts as 0 ("1.1" == "1.1.0").
    static func isNewer(_ version: String, than current: String) -> Bool {
        let a = version.split(separator: ".").map { Int($0) ?? 0 }
        let b = current.split(separator: ".").map { Int($0) ?? 0 }
        for i in 0..<max(a.count, b.count) {
            let x = i < a.count ? a[i] : 0, y = i < b.count ? b[i] : 0
            if x != y { return x > y }
        }
        return false
    }

    /// The release notes without Markdown marks and without the install
    /// paragraph (that is for people downloading the DMG themselves).
    private static func plainNotes(_ notes: String) -> String {
        notes.components(separatedBy: "\n")
            .filter { !$0.hasPrefix("**Install") }
            .joined(separator: "\n")
            .replacingOccurrences(of: "**", with: "")
            .replacingOccurrences(of: "`", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func offer(_ release: Release) {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = String(format: T("Adit %@ çıktı", "Adit %@ is available"), release.version)
        let notes = Self.plainNotes(release.notes)
        alert.informativeText = String(format: T("Şu an %@ kullanıyorsun.", "You have %@."), Self.currentVersion)
            + (notes.isEmpty ? "" : "\n\n" + notes)
        alert.addButton(withTitle: T("Güncelle", "Update"))
        alert.addButton(withTitle: T("Sonra", "Later"))
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        install(release)
    }

    // MARK: installing

    private func install(_ release: Release) {
        let app = Bundle.main.bundleURL
        guard !AppLocation.outsideApplications else {
            alert(T("Önce Adit’i Uygulamalar’a taşı", "Move Adit to Applications first"),
                  T("Adit disk görüntüsünden çalışıyor; kendini orada güncelleyemez.", "Adit is running from the disk image and cannot update itself there."))
            return
        }
        guard FileManager.default.isWritableFile(atPath: app.deletingLastPathComponent().path) else {
            failed(T("Adit’in bulunduğu klasöre yazma izni yok.", "No permission to write to the folder Adit is in."))
            return
        }
        busy = true
        log("update: downloading \(release.dmg.absoluteString)")
        URLSession.shared.downloadTask(with: release.dmg) { file, _, error in
            // The downloaded file is removed when this returns: keep it.
            var dmg: URL?
            if let file {
                let kept = FileManager.default.temporaryDirectory.appendingPathComponent("Adit-\(release.version).dmg")
                try? FileManager.default.removeItem(at: kept)
                if (try? FileManager.default.moveItem(at: file, to: kept)) != nil { dmg = kept }
            }
            let problem: String? = dmg == nil
                ? T("İndirilemedi: ", "Download failed: ") + (error?.localizedDescription ?? "?")
                : Self.replace(app, from: dmg!, version: release.version)
            if let dmg { try? FileManager.default.removeItem(at: dmg) }
            DispatchQueue.main.async {
                self.busy = false
                if let problem { self.failed(problem); return }
                log("update: installed \(release.version), reopening")
                Adit.relaunchAfterExit(at: app.path, resumeSetup: false)
                Adit.userQuit = true
                NSApp.terminate(nil)
            }
        }.resume()
    }

    /// Puts the Adit.app inside `dmg` in place of `app`. Nil when done,
    /// otherwise what went wrong.
    private static func replace(_ app: URL, from dmg: URL, version: String) -> String? {
        let files = FileManager.default
        guard let work = try? files.url(for: .itemReplacementDirectory, in: .userDomainMask,
                                        appropriateFor: app, create: true) else {
            return T("Geçici klasör oluşturulamadı.", "Could not create a temporary folder.")
        }
        defer { try? files.removeItem(at: work) }
        let mount = files.temporaryDirectory.appendingPathComponent("adit-update-\(UUID().uuidString)")
        guard run("/usr/bin/hdiutil", ["attach", "-nobrowse", "-readonly", "-noautoopen", "-mountpoint", mount.path, dmg.path]) == 0 else {
            return T("Disk görüntüsü açılamadı.", "Could not open the disk image.")
        }
        defer { run("/usr/bin/hdiutil", ["detach", "-force", mount.path]) }

        let new = work.appendingPathComponent(app.lastPathComponent)
        let found = mount.appendingPathComponent("Adit.app")
        guard let bundle = Bundle(url: found),
              bundle.bundleIdentifier == Bundle.main.bundleIdentifier,
              (bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) == version else {
            return T("Disk görüntüsündeki uygulama beklenen Adit değil.", "The app in the disk image is not the expected Adit.")
        }
        guard run("/usr/bin/ditto", [found.path, new.path]) == 0,
              run("/usr/bin/codesign", ["--verify", "--deep", "--strict", new.path]) == 0 else {
            return T("Yeni sürüm kopyalanamadı ya da bozuk.", "The new version could not be copied or is damaged.")
        }
        run("/usr/bin/xattr", ["-dr", "com.apple.quarantine", new.path])
        do {
            // The running Adit keeps working from the old files until it quits.
            _ = try files.replaceItemAt(app, withItemAt: new)
        } catch {
            return T("Eski sürüm değiştirilemedi: ", "Could not replace the old version: ") + error.localizedDescription
        }
        return nil
    }

    @discardableResult
    private static func run(_ tool: String, _ arguments: [String]) -> Int32 {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return -1 }
        process.waitUntilExit()
        return process.terminationStatus
    }

    private func failed(_ reason: String) {
        log("update failed: \(reason)")
        alert(T("Güncelleme yapılamadı", "The update did not work"),
              reason + "\n\n" + T("Yeni sürümü GitHub’dan indirip elle de kurabilirsin.", "You can also download the new version from GitHub and install it yourself."))
    }

    private func alert(_ title: String, _ text: String) {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = text
        alert.runModal()
    }
}
