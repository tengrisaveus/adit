import AppKit
import ApplicationServices
import Combine
import SwiftUI

/// What Adit needs on a new Mac, checked in the background. The setup
/// window walks through it one step at a time.
final class SetupModel: ObservableObject {
    enum Check: Equatable { case checking, ok, missing, working }

    static var steps: [String] { [T("Başla", "Welcome"), T("Tanıtım", "About"), T("Dil", "Language"), "Anki", T("İzinler", "Permissions"), T("Sözlükler", "Dictionaries"), T("Hazır", "Ready")] }
    /// The steps by name, in the order of `steps`.
    enum Page {
        static let welcome = 0, intro = 1, languages = 2, anki = 3, permissions = 4, dictionaries = 5, done = 6
    }
    static let addonCode = "2055492159"

    /// Kept across launches, so an unfinished setup opens where it was left.
    /// ("setupPage": "setupStep" counted the steps before the intro existed.)
    @Published var step = UserDefaults.standard.integer(forKey: "setupPage") {
        didSet { UserDefaults.standard.set(step, forKey: "setupPage") }
    }
    @Published var ankiInstalled = true
    @Published var addonInstalled = true
    /// AnkiAddon.install() is running / failed (then the manual steps show).
    @Published var installingAddon = false
    /// Adit is (re)starting Anki so it loads AnkiConnect.
    @Published var restartingAnki = false
    /// The decks in Anki, for "use my own deck".
    @Published var ankiDecks: [String] = []
    private var ankiRestarts = 0
    private var lastAnkiRestart = Date.distantPast
    private var openedAnki = false
    @Published var addonFailed = false
    /// "Already installed" on the why-Anki page: go to the checklist anyway.
    @Published var ankiWhySkipped = false
    @Published var ankiConnect = Check.checking
    @Published var notetype = Check.checking
    @Published var installed: Set<String> = []
    /// Apple dictionaries Adit ticked in Dictionary ▸ Settings (macOS downloads them).
    @Published var turnedOn: Set<String> = []
    /// Ones Adit could not tick: the user does it in the window that opened.
    @Published var tickByHand: Set<String> = []
    /// Apple dictionaries on the dictionary step: Adit turns the missing
    /// ones on by itself, waits for macOS to download them, then closes
    /// Dictionary again.
    enum DictionaryJob: Equatable { case idle, opening, downloading, done }
    @Published var dictionaryJob = DictionaryJob.idle
    private var dictionariesTried = false

    /// Apple dictionaries the chosen languages need that are not on the Mac.
    var missingDictionaries: [String] {
        var seen = Set<String>()
        return pairs.flatMap { Languages.missingDictionaries($0, installed: installed) }.filter { seen.insert($0).inserted }
    }
    @Published var screen = CGPreflightScreenCaptureAccess()
    /// "Allow" was clicked for Screen Recording: macOS applies it only after a restart.
    @Published var screenRequested = false
    @Published var accessibility = AXIsProcessTrusted()

    // Language step
    @Published var options: [LanguagePair] = []
    /// Chosen languages: source → language of the meanings.
    @Published var chosen: [String: String] = [:]

    var pairs: [LanguagePair] { Settings.shared.pairs }

    var dictionariesOK: Bool {
        pairs.allSatisfy { pair in !pair.apple || [pair.dictionary, pair.fallback].compactMap { $0 }.allSatisfy(installed.contains) }
    }

    var ready: Bool {
        ankiConnect == .ok && notetype == .ok && screen && accessibility && !pairs.isEmpty && dictionariesOK
    }
    /// Everything but what needs Anki open (AnkiConnect and the note type).
    var readyExceptAnki: Bool { screen && accessibility && !pairs.isEmpty && dictionariesOK }

    private func main(_ change: @escaping () -> Void) { DispatchQueue.main.async(execute: change) }

    // MARK: checks

    func checkAll(completion: (() -> Void)? = nil) {
        DispatchQueue.global(qos: .userInitiated).async {
            PythonRuntime.shared.ensure()
            let installed = Set(Languages.installedDictionaries())
            let options = Languages.options(installed: Array(installed))
            self.main {
                self.installed = installed
                self.options = options
                if self.chosen.isEmpty { self.loadLanguages() }
                self.checkDictionaryJob()
            }
            self.checkAnki()
            self.checkPermissions()
            if let completion { self.main(completion) }
        }
    }

    // MARK: decks

    /// Adit's decks, one per language ("Adit::İtalyanca"): created with the note type.
    func useRecommendedDecks() {
        Settings.shared.pairs = Settings.shared.pairs.map { var pair = $0; pair.deck = Languages.defaultDeck(pair.source); return pair }
        checkAnki()
    }

    /// Cards go into a deck the user already has; starts with their first one.
    func useOwnDecks() {
        let recommended = Set(Settings.shared.pairs.map { Languages.defaultDeck($0.source) })
        let first = ankiDecks.first { !recommended.contains($0) && $0 != "Adit" } ?? ankiDecks.first ?? "Default"
        Settings.shared.pairs = Settings.shared.pairs.map { var pair = $0; pair.deck = first; return pair }
        checkAnki()
    }

    func setDeck(_ deck: String, for id: String) {
        Settings.shared.pairs = Settings.shared.pairs.map { var pair = $0; if pair.id == id { pair.deck = deck }; return pair }
        checkAnki()
    }

    /// "Check again": also lets Adit restart Anki once more.
    func checkAgain() {
        ankiRestarts = 0
        lastAnkiRestart = .distantPast
        openedAnki = false
        checkAll()
    }

    func checkPermissions() {
        main {
            self.screen = CGPreflightScreenCaptureAccess()
            self.accessibility = AXIsProcessTrusted()
            self.restartIfScreenAllowed()
        }
    }

    /// Screen Recording only works after Adit restarts, so once the user has
    /// allowed it Adit restarts by itself and setup comes back at this step.
    /// Not again right after such a restart, so it can never loop.
    private func restartIfScreenAllowed() {
        guard screenRequested, !screen, !CommandLine.arguments.contains("--resume-setup") else { return }
        DispatchQueue.global(qos: .userInitiated).async {
            if Permissions.screenAllowedNow() { self.main { Adit.restart() } }
        }
    }

    func checkAnki() {
        DispatchQueue.global(qos: .userInitiated).async {
            var running = Self.anki("version") != nil
            var installed = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "net.ankiweb.anki") != nil
            #if ADIT_TEST
            // `--no-anki`: act as a Mac without Anki (the why-Anki page).
            if CommandLine.arguments.contains("--no-anki") { running = false; installed = false }
            // `--anki-not-set-up`: Anki is there, the add-on is not.
            let notSetUp = CommandLine.arguments.contains("--anki-not-set-up")
            if notSetUp { running = false }
            #else
            let notSetUp = false
            #endif
            let addon = !notSetUp && FileManager.default.fileExists(atPath: FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent("Library/Application Support/Anki2/addons21/\(Self.addonCode)").path)
            let notetype = running ? self.notetypeReady() : false
            let decks = running ? (Self.anki("deckNames") as? [String] ?? []).sorted() : []
            self.main {
                if running { self.ankiDecks = decks }
                self.ankiInstalled = installed || running
                self.addonInstalled = addon || running
                self.ankiConnect = running ? .ok : .missing
                if self.notetype != .working { self.notetype = running ? (notetype ? .ok : .missing) : .missing }
                self.startAnkiIfNeeded(connected: running, addon: addon)
            }
        }
    }

    /// AnkiConnect is in Anki's add-on folder but does not answer: Anki was
    /// open when it was added (add-ons load when Anki starts) or Anki is
    /// closed. On the Anki step Adit then restarts or opens Anki by itself:
    /// a closed Anki once, a running one at most twice, never in the first
    /// seconds after it started or while it asks its first-start questions.
    private func startAnkiIfNeeded(connected: Bool, addon: Bool) {
        guard step == Page.anki, !connected, addon, ankiInstalled, !installingAddon, !restartingAnki else { return }
        if let anki = NSRunningApplication.runningApplications(withBundleIdentifier: AnkiAddon.ankiID).first {
            guard AnkiAddon.hasProfile, ankiRestarts < 2,
                  Date().timeIntervalSince(lastAnkiRestart) > 45,
                  Date().timeIntervalSince(anki.launchDate ?? .distantPast) > 15 else { return }
            ankiRestarts += 1
        } else {
            guard !openedAnki else { return }
            openedAnki = true
        }
        lastAnkiRestart = Date()
        restartingAnki = true
        log("setup: AnkiConnect not answering, (re)starting Anki")
        DispatchQueue.global(qos: .userInitiated).async {
            AnkiAddon.restartAnki()
            // Anki needs a few seconds to open AnkiConnect's port.
            for _ in 0..<20 where Self.anki("version") == nil { Thread.sleep(forTimeInterval: 1) }
            self.main { self.restartingAnki = false; self.checkAnki() }
        }
    }

    private func notetypeReady() -> Bool {
        let config = Settings.readConfig()
        let model = (config["anki"] as? [String: Any])?["model"] as? String ?? "Adit"
        let models = Self.anki("modelNames") as? [String] ?? []
        let decks = Set(Self.anki("deckNames") as? [String] ?? [])
        return models.contains(model) && Settings.shared.pairs.allSatisfy { decks.contains($0.deck) }
    }

    // MARK: language step

    /// Starts from the pairs already set up.
    private func loadLanguages() {
        chosen = Dictionary(pairs.map { ($0.source, $0.target) }, uniquingKeysWith: { first, _ in first })
    }

    private func byName(_ codes: [String]) -> [String] {
        Array(Set(codes)).sorted { Languages.name($0).localizedCompare(Languages.name($1)) == .orderedAscending }
    }

    /// Every language Apple's dictionaries (or a set-up pair) can serve.
    var sources: [String] { byName(options.map(\.source) + pairs.map(\.source)) }

    /// Languages the meanings of `source` can be shown in.
    func targets(for source: String) -> [String] {
        byName(options.filter { $0.source == source }.map(\.target) + pairs.filter { $0.source == source }.map(\.target))
    }

    /// The Mac's language if possible, then English, then the language itself.
    private func defaultTarget(_ source: String) -> String {
        let targets = targets(for: source)
        let mac = String((Locale.preferredLanguages.first ?? "en").prefix(2))
        for candidate in [mac, "en"] where candidate != source && targets.contains(candidate) { return candidate }
        if targets.contains(source) { return source }
        return targets.first ?? "en"
    }

    func toggle(_ source: String) {
        if chosen[source] != nil { chosen[source] = nil } else { chosen[source] = defaultTarget(source) }
    }

    func pair(_ source: String, _ target: String) -> LanguagePair? {
        pairs.first { $0.source == source && $0.target == target }
            ?? options.first { $0.source == source && $0.target == target }
    }

    /// Keeps the chosen pairs that already exist as they are; adds the new ones.
    func applyLanguages() {
        let result = byName(Array(chosen.keys)).compactMap { pair($0, chosen[$0]!) }
        if result.map(\.id) != pairs.map(\.id) { Settings.shared.pairs = result }
    }

    // MARK: fixes


    func openAnki(copyCode: Bool) {
        if !ankiInstalled {
            NSWorkspace.shared.open(URL(string: "https://apps.ankiweb.net")!)
            return
        }
        if copyCode { self.copyCode() }
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "net.ankiweb.anki") {
            NSWorkspace.shared.openApplication(at: url, configuration: .init())
        }
    }

    /// Fetches AnkiConnect into Anki and restarts Anki; the timer then sees it connect.
    func installAddon() {
        installingAddon = true
        addonFailed = false
        DispatchQueue.global(qos: .userInitiated).async {
            let failure = AnkiAddon.install()
            // Anki needs a few seconds to start and open AnkiConnect's port.
            Thread.sleep(forTimeInterval: failure == nil ? 4 : 0)
            self.main {
                self.installingAddon = false
                self.addonFailed = failure != nil
                self.checkAnki()
            }
        }
    }

    func copyCode() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(Self.addonCode, forType: .string)
    }

    /// On the dictionary step: once, turn every missing dictionary on.
    func turnOnMissingOnce() {
        guard !dictionariesTried else { return }
        checkAll {
            guard !self.dictionariesTried, self.step == Page.dictionaries, !self.missingDictionaries.isEmpty else { return }
            self.dictionariesTried = true
            self.turnOnMissing()
        }
    }

    /// Ticks the missing dictionaries in Dictionary ▸ Settings (in the
    /// background); macOS downloads them; checkDictionaryJob() closes
    /// Dictionary when they are all there.
    func turnOnMissing() {
        let names = missingDictionaries
        guard !names.isEmpty else { return }
        dictionaryJob = .opening
        DictionaryApp.turnOnEach(names, quietly: true) { ticked in
            self.turnedOn.formUnion(ticked)
            self.tickByHand = Set(names).subtracting(ticked)
            self.dictionaryJob = .downloading
            NSApp.activate(ignoringOtherApps: true)
            if self.tickByHand.isEmpty { SetupWindow.shared.bringToFront() }
            self.checkDictionaryJob()
        }
    }

    func turnOn(_ dictionary: String) {
        tickByHand.remove(dictionary)
        turnOnMissing()
    }

    /// Every dictionary there: done, and Dictionary closes if Adit opened it.
    private func checkDictionaryJob() {
        guard dictionaryJob == .downloading, missingDictionaries.isEmpty else { return }
        dictionaryJob = .done
        DictionaryApp.closeIfOpenedByAdit()
        log("setup: Apple dictionaries ready")
    }

    func createNotetype() {
        notetype = .working
        DispatchQueue.global(qos: .userInitiated).async {
            _ = Self.ensureAnki(decks: Set(Settings.shared.pairs.map(\.deck)))
            let ok = self.notetypeReady()
            self.main { self.notetype = ok ? .ok : .missing }
        }
    }

    /// Makes sure Anki has Adit's note type and these decks, creating what is
    /// missing (the note type ships inside the app). False if Anki is closed.
    /// Called from setup and before every card, so nobody has to make decks by hand.
    @discardableResult
    static func ensureAnki(decks: Set<String>) -> Bool {
        guard let models = anki("modelNames") as? [String] else { return false }
        let model = (Settings.readConfig()["anki"] as? [String: Any])?["model"] as? String ?? "Adit"
        if !models.contains(model), let params = notetypeParams(name: model) {
            _ = anki("createModel", params)
        } else if models.contains(model) {
            updateNotetype(model)
        }
        let existing = Set(anki("deckNames") as? [String] ?? [])
        for deck in decks.subtracting(existing) where !deck.isEmpty {
            _ = anki("createDeck", ["deck": deck])
        }
        return true
    }

    /// Set back when the app language changes, so the card labels follow.
    static var notetypeChecked = false

    /// Brings an Adit note type made by an older version up to the bundled
    /// one (templates and CSS), once per launch. Only note types whose
    /// templates are Adit's own ("mc mc-" cards) are touched. Version 2:
    /// sentence audio plays only when tapped, so old notes' [sound:] tags in
    /// SentenceAudio become <audio> elements. Version 3: the source is a
    /// small "Source" that opens when tapped. Version 4: the labels on the
    /// cards are in the app language (the marker names it).
    static func updateNotetype(_ model: String) {
        guard !notetypeChecked else { return }
        guard let current = anki("modelTemplates", ["modelName": model]) as? [String: [String: String]],
              let params = notetypeParams(name: model) else { return }
        notetypeChecked = true
        let text = current.values.flatMap { $0.values }.joined()
        guard text.contains("class=\"mc mc-"), !text.contains(notetypeMarker) else { return }
        let fields = Set(anki("modelFieldNames", ["modelName": model]) as? [String] ?? [])
        let cards = params["cardTemplates"] as? [[String: String]] ?? []
        // Only templates the note type already has; adding new ones would need createTemplate.
        var templates: [String: [String: String]] = [:]
        for card in cards {
            guard let name = card["Name"], current[name] != nil else { continue }
            templates[name] = ["Front": card["Front"] ?? "", "Back": card["Back"] ?? ""]
        }
        guard !templates.isEmpty,
              anki("updateModelTemplates", ["model": ["name": model, "templates": templates]]) != nil else {
            log("note type \(model): could not update the templates")
            return
        }
        if let css = params["css"] as? String {
            _ = anki("updateModelStyling", ["model": ["name": model, "css": css]])
        }
        log("note type \(model): updated to version \(notetypeVersion)")
        if fields.contains("SentenceAudio") { clickOnlySentenceAudio(model) }
    }

    /// Old notes: SentenceAudio "[sound:x.m4a]" -> <audio src="x.m4a">, which
    /// Anki does not play by itself (the card shows a play button instead).
    private static func clickOnlySentenceAudio(_ model: String) {
        let query = "\"note:\(model)\" \"SentenceAudio:*[sound:*\""
        guard let ids = anki("findNotes", ["query": query]) as? [Int], !ids.isEmpty,
              let notes = anki("notesInfo", ["notes": ids]) as? [[String: Any]] else { return }
        let sound = try! NSRegularExpression(pattern: #"\[sound:([^\]]+)\]"#)
        var changed = 0
        for note in notes {
            guard let id = note["noteId"] as? Int,
                  let field = (note["fields"] as? [String: Any])?["SentenceAudio"] as? [String: Any],
                  let value = field["value"] as? String else { continue }
            var result = value
            for match in sound.matches(in: value, range: NSRange(value.startIndex..., in: value)).reversed() {
                guard let whole = Range(match.range, in: value), let name = Range(match.range(at: 1), in: value) else { continue }
                let file = value[name].replacingOccurrences(of: "&", with: "&amp;")
                    .replacingOccurrences(of: "\"", with: "&quot;").replacingOccurrences(of: "<", with: "&lt;")
                result.replaceSubrange(whole, with: "<audio src=\"\(file)\" controls preload=\"none\"></audio>")
            }
            if result != value,
               anki("updateNoteFields", ["note": ["id": id, "fields": ["SentenceAudio": result]]]) != nil {
                changed += 1
            }
        }
        log("note type \(model): sentence audio of \(changed) notes now plays only when tapped")
    }

    /// The bundled note type's version (notetype/spec.json), marked in each
    /// template so an older one in Anki can be recognised.
    static var notetypeVersion: Int {
        guard let data = try? Data(contentsOf: Adit.notetype.appendingPathComponent("spec.json")),
              let spec = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return 1 }
        return spec["version"] as? Int ?? 1
    }
    /// The version and the app language the labels were written in: a new
    /// app language updates the note type too.
    static var notetypeMarker: String { "<!-- adit-notetype \(notetypeVersion) \(Settings.shared.appLanguage) -->" }

    /// The words on the cards themselves, in the app language: templates
    /// carry them as [[Dictionary]] and so on.
    static var notetypeLabels: [String: String] {
        ["Dictionary": T("Sözlük", "Dictionary"), "Source": T("Kaynak", "Source"),
         "Translation": T("Çeviri", "Translation"), "Listen": T("Dinle", "Listen"),
         "Which word?": T("Hangi kelime?", "Which word?"), "Play": T("Oynat", "Play")]
    }

    private static func labelled(_ text: String) -> String {
        notetypeLabels.reduce(text) { $0.replacingOccurrences(of: "[[\($1.key)]]", with: $1.value) }
    }

    /// createModel parameters from the bundled notetype/ folder.
    static func notetypeParams(name: String) -> [String: Any]? {
        func read(_ file: String) -> String? {
            (try? String(contentsOf: Adit.notetype.appendingPathComponent(file), encoding: .utf8)).map(labelled)
        }
        guard let specText = read("spec.json"),
              let spec = try? JSONSerialization.jsonObject(with: Data(specText.utf8)) as? [String: Any],
              let fields = spec["fields"] as? [[String: Any]],
              let templates = spec["templates"] as? [[String: Any]],
              let css = read(spec["css"] as? String ?? "style.css"),
              let mark = read("mark.js") else { return nil }
        let cards: [[String: String]] = templates.compactMap { t in
            guard let n = t["name"] as? String, let f = t["front"] as? String, let b = t["back"] as? String,
                  let front = read(f), let back = read(b) else { return nil }
            return ["Name": n,
                    "Front": front.replacingOccurrences(of: "/*MARK_JS*/", with: mark),
                    "Back": notetypeMarker + "\n" + back.replacingOccurrences(of: "/*MARK_JS*/", with: mark)]
        }
        return ["modelName": name, "inOrderFields": fields.compactMap { $0["name"] as? String },
                "css": css, "isCloze": false, "cardTemplates": cards]
    }

    // MARK: helpers

    /// AnkiConnect call; nil if Anki is not reachable or the call failed.
    static func anki(_ action: String, _ params: [String: Any] = [:]) -> Any? {
        var request = URLRequest(url: URL(string: "http://127.0.0.1:8765")!)
        request.httpMethod = "POST"
        request.timeoutInterval = 4
        request.httpBody = try? JSONSerialization.data(withJSONObject: ["action": action, "version": 6, "params": params])
        let done = DispatchSemaphore(value: 0)
        var result: Any?
        URLSession.shared.dataTask(with: request) { data, _, _ in
            if let data, let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               json["error"] is NSNull || json["error"] == nil {
                result = json["result"] ?? NSNull()
            }
            done.signal()
        }.resume()
        _ = done.wait(timeout: .now() + 5)
        return result
    }

    @discardableResult
    static func run(_ tool: String, _ arguments: [String]) -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = arguments
        let out = Pipe()
        process.standardOutput = out
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return "" }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return String(decoding: data, as: UTF8.self)
    }
}

// MARK: - Window

struct SetupView: View {
    @ObservedObject var model: SetupModel
    @ObservedObject var settings = Settings.shared
    @ObservedObject var wiktionary = Wiktionary.shared
    let close: () -> Void

    private let timer = Timer.publish(every: 3, on: .main, in: .common).autoconnect()

    var body: some View {
        VStack(spacing: 0) {
            header
            ScrollView {
                VStack(spacing: 14) { page }
                    .padding(.horizontal, 44)
                    .padding(.top, model.step == SetupModel.Page.intro ? 12 : 26)
                    .padding(.bottom, model.step == SetupModel.Page.intro ? 12 : 20)
                    .frame(maxWidth: .infinity)
            }
            .scrollBounceBehavior(.basedOnSize)
            Divider()
            footer
        }
        .frame(width: 560, height: 600)
        .onReceive(timer) { _ in
            switch model.step {
            case SetupModel.Page.anki: model.checkAnki()
            case SetupModel.Page.permissions: model.checkPermissions()
            case SetupModel.Page.dictionaries: model.checkAll()
            default: break
            }
        }
    }

    // MARK: frame

    private var header: some View {
        VStack(spacing: 14) {
            HStack {
                HStack(spacing: 7) {
                    AditMark()
                    Text("Adit").font(.system(size: 15, weight: .semibold))
                }
                Spacer()
                Text(T("Adım", "Step") + " \(model.step + 1) / \(SetupModel.steps.count)").font(.caption).foregroundStyle(.secondary)
            }
            HStack(spacing: 6) {
                ForEach(Array(SetupModel.steps.enumerated()), id: \.offset) { index, name in
                    VStack(alignment: .leading, spacing: 6) {
                        Capsule().fill(index <= model.step ? Brand.amber : Color.primary.opacity(0.14)).frame(height: 4)
                        Text(name)
                            .font(.system(size: 11, weight: index == model.step ? .semibold : .regular))
                            .foregroundStyle(index == model.step ? .primary : .secondary)
                            .lineLimit(1).minimumScaleFactor(0.75)
                    }
                    .frame(maxWidth: .infinity)
                }
            }
        }
        .padding(.horizontal, 18)
        .padding(.top, 30)
    }

    private var footer: some View {
        HStack(spacing: 8) {
            if model.step > 0 {
                Button(T("Geri", "Back")) { model.step -= 1 }.buttonStyle(.borderless).foregroundStyle(.secondary)
            }
            if showsWhyAnki {
                Button(T("Zaten kurulu", "Already installed")) { model.ankiWhySkipped = true; model.checkAll() }
                    .buttonStyle(.borderless).foregroundStyle(.secondary)
            } else if [SetupModel.Page.anki, SetupModel.Page.dictionaries].contains(model.step) {
                Button(T("Yeniden kontrol et", "Check again")) { model.checkAgain() }
                    .buttonStyle(.borderless).foregroundStyle(.secondary)
                    .keyboardShortcut("r")
            }
            Spacer()
            if model.step == SetupModel.Page.permissions {
                Button(T("Atla", "Skip")) { model.step = SetupModel.Page.dictionaries }.buttonStyle(.borderless).foregroundStyle(.secondary)
            }
            if showsWhyAnki {
                Button(T("Anki’yi indir", "Download Anki")) { model.openAnki(copyCode: false) }
                    .buttonStyle(.borderedProminent).tint(Brand.amber)
                    .controlSize(.large)
                    .foregroundStyle(Color(nsColor: Brand.ink))
                    .keyboardShortcut(.defaultAction)
            } else {
                Button(model.step == SetupModel.Page.done ? T("Bitir", "Finish") : T("Devam", "Continue")) { next() }
                    .buttonStyle(.borderedProminent).tint(Brand.amber)
                    .controlSize(.large)
                    .foregroundStyle(Color(nsColor: Brand.ink))
                    .keyboardShortcut(.defaultAction)
                    .disabled(!canContinue)
            }
        }
        .padding(.horizontal, 18).padding(.vertical, 12)
    }

    /// Anki step, Anki not on this Mac: first say why Adit needs it.
    private var showsWhyAnki: Bool {
        model.step == SetupModel.Page.anki && !model.ankiInstalled && model.ankiConnect != .checking && !model.ankiWhySkipped
    }

    private var canContinue: Bool {
        switch model.step {
        case SetupModel.Page.languages: return !model.chosen.isEmpty
        case SetupModel.Page.anki: return model.notetype == .ok
        case SetupModel.Page.permissions: return model.screen && model.accessibility
        default: return true
        }
    }

    private func next() {
        switch model.step {
        case SetupModel.Page.welcome: UserDefaults.standard.set(settings.appLanguage, forKey: UILanguage.key)
        case SetupModel.Page.languages: model.applyLanguages()
        case SetupModel.Page.done: SetupWindow.completed = true; close(); TourWindow.shared.show(); return
        default: break
        }
        model.step += 1
    }

    @ViewBuilder
    private var page: some View {
        switch model.step {
        case SetupModel.Page.welcome: welcomePage
        case SetupModel.Page.intro: IntroPage()
        case SetupModel.Page.languages: languagePage
        case SetupModel.Page.anki: ankiPage
        case SetupModel.Page.permissions: permissionPage
        case SetupModel.Page.dictionaries: dictionaryPage
        default: donePage
        }
    }

    private func intro(_ icon: String, _ title: String, _ text: String) -> some View {
        VStack(spacing: 14) {
            RoundedRectangle(cornerRadius: 16).fill(Brand.tint).frame(width: 64, height: 64)
                .overlay(Image(systemName: icon).font(.system(size: 28, weight: .regular)).foregroundStyle(Brand.amberText))
            Text(title).font(.system(size: 24, weight: .semibold)).multilineTextAlignment(.center)
            Text(text).font(.system(size: 14)).foregroundStyle(.secondary)
                .multilineTextAlignment(.center).frame(maxWidth: 410)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: 0 · Uygulama dili

    private var welcomePage: some View {
        VStack(spacing: 14) {
            RoundedRectangle(cornerRadius: 16).fill(Brand.tint).frame(width: 64, height: 64)
                .overlay(AditMark(size: 36))
            Text(T("Adit’e hoş geldin", "Welcome to Adit")).font(.system(size: 24, weight: .semibold))
            Text(T("Uygulama dilini seç", "Choose the app language"))
                .font(.system(size: 14)).foregroundStyle(.secondary)
            VStack(spacing: 8) {
                ForEach(UILanguage.all, id: \.0) { code, name in
                    Button { settings.appLanguage = code } label: {
                        HStack {
                            Text(name).font(.system(size: 14, weight: .semibold))
                            Spacer()
                            radio(settings.appLanguage == code)
                        }
                        .padding(.horizontal, 14).frame(height: 40)
                        .background(RoundedRectangle(cornerRadius: 10)
                            .fill(settings.appLanguage == code ? Brand.tint : Color(nsColor: .controlBackgroundColor)))
                        .overlay(RoundedRectangle(cornerRadius: 10)
                            .strokeBorder(settings.appLanguage == code ? Brand.amber : Color.primary.opacity(0.1)))
                        .contentShape(RoundedRectangle(cornerRadius: 10))
                    }
                    .buttonStyle(.plain)
                }
            }
            .frame(maxWidth: 360)
            .padding(.top, 6)
            Text(T("Kurulum ve Adit bu dilde olur. Sonradan Ayarlar → Genel’den değiştirebilirsin.",
                   "Setup and Adit will use this language. You can change it later in Settings → General."))
                .font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func radio(_ selected: Bool) -> some View {
        ZStack {
            if selected {
                Circle().fill(Brand.amber)
                Image(systemName: "checkmark").font(.system(size: 9, weight: .heavy)).foregroundStyle(Color(nsColor: Brand.ink))
            } else {
                Circle().strokeBorder(Color.primary.opacity(0.25), lineWidth: 1.5)
            }
        }
        .frame(width: 18, height: 18)
    }

    // MARK: 2 · Dil

    private var languagePage: some View {
        VStack(spacing: 14) {
            intro("globe", T("Hangi dili öğreniyorsun?", "Which language are you learning?"),
                  T("İstediğin kadar dil seçebilirsin. Sonradan Ayarlar’dan değiştirebilirsin.", "Pick as many as you like. You can change them later in Settings."))
            if model.sources.isEmpty {
                ProgressView().controlSize(.small).padding()
            }
            if !model.chosen.isEmpty {
                GroupBox {
                    VStack(spacing: 0) {
                        ForEach(Array(model.chosen.keys).sorted { Languages.name($0) < Languages.name($1) }, id: \.self) { source in
                            if source != model.chosen.keys.sorted(by: { Languages.name($0) < Languages.name($1) }).first { Divider() }
                            meaningRow(source)
                        }
                    }
                }
            }
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 3), spacing: 8) {
                ForEach(model.sources, id: \.self) { code in languageChip(code) }
            }
        }
    }

    /// "Italian → meanings in [English ▾]", one per chosen language.
    private func meaningRow(_ source: String) -> some View {
        let target = model.chosen[source] ?? "en"
        let missing = model.pair(source, target).map { Languages.missingDictionaries($0, installed: model.installed) } ?? []
        return HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(Languages.name(source)).fontWeight(.semibold)
                if !missing.isEmpty {
                    Text(T("Apple sözlüğü sonraki adımlarda açılacak", "The Apple dictionary is turned on in a later step"))
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer()
            Text(T("Anlamlar:", "Meanings:")).foregroundStyle(.secondary)
            Picker("", selection: Binding(get: { target }, set: { model.chosen[source] = $0 })) {
                ForEach(model.targets(for: source), id: \.self) { code in
                    Text(code == source ? Languages.name(code) + " " + T("(tek dilli)", "(monolingual)") : Languages.name(code)).tag(code)
                }
            }
            .labelsHidden().fixedSize()
        }
        .frame(minHeight: 36).padding(.horizontal, 6)
    }

    private func languageChip(_ code: String) -> some View {
        let selected = model.chosen[code] != nil
        let native = Locale(identifier: code).localizedString(forLanguageCode: code)?
            .capitalized(with: Locale(identifier: code)) ?? code
        return Button { model.toggle(code) } label: {
            HStack {
                VStack(alignment: .leading, spacing: 1) {
                    Text(Languages.name(code)).font(.system(size: 13, weight: .semibold))
                    Text(native).font(.system(size: 11)).foregroundStyle(.secondary)
                }
                Spacer(minLength: 4)
                ZStack {
                    if selected {
                        Circle().fill(Brand.amber)
                        Image(systemName: "checkmark").font(.system(size: 9, weight: .heavy)).foregroundStyle(Color(nsColor: Brand.ink))
                    } else {
                        Circle().strokeBorder(Color.primary.opacity(0.25), lineWidth: 1.5)
                    }
                }
                .frame(width: 18, height: 18)
            }
            .padding(.horizontal, 12).frame(minHeight: 52)
            .background(RoundedRectangle(cornerRadius: 10).fill(selected ? Brand.tint : Color(nsColor: .controlBackgroundColor)))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(selected ? Brand.amber : Color.primary.opacity(0.1)))
            .contentShape(RoundedRectangle(cornerRadius: 10))
        }
        .buttonStyle(.plain)
    }

    // MARK: 3 · Anki

    @ViewBuilder
    private var ankiPage: some View {
        if showsWhyAnki { whyAnkiPage } else { ankiSteps }
    }

    /// Design: "Kurulum 3 · Neden Anki". Adit finds → card → Anki asks, and three reasons.
    private var whyAnkiPage: some View {
        VStack(spacing: 12) {
            HStack(spacing: 10) {
                flowNode(T("Adit bulur", "Adit finds"), tinted: true) { AditMark(size: 28) }
                flowArrow
                flowNode(T("Kart olur", "Becomes a card")) { Image(systemName: "text.rectangle") }
                flowArrow
                flowNode(T("Anki sorar", "Anki asks")) { Image(systemName: "rectangle.on.rectangle") }
            }
            Text(T("Öğrendiğin kelimeler Anki’de kalır", "The words you learn stay in Anki"))
                .font(.system(size: 24, weight: .semibold)).multilineTextAlignment(.center)
            Text(T("Adit kelimeyi bulup kart yapar. Kartları saklayan ve sana tekrar ettiren Anki’dir; bu yüzden ikisi birlikte çalışır.",
                   "Adit finds the word and makes a card. Anki keeps your cards and has you review them, so the two work together."))
                .font(.system(size: 14)).foregroundStyle(.secondary)
                .multilineTextAlignment(.center).frame(maxWidth: 410)
                .fixedSize(horizontal: false, vertical: true)
            GroupBox {
                VStack(alignment: .leading, spacing: 0) {
                    reason("clock", T("Unutmadan hemen önce sorar", "It asks just before you forget"),
                           T("Bildiğin kartın arası uzar, zorlandığın kart daha sık gelir.",
                             "Cards you know come back later; the hard ones come back sooner.")) {
                        HStack(spacing: 4) {
                            ForEach([T("1 gün", "1 day"), T("4 gün", "4 days"), T("2 hafta", "2 weeks"), T("2 ay", "2 months")], id: \.self) {
                                Text($0).font(.system(size: 10.5, weight: .semibold)).monospacedDigit()
                                    .foregroundStyle(.secondary)
                                    .padding(.horizontal, 6).padding(.vertical, 1)
                                    .background(Capsule().fill(Color.primary.opacity(0.08)))
                            }
                        }
                        .padding(.top, 3)
                    }
                    Divider()
                    reason("iphone", T("Telefonda da tekrar edersin", "Review on your phone too"),
                           T("Ücretsiz AnkiWeb hesabıyla kartların telefonuna da gelir.",
                             "With a free AnkiWeb account your cards reach your phone as well.")) { EmptyView() }
                    Divider()
                    reason("gift", T("Ücretsiz ve açık kaynak", "Free and open source"),
                           T("Anki’yi bir kez kurman yeterli; gerisini Adit hazırlar.",
                             "Install Anki once; Adit prepares the rest.")) { EmptyView() }
                }
            }
        }
    }

    private func flowNode<Icon: View>(_ title: String, tinted: Bool = false, @ViewBuilder icon: () -> Icon) -> some View {
        VStack(spacing: 6) {
            RoundedRectangle(cornerRadius: 13)
                .fill(tinted ? AnyShapeStyle(Brand.tint) : AnyShapeStyle(Color(nsColor: .controlBackgroundColor)))
                .overlay(RoundedRectangle(cornerRadius: 13).strokeBorder(Color.primary.opacity(tinted ? 0 : 0.1), lineWidth: 0.5))
                .frame(width: 52, height: 52)
                .overlay(icon().font(.system(size: 22)).foregroundStyle(Brand.amberText))
            Text(title).font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary).lineLimit(1)
        }
        .frame(width: 92)
    }

    private var flowArrow: some View {
        Image(systemName: "arrow.right").font(.system(size: 13, weight: .medium))
            .foregroundStyle(.tertiary).padding(.bottom, 18)
    }

    private func reason<Extra: View>(_ icon: String, _ title: String, _ text: String,
                                     @ViewBuilder extra: () -> Extra) -> some View {
        HStack(alignment: .top, spacing: 12) {
            RoundedRectangle(cornerRadius: 8).fill(Brand.tint).frame(width: 28, height: 28)
                .overlay(Image(systemName: icon).font(.system(size: 14, weight: .medium)).foregroundStyle(Brand.amberText))
            VStack(alignment: .leading, spacing: 2) {
                Text(title).fontWeight(.semibold)
                Text(text).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                extra()
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 6).padding(.vertical, 8)
    }

    private var ankiSteps: some View {
        VStack(spacing: 14) {
            intro("rectangle.on.rectangle", T("Anki’yi bağlayalım", "Let’s connect Anki"),
                  T("Adit kartları Anki’ye kendisi ekler. Gereken eklentiyi ve kart tipini de Adit kurar.",
                    "Adit adds the cards to Anki itself, and sets up the add-on and card type it needs."))
            GroupBox {
                VStack(spacing: 0) {
                    checkRow("Anki", done: model.ankiInstalled, current: !model.ankiInstalled) {
                        if model.ankiInstalled { StatusPill(text: T("Kurulu", "Installed")) }
                        else { Button(T("Anki’yi indir", "Download Anki")) { model.openAnki(copyCode: false) } }
                    }
                    Divider()
                    checkRow(T("Anki’yi ayarla", "Set up Anki"), done: model.ankiConnect == .ok,
                             current: model.ankiInstalled && model.ankiConnect != .ok) {
                        if model.ankiConnect == .ok { StatusPill(text: T("Bağlı", "Connected")) }
                        else if !model.ankiInstalled { EmptyView() }
                        else if model.installingAddon || model.restartingAnki {
                            HStack(spacing: 6) {
                                ProgressView().controlSize(.small)
                                Text(model.installingAddon ? T("Kuruluyor…", "Installing…") : T("Anki yeniden başlatılıyor…", "Restarting Anki…"))
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        else if model.addonInstalled {
                            let running = !NSRunningApplication.runningApplications(withBundleIdentifier: AnkiAddon.ankiID).isEmpty
                            Button(running ? T("Anki’yi yeniden başlat", "Restart Anki") : T("Anki’yi aç", "Open Anki")) { model.installAddon() }
                        }
                        else { Button(T("Ayarla", "Set up")) { model.installAddon() } }
                    }
                    Divider()
                    checkRow(T("Not tipi ve desteler", "Note type and decks"), done: model.notetype == .ok,
                             current: model.ankiConnect == .ok && model.notetype != .ok) {
                        switch (model.ankiConnect, model.notetype) {
                        case (.ok, .ok): StatusPill(text: T("Hazır", "Ready"))
                        case (.ok, .working): ProgressView().controlSize(.small)
                        case (.ok, _): Button(T("Oluştur", "Create")) { model.createNotetype() }
                        default: Text(T("Anki ayarlanınca", "Once Anki is set up")).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .opacity(model.ankiConnect == .ok ? 1 : 0.55)
                }
            }
            if model.ankiConnect == .ok && !settings.pairs.isEmpty { deckChoice }
            if model.ankiInstalled && !model.addonInstalled && model.addonFailed {
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(T("Eklenti kendiliğinden kurulamadı.", "The add-on could not be installed by itself."))
                            .foregroundStyle(Brand.amberText)
                        Text(LocalizedStringKey(T("Anki’de **Araçlar ▸ Eklentiler ▸ Eklenti Al** yolunu aç,", "In Anki, open **Tools ▸ Add-ons ▸ Get Add-ons**,")))
                        Text(T("şu kodu yapıştır ve Anki’yi yeniden başlat.", "paste this code and restart Anki."))
                    }
                    .font(.callout).foregroundStyle(.secondary)
                    Spacer()
                    HStack(spacing: 8) {
                        Text(SetupModel.addonCode).font(.system(size: 15, weight: .semibold, design: .monospaced)).kerning(1)
                            .textSelection(.enabled)
                        Button { model.copyCode() } label: { Image(systemName: "doc.on.doc") }
                            .buttonStyle(.borderless).help(T("Kodu kopyala", "Copy code"))
                    }
                    .padding(.horizontal, 10).padding(.vertical, 6)
                    .background(RoundedRectangle(cornerRadius: 8).fill(Color(nsColor: .controlBackgroundColor)))
                }
            } else if model.ankiConnect != .ok && model.addonInstalled && model.ankiInstalled {
                Text(T("Eklenti, Anki yeniden açılınca çalışır. Anki açık kalmalı.", "The add-on starts when Anki reopens. Keep Anki open."))
                    .font(.callout).foregroundStyle(.secondary)
            }
        }
    }

    /// Recommended: Adit's own deck per language. Or the user's own decks.
    private var deckChoice: some View {
        let own = settings.pairs.contains { $0.deck != Languages.defaultDeck($0.source) }
        let example = settings.pairs.first.map { Languages.defaultDeck($0.source) } ?? "Adit"
        let choice = Binding<Bool>(get: { own }, set: { $0 ? model.useOwnDecks() : model.useRecommendedDecks() })
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(T("Kartların destesi", "Cards go to")).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                Spacer()
                Picker("", selection: choice) {
                    Text(T("Adit destesi (önerilen)", "Adit deck (recommended)")).tag(false)
                    Text(T("Kendi destem", "My own deck")).tag(true)
                }
                .pickerStyle(.segmented).labelsHidden().fixedSize()
            }
            if own {
                ForEach(settings.pairs) { pair in
                    HStack {
                        Text(Languages.name(pair.source)).font(.callout).foregroundStyle(.secondary)
                        Spacer()
                        Menu(pair.deck) {
                            ForEach(Array(Set(model.ankiDecks + [pair.deck])).sorted(), id: \.self) { deck in
                                Button(deck) { model.setDeck(deck, for: pair.id) }
                            }
                        }
                        .fixedSize()
                    }
                }
            } else {
                Text(T("Adit her dil için ayrı bir deste kurar: ", "Adit sets up a deck for each language: ") + example)
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 4)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// A step row: dot (done / current / waiting), title, trailing control.
    private func checkRow<Trailing: View>(_ title: String, done: Bool, current: Bool,
                                         @ViewBuilder trailing: () -> Trailing) -> some View {
        HStack(spacing: 10) {
            ZStack {
                if done {
                    Circle().fill(Brand.ok)
                    Image(systemName: "checkmark").font(.system(size: 10, weight: .heavy)).foregroundStyle(.background)
                } else if current {
                    Circle().strokeBorder(Brand.amber, lineWidth: 2)
                } else {
                    Circle().strokeBorder(Color.primary.opacity(0.25), lineWidth: 1.5)
                }
            }
            .frame(width: 20, height: 20)
            Text(title).fontWeight(current ? .semibold : .regular)
            Spacer()
            trailing()
        }
        .frame(minHeight: 40)
        .padding(.horizontal, 6)
    }

    // MARK: 5 · Sözlükler

    private var dictionaryPage: some View {
        VStack(spacing: 14) {
            intro("book", T("Sözlükleri hazırlayalım", "Let’s get the dictionaries ready"),
                  T("macOS sözlükleri ve Wiktionary verisi çevrimdışı çalışır. Adit gerekenleri kendisi açar ve indirir.", "macOS dictionaries and Wiktionary data work offline. Adit turns on and downloads what’s needed by itself."))
            dictionaryBanner
            ForEach(settings.pairs) { pair in
                GroupBox {
                    VStack(spacing: 0) {
                        HStack { Text(pair.title).fontWeight(.semibold); Spacer() }
                            .frame(minHeight: 32).padding(.horizontal, 6)
                        if pair.apple {
                            ForEach([pair.dictionary, pair.fallback].compactMap { $0 }, id: \.self) { name in
                                Divider()
                                let ok = model.installed.contains(name)
                                let title = Languages.dictionaryName(name)
                                checkRow("Apple · \(title)", done: ok, current: !ok) {
                                    if ok { StatusPill(text: T("Hazır", "Ready")) }
                                    else if model.turnedOn.contains(name) || (model.dictionaryJob == .opening && !model.tickByHand.contains(name)) {
                                        HStack(spacing: 6) {
                                            ProgressView().controlSize(.small)
                                            Text(model.dictionaryJob == .opening ? T("Açılıyor…", "Turning on…") : T("İndiriliyor…", "Downloading…"))
                                                .font(.caption).foregroundStyle(.secondary)
                                        }
                                    } else { Button(T("Aç", "Turn on")) { model.turnOn(name) } }
                                }
                                if !ok && model.tickByHand.contains(name) {
                                    Text(T("Açılan Sözlük ayarlarında “{name}” kutusunu işaretle.",
                                           "In the Dictionary settings that opened, tick “{name}”.")
                                        .replacingOccurrences(of: "{name}", with: title))
                                        .font(.caption).foregroundStyle(.secondary)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .padding(.leading, 36).padding(.trailing, 6).padding(.bottom, 8)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                            }
                        }
                        if pair.wiktionary {
                            Divider()
                            wiktionaryRow(pair)
                        }
                    }
                }
            }
        }
        .onAppear {
            for pair in settings.pairs where pair.wiktionary { wiktionary.fetchSize(pair) }
            wiktionary.downloadMissing(settings.pairs)
            model.turnOnMissingOnce()
        }
    }

    /// What Adit is doing with the Apple dictionaries, in words.
    @ViewBuilder
    private var dictionaryBanner: some View {
        let byHand = !model.tickByHand.subtracting(model.installed).isEmpty
        let wiktionaryBusy = settings.pairs.contains { $0.wiktionary && wiktionary.isBusy($0) }
        switch model.dictionaryJob {
        case .idle:
            if wiktionaryBusy {
                banner(progress: true, T("Wiktionary verisi indiriliyor. Beklemeden devam edebilirsin.",
                                         "Wiktionary data is downloading. You can go on without waiting."))
            }
        case .opening:
            banner(progress: true, T("Apple sözlükleri ayarlanıyor. Sözlük uygulaması arkada açıldı; dokunmana gerek yok.",
                                     "Setting up the Apple dictionaries. Dictionary opened in the background; you don’t need to touch it."))
        case .downloading where byHand:
            banner(icon: "hand.point.up.left", T("Açılan Sözlük ayarlarında işaretli olmayan kutuyu işaretle. Gerisini Adit halleder.",
                                                 "In the Dictionary settings that opened, tick the box that isn’t ticked. Adit does the rest."))
        case .downloading:
            banner(progress: true, T("Apple sözlükleri ayarlanıyor: macOS indiriyor. Bitince Sözlük uygulamasını Adit kapatır; beklemeden devam edebilirsin.",
                                     "Setting up the Apple dictionaries: macOS is downloading them. When it’s done Adit closes Dictionary; you can go on without waiting."))
        case .done where wiktionaryBusy:
            banner(progress: true, T("Apple sözlükleri hazır. Wiktionary verisi hâlâ indiriliyor.",
                                     "The Apple dictionaries are ready. Wiktionary data is still downloading."))
        case .done:
            banner(icon: "checkmark.circle.fill", T("Sözlükler yüklendi. Sözlük uygulaması kapatıldı.",
                                                    "The dictionaries are installed. Dictionary was closed."))
        }
    }

    private func banner(progress: Bool = false, icon: String? = nil, _ text: String) -> some View {
        HStack(spacing: 10) {
            if progress { ProgressView().controlSize(.small) }
            if let icon { Image(systemName: icon).foregroundStyle(icon.hasPrefix("checkmark") ? Color.green : Brand.amberText) }
            Text(text).font(.callout).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12).padding(.vertical, 10)
        .background(RoundedRectangle(cornerRadius: 10).fill(Brand.tint))
    }

    private func wiktionaryRow(_ pair: LanguagePair) -> some View {
        let state = wiktionary.state(pair)
        let size = wiktionary.sizeText(pair).map { " · \($0)" } ?? ""
        return VStack(spacing: 4) {
            checkRow("Wiktionary verisi\(size)", done: state == .ready || state == .unavailable,
                     current: wiktionary.isBusy(pair) || state == .missing) {
                switch state {
                case .ready: StatusPill(text: T("Hazır", "Ready"))
                case .unavailable: StatusPill(text: T("Bu dil çiftinde yok", "Not available for this pair"), kind: .muted)
                case .queued: Text(T("Sırada", "Queued")).font(.caption).foregroundStyle(.secondary)
                case .downloading(let p): Text(T("İndiriliyor… %{n}", "Downloading… {n}%").replacingOccurrences(of: "{n}", with: "\(Int(p * 100))")).font(.caption).foregroundStyle(.secondary)
                case .preparing: Text(T("Hazırlanıyor…", "Preparing…")).font(.caption).foregroundStyle(.secondary)
                case .missing: Button(T("İndir", "Download")) { wiktionary.download(pair) }
                }
            }
            if case .downloading(let p) = state {
                ProgressView(value: p).progressViewStyle(.linear).tint(Brand.amber).padding(.horizontal, 6).padding(.bottom, 6)
            } else if state == .preparing {
                ProgressView().progressViewStyle(.linear).padding(.horizontal, 6).padding(.bottom, 6)
            }
        }
    }

    // MARK: 4 · İzinler

    private var permissionPage: some View {
        VStack(spacing: 14) {
            intro("hand.raised", T("İki izin", "Two permissions"),
                  T("macOS Sistem Ayarları’nı açar. İzni verdikten sonra buraya dönmen yeter.", "This opens macOS System Settings. Come back here once you’ve allowed it."))
            permissionCard(T("Ekran kaydı", "Screen Recording"), required: true, granted: model.screen,
                           text: T("Shift’e basınca imlecin altındaki kelimeyi ekrandan okur; sözlük bu izin olmadan çalışmaz. Kartın ekran görüntüsü ve cümle sesi de aynı izni kullanır; ikisi de isteğe bağlıdır, Ayarlar’dan açılıp kapatılır.", "Reads the word under the pointer from the screen when you press Shift; the dictionary can’t work without it. The card screenshot and sentence audio use the same permission; both are optional and can be turned on or off in Settings."),
                           action: { model.screenRequested = true; Permissions.requestScreen() })
            if model.screenRequested && !model.screen {
                HStack(spacing: 10) {
                    Text(T("İzni verince Adit kendini yeniden açar; macOS izni ancak o zaman uygular.",
                           "Once you allow it, Adit reopens by itself; macOS only applies the permission then."))
                        .font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    Button(T("Şimdi yeniden aç", "Reopen now")) { Adit.restart() }
                        .buttonStyle(.borderless).font(.caption)
                }
                .padding(.horizontal, 6)
            }
            permissionCard(T("Erişilebilirlik", "Accessibility"), required: true, granted: model.accessibility,
                           text: T("Shift’e basınca kelimeyi aramak için.", "To look up a word when you press Shift."),
                           action: Permissions.requestAccessibility)
        }
    }

    private func permissionCard(_ title: String, required: Bool, granted: Bool, text: String,
                                action: @escaping () -> Void) -> some View {
        GroupBox {
            HStack(spacing: 14) {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(title).fontWeight(.medium)
                        StatusPill(text: required ? T("Gerekli", "Required") : T("İsteğe bağlı", "Optional"), kind: required ? .warn : .muted)
                    }
                    Text(text).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
                if granted {
                    StatusPill(text: T("Verildi", "Granted"), icon: "checkmark")
                } else if required {
                    Button(T("İzin ver", "Allow"), action: action).buttonStyle(.borderedProminent).tint(Brand.amber)
                        .foregroundStyle(Color(nsColor: Brand.ink))
                } else {
                    Button(T("İzin ver", "Allow"), action: action)
                }
            }
            .padding(6)
        }
    }

    // MARK: 6 · Hazır

    private var donePage: some View {
        VStack(spacing: 14) {
            intro("checkmark.seal", T("Hazır — bir kelimenin üstünde Shift’e bas", "Ready — press Shift over a word"),
                  T("Sözlük penceresi imlecinin yanında açılır; “+” ile kelime Anki’ye kart olarak eklenir.", "The dictionary opens next to your pointer; “+” adds the word to Anki as a card."))
            HStack(spacing: 4) {
                keyCap("⇧ Shift")
            }
            FlowPills(items: summary)
            HStack(spacing: 4) {
                Text(T("Safari’de seçili kelimeyi eklemek için", "To add the word selected in Safari, press"))
                keyCap(settings.safariKey.label)
                Text(T(". Adit menü çubuğunda çalışır.", ". Adit lives in the menu bar."))
            }
            .font(.system(size: 13)).foregroundStyle(.secondary)
        }
        .onAppear { model.checkAll() }
    }

    private var summary: [(String, Bool)] {
        settings.pairs.map { ($0.title, true) }
            + [(model.ankiConnect == .ok ? T("Anki bağlı", "Anki connected") : T("Anki kapalı", "Anki is closed"), model.ankiConnect == .ok),
               (model.screen && model.accessibility ? T("İzinler tamam", "Permissions done") : T("İzinler eksik", "Permissions missing"), model.screen && model.accessibility)]
    }

    private func keyCap(_ key: String) -> some View {
        Text(key).font(.system(size: 12, weight: .semibold))
            .padding(.horizontal, 6).frame(minWidth: 22, minHeight: 22)
            .background(RoundedRectangle(cornerRadius: 5).fill(Color(nsColor: .controlBackgroundColor)))
            .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(Color.primary.opacity(0.2), lineWidth: 0.5))
    }
}

/// Status pills in rows that wrap.
private struct FlowPills: View {
    let items: [(String, Bool)]

    var body: some View {
        ViewThatFits {
            row(items)
            VStack(spacing: 6) {
                row(Array(items.prefix((items.count + 1) / 2)))
                row(Array(items.dropFirst((items.count + 1) / 2)))
            }
        }
    }

    private func row(_ items: [(String, Bool)]) -> some View {
        HStack(spacing: 6) {
            ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                StatusPill(text: item.0, kind: item.1 ? .ok : .warn, icon: item.1 ? "checkmark" : "exclamationmark.triangle")
            }
        }
    }
}

final class SetupWindow {
    static let shared = SetupWindow()
    let model = SetupModel()
    private var window: NSWindow?

    var isOpen: Bool { window?.isVisible == true || window?.isMiniaturized == true }

    func bringToFront() {
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    /// Setup was finished once ("Finish", or everything was already set up).
    /// Until then Adit offers no Settings: setup opens again where it was left.
    static var completed: Bool {
        get { UserDefaults.standard.bool(forKey: "setupCompleted") }
        set {
            UserDefaults.standard.set(newValue, forKey: "setupCompleted")
            NotificationCenter.default.post(name: completedChanged, object: nil)
        }
    }
    static let completedChanged = Notification.Name("AditSetupCompletedChanged")

    /// Back to the unfinished setup, at the step it was left on.
    func resume() {
        if isOpen { DockIcon.reopen(); NSApp.activate(ignoringOtherApps: true); window?.makeKeyAndOrderFront(nil) }
        else { show(step: min(model.step, SetupModel.steps.count - 1)) }
    }

    var waitingForScreenPermission: Bool { isOpen && model.screenRequested && !model.screen }

    func show(step: Int = 0) {
        if window == nil {
            let view = SetupView(model: model) { [weak self] in self?.window?.close() }
            let window = NSWindow(contentViewController: NSHostingController(rootView: view))
            window.title = T("Adit Kurulum", "Adit Setup")
            NotificationCenter.default.addObserver(forName: Settings.languageChanged, object: nil, queue: .main) { _ in
                window.title = T("Adit Kurulum", "Adit Setup")
            }
            window.styleMask = [.titled, .closable, .miniaturizable, .fullSizeContentView]
            window.titlebarAppearsTransparent = true
            window.titleVisibility = .hidden
            window.isMovableByWindowBackground = true
            window.isReleasedWhenClosed = false
            self.window = window
        }
        model.step = step
        model.checkAll()
        window?.centerWhenShown()
        if let window { DockIcon.show(window, hintOnClose: true) }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    /// At launch: an unfinished setup opens again where it was left. Otherwise
    /// check quietly and open only if something required is missing (a Mac
    /// set up before "completed" existed counts as finished once it is ready).
    func showIfNeeded() {
        // Cards added before "completed" existed (1.0.x): this Mac was set up.
        if !Self.completed, Self.addedCardsBefore { Self.completed = true }
        if !Self.completed && model.step > 0 { resume(); return }
        model.checkAll()
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
            if self.model.ready { if !Self.completed { Self.completed = true } }
            else if !Self.completed { self.resume() }
            // Set up before: Anki simply being closed is no reason to open setup.
            else if !self.model.readyExceptAnki || Self.ankiRunning { self.show() }
        }
    }

    private static var ankiRunning: Bool {
        !NSRunningApplication.runningApplications(withBundleIdentifier: AnkiAddon.ankiID).isEmpty
    }

    /// The log has an added card: Adit was in use here already.
    private static var addedCardsBefore: Bool {
        guard let log = try? String(contentsOf: Adit.runsLog, encoding: .utf8) else { return false }
        return log.contains("result=Added to ")
    }
}
