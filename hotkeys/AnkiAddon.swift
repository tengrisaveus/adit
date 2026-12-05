import AppKit

/// Installs AnkiConnect without the user typing its code into Anki: the
/// add-on comes from AnkiWeb (the same download Anki's own "Get Add-ons"
/// makes), is unpacked into Anki's add-on folder, and Anki is restarted so
/// it loads it. Anki asks nothing; its add-on list shows it as installed.
enum AnkiAddon {
    static let code = SetupModel.addonCode
    static let ankiID = "net.ankiweb.anki"

    /// Test build: `--install-ankiconnect DIR` unpacks into DIR instead.
    static var testBase: URL?
    static var base: URL {
        testBase ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/Anki2")
    }
    static var folder: URL { base.appendingPathComponent("addons21/\(code)", isDirectory: true) }
    static var isInstalled: Bool {
        FileManager.default.fileExists(atPath: folder.appendingPathComponent("__init__.py").path)
    }

    /// Downloads, unpacks and restarts Anki. Runs off the main thread; nil on
    /// success, else the reason (logged).
    static func install() -> String? {
        if !isInstalled, let reason = download() { log("ankiconnect: \(reason)"); return reason }
        restartAnki()
        return nil
    }

    /// Anki's version as AnkiWeb wants it: 26.9.5 → 260905 (older 2.1.x → x).
    private static func pointVersion() -> Int {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: ankiID),
              let version = Bundle(url: url)?.infoDictionary?["CFBundleShortVersionString"] as? String else { return 260000 }
        let parts = version.split(separator: ".").compactMap { Int($0) } + [0, 0, 0]
        if parts[0] == 2 { return parts[2] }
        return parts[0] * 10000 + parts[1] * 100 + parts[2]
    }

    static func download() -> String? {
        let url = URL(string: "https://ankiweb.net/shared/download/\(code)?v=2.1&p=\(pointVersion())")!
        var result: (URL?, URLResponse?, Error?)
        let done = DispatchSemaphore(value: 0)
        URLSession.shared.downloadTask(with: url) { file, response, error in
            // The temporary file is removed when this returns: keep it.
            var kept: URL?
            if let file {
                let copy = FileManager.default.temporaryDirectory.appendingPathComponent("ankiconnect-\(UUID().uuidString).zip")
                if (try? FileManager.default.moveItem(at: file, to: copy)) != nil { kept = copy }
            }
            result = (kept, response, error)
            done.signal()
        }.resume()
        guard done.wait(timeout: .now() + 120) == .success else { return "download timed out" }
        guard let zip = result.0, (result.1 as? HTTPURLResponse)?.statusCode == 200 else {
            return "download: \(result.2?.localizedDescription ?? "HTTP \((result.1 as? HTTPURLResponse)?.statusCode ?? 0)")"
        }
        defer { try? FileManager.default.removeItem(at: zip) }

        let fm = FileManager.default
        let staging = base.appendingPathComponent("addons21/.adit-unpacking", isDirectory: true)
        try? fm.removeItem(at: staging)
        do { try fm.createDirectory(at: staging, withIntermediateDirectories: true) } catch { return "folder: \(error.localizedDescription)" }
        let unzip = SetupModel.run("/usr/bin/ditto", ["-x", "-k", zip.path, staging.path])
        guard fm.fileExists(atPath: staging.appendingPathComponent("__init__.py").path) else {
            try? fm.removeItem(at: staging)
            return "unpack failed \(unzip)"
        }
        // What Anki itself writes next to a downloaded add-on.
        let meta: [String: Any] = ["name": "Anki-Connect", "mod": Int(Date().timeIntervalSince1970)]
        try? JSONSerialization.data(withJSONObject: meta).write(to: staging.appendingPathComponent("meta.json"))
        try? fm.removeItem(at: folder)
        do { try fm.moveItem(at: staging, to: folder) } catch { return "move: \(error.localizedDescription)" }
        log("ankiconnect: installed in \(folder.path)")
        return nil
    }

    /// True once Anki has a profile with a collection: before that Anki is
    /// still asking its first-start questions and must not be restarted.
    static var hasProfile: Bool {
        let profiles = (try? FileManager.default.contentsOfDirectory(at: base, includingPropertiesForKeys: nil)) ?? []
        return profiles.contains { FileManager.default.fileExists(atPath: $0.appendingPathComponent("collection.anki2").path) }
    }

    /// Anki loads add-ons when it starts: quit it if it is running, then open it.
    static func restartAnki() {
        for app in NSRunningApplication.runningApplications(withBundleIdentifier: ankiID) {
            app.terminate()
            let end = Date().addingTimeInterval(20)
            while !app.isTerminated, Date() < end { Thread.sleep(forTimeInterval: 0.2) }
        }
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: ankiID) else { return }
        let configuration = NSWorkspace.OpenConfiguration()
        // Anki's first start asks for a language and a profile: show it then.
        configuration.activates = !FileManager.default.fileExists(atPath: base.appendingPathComponent("prefs21.db").path)
        NSWorkspace.shared.openApplication(at: url, configuration: configuration)
    }
}
