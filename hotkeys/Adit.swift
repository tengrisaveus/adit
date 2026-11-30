import AppKit

/// Where Adit keeps things, and how it runs the bundled Python.
///
/// The app is self-contained: the Python scripts, dict_record and the note
/// type live in Contents/Resources; settings, the Wiktionary index and logs in
/// ~/Library/Application Support/Adit.
enum Adit {
    static let support: URL = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("Adit", isDirectory: true)
    }()
    static var config: URL { support.appendingPathComponent("config.json") }
    static var formsDB: URL { support.appendingPathComponent("it-forms.sqlite") }
    static var runsLog: URL { support.appendingPathComponent("runs.log") }
    static var appLog: URL { support.appendingPathComponent("adit.log") }

    static let resources = Bundle.main.resourceURL!
    static var script: URL { resources.appendingPathComponent("python/safari_anki.py") }
    static var buildForms: URL { resources.appendingPathComponent("python/build_forms.py") }
    static var helper: URL { resources.appendingPathComponent("dict_record") }
    static var notetype: URL { resources.appendingPathComponent("notetype", isDirectory: true) }

    static let python = "/usr/bin/python3"

    static var environment: [String: String] {
        var env = ProcessInfo.processInfo.environment
        env["ADIT_CONFIG"] = config.path
        env["ADIT_HELPER"] = helper.path
        env["ADIT_FORMS_DB"] = formsDB.path
        env["ADIT_LOG"] = runsLog.path
        env["PATH"] = "/usr/bin:/bin:/usr/sbin:/sbin"
        return env
    }

    /// Runs a bundled Python script; returns exit status and stdout.
    @discardableResult
    static func runPython(_ arguments: [String], input: Data? = nil) -> (status: Int32, output: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: python)
        process.arguments = arguments
        process.environment = environment
        let stdin = Pipe(), stdout = Pipe()
        process.standardInput = input == nil ? FileHandle.nullDevice : stdin
        process.standardOutput = stdout
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return (-1, "Python başlatılamadı: \(error.localizedDescription)") }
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
    static func runMiner(_ profile: String, _ flags: [String] = [], payload: [String: String]? = nil) -> String {
        let input = payload.flatMap { try? JSONSerialization.data(withJSONObject: $0) }
        return runPython([script.path, profile] + flags, input: input).output
    }

    static let defaultConfig: [String: Any] = [
        "anki": ["url": "http://127.0.0.1:8765", "model": "Adit"],
        "profiles": [
            "it": ["deck": "ITA", "dictionary": "Italian - English",
                   "fallback_dictionary": "Italian", "dictionary_filter": "id=\"i_"],
            "en": ["deck": "EN", "dictionary": "English"],
        ],
        "notify": true,
        "max_words": 20,
    ]

    /// First launch: create the support folder and a config. Someone who used
    /// the safari-anki scripts before keeps their config and Wiktionary index.
    static func bootstrap() {
        let files = FileManager.default
        try? files.createDirectory(at: support, withIntermediateDirectories: true)
        let legacy = files.homeDirectoryForCurrentUser.appendingPathComponent("Projects/safari-anki")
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
