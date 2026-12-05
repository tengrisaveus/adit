import AppKit

/// Where Adit keeps things, and how it runs the bundled Python.
///
/// The app is self-contained: the Python scripts, dict_record and the note
/// type live in Contents/Resources; settings, the Wiktionary index and logs in
/// ~/Library/Application Support/Adit.
enum Adit {
    /// "Adit Test" is a separate build (own bundle id, settings and data).
    static let isTest = Bundle.main.bundleIdentifier?.hasSuffix(".test") ?? false
    static let name = Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String ?? "Adit"

    static let support: URL = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent(name, isDirectory: true)
    }()
    static var wiktionaryDir: URL { support.appendingPathComponent("wiktionary", isDirectory: true) }

    /// Index of a pair; Italian-English may still be the older single file.
    static func wiktionaryDB(_ pair: LanguagePair) -> URL {
        let file = wiktionaryDir.appendingPathComponent("\(pair.wiktionaryName).sqlite")
        if !FileManager.default.fileExists(atPath: file.path), pair.source == "it", pair.target == "en",
           FileManager.default.fileExists(atPath: formsDB.path) {
            return formsDB
        }
        return file
    }
    static var config: URL { support.appendingPathComponent("config.json") }
    static var formsDB: URL { support.appendingPathComponent("it-forms.sqlite") }
    static var runsLog: URL { support.appendingPathComponent("runs.log") }
    static var appLog: URL { support.appendingPathComponent("adit.log") }

    static let resources = Bundle.main.resourceURL!
    static var script: URL { resources.appendingPathComponent("python/safari_anki.py") }
    static var buildForms: URL { resources.appendingPathComponent("python/build_forms.py") }
    static var helper: URL { resources.appendingPathComponent("dict_record") }
    static var notetype: URL { resources.appendingPathComponent("notetype", isDirectory: true) }


    /// Set when the user quits from Adit's own menu (⌘Q): then Adit stays closed.
    static var userQuit = false

    /// Opens Adit again once this process has exited. Screen Recording
    /// permission only takes effect in a new process. `--resume-setup`
    /// brings the setup window back at the permissions step.
    static func relaunchAfterExit(resumeSetup: Bool) {
        let pid = ProcessInfo.processInfo.processIdentifier
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", "while kill -0 \(pid) 2>/dev/null; do sleep 0.2; done; /usr/bin/open \"$0\" --args $1",
                             Bundle.main.bundlePath, resumeSetup ? "--resume-setup" : ""]
        try? process.run()
    }

    /// Restart now (the setup's "Restart Adit" button).
    static func restart() {
        relaunchAfterExit(resumeSetup: SetupWindow.shared.isOpen)
        userQuit = true
        NSApp.terminate(nil)
    }

    static var environment: [String: String] {
        var env = ProcessInfo.processInfo.environment
        env["ADIT_CONFIG"] = config.path
        env["ADIT_HELPER"] = helper.path
        env["ADIT_FORMS_DB"] = formsDB.path
        env["ADIT_DATA"] = wiktionaryDir.path
        env["ADIT_LOG"] = runsLog.path
        env["ADIT_APP"] = "1"   // the app shows the notifications itself
        env["PATH"] = "/usr/bin:/bin:/usr/sbin:/sbin"
        return env
    }

    /// Runs a bundled Python script; returns exit status and stdout.
    @discardableResult
    static func runPython(_ arguments: [String], input: Data? = nil) -> (status: Int32, output: String) {
        guard let python = PythonRuntime.shared.waitForPath() else {
            return (-1, T("Python hazırlanamadı; internet bağlantısını kontrol et.", "Python could not be prepared; check the internet connection."))
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: python)
        process.arguments = arguments
        process.environment = environment
        let stdin = Pipe(), stdout = Pipe()
        process.standardInput = input == nil ? FileHandle.nullDevice : stdin
        process.standardOutput = stdout
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return (-1, T("Python başlatılamadı: ", "Could not start Python: ") + "\(error.localizedDescription)") }
        if let input {
            stdin.fileHandleForWriting.write(input)
            try? stdin.fileHandleForWriting.close()
        }
        let data = stdout.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus,
                String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// safari_anki.py with a profile ("it"/"en") and flags.
    @discardableResult
    /// The add script answers in English: its usual answers in the app
    /// language, for notifications and the popup (anything else as it is).
    static func localized(_ result: String) -> String {
        func after(_ prefix: String) -> String? { result.hasPrefix(prefix) ? String(result.dropFirst(prefix.count)) : nil }
        func split(_ rest: String) -> (String, String)? {
            guard let colon = rest.range(of: ": ") else { return nil }
            return (String(rest[..<colon.lowerBound]), String(rest[colon.upperBound...]))
        }
        if let rest = after("Added to "), let (deck, word) = split(rest) {
            return String(format: T("%@ destesine eklendi: %@", "Added to %@: %@"), deck, word)
        }
        if let rest = after("Already in "), let (deck, word) = split(rest) {
            return String(format: T("Zaten %@ destesinde: %@", "Already in %@: %@"), deck, word)
        }
        if let word = after("No dictionary entry for ") {
            return String(format: T("Sözlükte bulunamadı: %@", "No dictionary entry for %@"), word)
        }
        switch result {
        case "Anki is not running (or AnkiConnect is off).":
            return T("Anki açık değil (ya da AnkiConnect kapalı).", "Anki is not running (or AnkiConnect is off).")
        case "Nothing selected in Safari.": return T("Safari’de seçili bir şey yok.", "Nothing selected in Safari.")
        case "Safari has no open window.": return T("Safari’de açık pencere yok.", "Safari has no open window.")
        default: return result
        }
    }

    static func runMiner(_ profile: String, _ flags: [String] = [], payload: [String: String]? = nil) -> String {
        let input = payload.flatMap { try? JSONSerialization.data(withJSONObject: $0) }
        return runPython([script.path, profile] + flags, input: input).output
    }

    static let defaultConfig: [String: Any] = [
        "anki": ["url": "http://127.0.0.1:8765", "model": "Adit"],
        "profiles": [
            "it-en": ["source": "it", "target": "en", "deck": Languages.defaultDeck("it"),   // Adit's own deck, the recommended choice
                      "apple": true, "wiktionary": true, "apple_format": "bilingual",
                      "dictionary": "Italian - English", "fallback_dictionary": "Italian",
                      "dictionary_filter": "id=\"i_"],
        ],
        "notify": true,
        "max_words": 20,
    ]

    /// First launch: create the support folder and a config. Someone who used
    /// the safari-anki scripts before keeps their config and Wiktionary index.
    static func bootstrap() {
        let files = FileManager.default
        try? files.createDirectory(at: wiktionaryDir, withIntermediateDirectories: true)
        // The test build starts clean, except that it may reuse Adit's
        // Italian-English index instead of downloading it again.
        let legacy = isTest
            ? files.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/Adit-none")
            : files.homeDirectoryForCurrentUser.appendingPathComponent("Projects/safari-anki")
        if isTest {
            let mine = wiktionaryDir.appendingPathComponent("kty-it-en.sqlite")
            let adit = support.deletingLastPathComponent().appendingPathComponent("Adit/it-forms.sqlite")
            if !files.fileExists(atPath: mine.path), files.fileExists(atPath: adit.path) {
                if (try? files.linkItem(at: adit, to: mine)) == nil { try? files.copyItem(at: adit, to: mine) }
            }
        }
        if !files.fileExists(atPath: config.path) {
            let old = legacy.appendingPathComponent("config.json")
            if files.fileExists(atPath: old.path) {
                try? files.copyItem(at: old, to: config)
            } else if let data = try? JSONSerialization.data(withJSONObject: defaultConfig,
                                                              options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]) {
                try? data.write(to: config)
            }
        }
        if !files.fileExists(atPath: formsDB.path) {
            let old = legacy.appendingPathComponent("data/it-forms.sqlite")
            if files.fileExists(atPath: old.path) {
                // Same disk: a hard link costs no space.
                if (try? files.linkItem(at: old, to: formsDB)) == nil {
                    try? files.copyItem(at: old, to: formsDB)
                }
            }
        }
    }
}

/// The word selected in Safari's front tab, with its sentence, URL and title
/// (bundled safari-selection.js, run through Apple Events like the script does).
func readSafariSelection() -> (word: String, sentence: String, url: String, title: String)? {
    guard let page = try? String(contentsOf: Adit.resources.appendingPathComponent("python/safari-selection.js"),
                                 encoding: .utf8) else { return nil }
    let wrapped = "(function () { var __result = ''; var completion = function (v) { __result = String(v); };\n"
        + page + "\nreturn __result; })()"
    let jxa = """
    function run(argv) {
        var safari = Application("Safari");
        if (!safari.running() || safari.windows.length === 0) return "";
        return safari.doJavaScript(argv[0], { in: safari.windows[0].currentTab }) || "";
    }
    """
    let output = SetupModel.run("/usr/bin/osascript", ["-l", "JavaScript", "-e", jxa, wrapped])
        .trimmingCharacters(in: .newlines)
    let parts = output.components(separatedBy: "\u{1F}") + ["", "", "", ""]
    let word = parts[0].trimmingCharacters(in: .whitespacesAndNewlines)
    return word.isEmpty ? nil : (word, parts[1], parts[2], parts[3])
}

func log(_ message: String) {
    let line = "\(ISO8601DateFormatter().string(from: Date())) \(message)\n"
    try? FileManager.default.createDirectory(at: Adit.support, withIntermediateDirectories: true)
    if let handle = try? FileHandle(forWritingTo: Adit.appLog) {
        handle.seekToEndOfFile()
        handle.write(Data(line.utf8))
        try? handle.close()
    } else {
        try? Data(line.utf8).write(to: Adit.appLog)
    }
}

/// Menu bar glyph from the logo pack (adit-menubarTemplate.png + @2x);
/// the drawn arch below is only a fallback.
func aditStatusImage() -> NSImage {
    if let image = Bundle.main.image(forResource: "adit-menubarTemplate") {
        image.isTemplate = true
        return image
    }
    let image = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { rect in
        NSColor.black.setStroke()
        NSColor.black.setFill()
        NSBezierPath(rect: NSRect(x: 2, y: 13, width: 14, height: 2.4)).fill()  // cap beam
        NSBezierPath(rect: NSRect(x: 3.5, y: 2, width: 2.2, height: 11.5)).fill()  // posts
        NSBezierPath(rect: NSRect(x: 12.3, y: 2, width: 2.2, height: 11.5)).fill()
        let arch = NSBezierPath()
        arch.move(to: NSPoint(x: 6.6, y: 2))
        arch.line(to: NSPoint(x: 6.6, y: 8))
        arch.curve(to: NSPoint(x: 11.4, y: 8), controlPoint1: NSPoint(x: 6.6, y: 12.2),
                   controlPoint2: NSPoint(x: 11.4, y: 12.2))
        arch.line(to: NSPoint(x: 11.4, y: 2))
        arch.lineWidth = 1.2
        arch.stroke()
        NSBezierPath(ovalIn: NSRect(x: 7.9, y: 5.2, width: 2.2, height: 2.2)).fill()  // the gem
        return true
    }
    image.isTemplate = true
    return image
}
