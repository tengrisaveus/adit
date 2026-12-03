import AppKit
import ApplicationServices
import Combine
import SwiftUI

/// What Adit needs on a new Mac, checked in the background. The setup
/// window walks through it one step at a time.
final class SetupModel: ObservableObject {
    enum Check: Equatable { case checking, ok, missing, working }

    static var steps: [String] { [T("Başla", "Welcome"), T("Dil", "Language"), "Python", "Anki", T("Sözlükler", "Dictionaries"), T("İzinler", "Permissions"), T("Hazır", "Ready")] }
    static let addonCode = "2055492159"

    @Published var step = 0
    @Published var python = Check.checking
    @Published var ankiInstalled = true
    @Published var addonInstalled = true
    @Published var ankiConnect = Check.checking
    @Published var notetype = Check.checking
    @Published var installed: Set<String> = []
    @Published var screen = CGPreflightScreenCaptureAccess()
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
        python == .ok && ankiConnect == .ok && notetype == .ok && screen && accessibility && !pairs.isEmpty && dictionariesOK
    }

    private func main(_ change: @escaping () -> Void) { DispatchQueue.main.async(execute: change) }

    // MARK: checks

    func checkAll(completion: (() -> Void)? = nil) {
        DispatchQueue.global(qos: .userInitiated).async {
            let python = Adit.runPython(["-c", "import sqlite3, json; print('ok')"]).output == "ok"
            let installed = Set(Languages.installedDictionaries())
            let options = Languages.options(installed: Array(installed))
            self.main {
                self.python = python ? .ok : .missing
                self.installed = installed
                self.options = options
                if self.chosen.isEmpty { self.loadLanguages() }
            }
            self.checkAnki()
            self.checkPermissions()
            if let completion { self.main(completion) }
        }
    }

    func checkPermissions() {
        main {
            self.screen = CGPreflightScreenCaptureAccess()
            self.accessibility = AXIsProcessTrusted()
        }
    }

    func checkAnki() {
        DispatchQueue.global(qos: .userInitiated).async {
            let running = Self.anki("version") != nil
            let installed = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "net.ankiweb.anki") != nil
            let addon = FileManager.default.fileExists(atPath: FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent("Library/Application Support/Anki2/addons21/\(Self.addonCode)").path)
            let notetype = running ? self.notetypeReady() : false
            self.main {
                self.ankiInstalled = installed || running
                self.addonInstalled = addon || running
                self.ankiConnect = running ? .ok : .missing
                if self.notetype != .working { self.notetype = running ? (notetype ? .ok : .missing) : .missing }
            }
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

    func installPython() { Self.run("/usr/bin/xcode-select", ["--install"]) }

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

    func copyCode() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(Self.addonCode, forType: .string)
    }

    func openDictionary() {
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Dictionary") {
            NSWorkspace.shared.openApplication(at: url, configuration: .init())
        }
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

    private static var notetypeChecked = false

    /// Brings an Adit note type made by an older version up to the bundled
    /// one (templates and CSS), once per launch. Only note types whose
    /// templates are Adit's own ("mc mc-" cards) are touched. Version 2:
    /// sentence audio plays only when tapped, so old notes' [sound:] tags in
    /// SentenceAudio become <audio> elements.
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
    static var notetypeMarker: String { "<!-- adit-notetype \(notetypeVersion) -->" }

    /// createModel parameters from the bundled notetype/ folder.
    static func notetypeParams(name: String) -> [String: Any]? {
        func read(_ file: String) -> String? {
            try? String(contentsOf: Adit.notetype.appendingPathComponent(file), encoding: .utf8)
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
                    .padding(.horizontal, 44).padding(.top, 26).padding(.bottom, 20)
                    .frame(maxWidth: .infinity)
            }
            .scrollBounceBehavior(.basedOnSize)
            Divider()
            footer
        }
        .frame(width: 560, height: 600)
        .onReceive(timer) { _ in
            switch model.step {
            case 3: model.checkAnki()
            case 4: model.checkAll()
            case 5: model.checkPermissions()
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
            if [2, 3, 4].contains(model.step) {
                Button(T("Yeniden kontrol et", "Check again")) { model.checkAll() }
                    .buttonStyle(.borderless).foregroundStyle(.secondary)
                    .keyboardShortcut("r")
            }
            Spacer()
            if model.step == 5 {
                Button(T("Atla", "Skip")) { model.step = 6 }.buttonStyle(.borderless).foregroundStyle(.secondary)
            }
            Button(model.step == 6 ? T("Bitir", "Finish") : T("Devam", "Continue")) { next() }
                .buttonStyle(.borderedProminent).tint(Brand.amber)
                .controlSize(.large)
                .foregroundStyle(Color(nsColor: Brand.ink))
                .keyboardShortcut(.defaultAction)
                .disabled(!canContinue)
        }
        .padding(.horizontal, 18).padding(.vertical, 12)
    }

    private var canContinue: Bool {
        switch model.step {
        case 1: return !model.chosen.isEmpty
        case 2: return model.python == .ok
        case 3: return model.notetype == .ok
        case 5: return model.screen && model.accessibility
        default: return true
        }
    }

    private func next() {
        switch model.step {
        case 0: UserDefaults.standard.set(settings.appLanguage, forKey: UILanguage.key)
        case 1: model.applyLanguages()
        case 6: close(); return
        default: break
        }
        model.step += 1
    }

    @ViewBuilder
    private var page: some View {
        switch model.step {
        case 0: welcomePage
        case 1: languagePage
        case 2: pythonPage
        case 3: ankiPage
        case 4: dictionaryPage
        case 5: permissionPage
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

    // MARK: 1 · Dil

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

    // MARK: 2 · Python

    private var pythonPage: some View {
        VStack(spacing: 14) {
            intro("terminal", T("Önce Python 3’ü kuralım", "First, let’s install Python 3"),
                  T("Adit’in sözlük araçları Python ile çalışır. macOS bunu Apple Komut Satırı Araçları ile kurar; birkaç dakika sürebilir.", "Adit’s dictionary tools run on Python. macOS installs it with Apple’s Command Line Tools; this can take a few minutes."))
            switch model.python {
            case .ok:
                StatusPill(text: T("Python 3 hazır", "Python 3 is ready"), kind: .ok, icon: "checkmark")
            case .missing:
                StatusPill(text: T("Python 3 bulunamadı", "Python 3 not found"), kind: .warn, icon: "exclamationmark.triangle")
                Button(T("Yükle", "Install")) { model.installPython() }
                    .buttonStyle(.borderedProminent).tint(Brand.amber).controlSize(.large)
                    .foregroundStyle(Color(nsColor: Brand.ink))
                Text(T("macOS bir onay penceresi gösterecek; “Yükle”yi seç.", "macOS will show a prompt; choose “Install”.")).font(.caption).foregroundStyle(.secondary)
            default:
                ProgressView().controlSize(.small)
            }
        }
    }

    // MARK: 3 · Anki

    private var ankiPage: some View {
        VStack(spacing: 14) {
            intro("rectangle.on.rectangle", T("Anki’yi bağlayalım", "Let’s connect Anki"),
                  T("Adit kartları Anki’ye AnkiConnect eklentisiyle ekler. Kart tipini ve her dil için bir desteyi Adit kendisi oluşturur; Anki’de bir şey hazırlaman gerekmez.",
                    "Adit adds cards to Anki with the AnkiConnect add-on. It creates its own card type and a deck for each language; you don’t need to set anything up in Anki."))
            GroupBox {
                VStack(spacing: 0) {
                    checkRow("Anki", done: model.ankiInstalled, current: !model.ankiInstalled) {
                        if model.ankiInstalled { StatusPill(text: T("Kurulu", "Installed")) }
                        else { Button(T("Anki’yi indir", "Download Anki")) { model.openAnki(copyCode: false) } }
                    }
                    Divider()
                    checkRow(T("AnkiConnect eklentisi", "AnkiConnect add-on"), done: model.ankiConnect == .ok,
                             current: model.ankiInstalled && model.ankiConnect != .ok) {
                        if model.ankiConnect == .ok { StatusPill(text: T("Bağlı", "Connected")) }
                        else if !model.ankiInstalled { EmptyView() }
                        else if model.addonInstalled { Button(T("Anki’yi aç", "Open Anki")) { model.openAnki(copyCode: false) } }
                        else { Button(T("Anki’yi aç (kodu kopyala)", "Open Anki (copy code)")) { model.openAnki(copyCode: true) } }
                    }
                    Divider()
                    checkRow(T("Not tipi ve desteler", "Note type and decks"), done: model.notetype == .ok,
                             current: model.ankiConnect == .ok && model.notetype != .ok) {
                        switch (model.ankiConnect, model.notetype) {
                        case (.ok, .ok): StatusPill(text: T("Hazır", "Ready"))
                        case (.ok, .working): ProgressView().controlSize(.small)
                        case (.ok, _): Button(T("Oluştur", "Create")) { model.createNotetype() }
                        default: Text(T("Eklentiden sonra", "After the add-on")).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .opacity(model.ankiConnect == .ok ? 1 : 0.55)
                }
            }
            if model.ankiInstalled && !model.addonInstalled {
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 3) {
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
                Text(T("Adit çalışırken Anki’nin açık olması gerekiyor.", "Anki needs to be open while Adit is running.")).font(.callout).foregroundStyle(.secondary)
            }
        }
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

    // MARK: 4 · Sözlükler

    private var dictionaryPage: some View {
        VStack(spacing: 14) {
            intro("book", T("Sözlükleri hazırlayalım", "Let’s get the dictionaries ready"),
                  T("macOS sözlükleri ve Wiktionary verisi çevrimdışı çalışır. İndirme arka planda sürer; beklemeden devam edebilirsin.", "macOS dictionaries and Wiktionary data work offline. Downloads continue in the background; you can go on without waiting."))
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
                                    else { Button(T("Sözlük’ü aç", "Open Dictionary")) { model.openDictionary() } }
                                }
                                if !ok {
                                    Text(T("Sözlük uygulamasında Sözlük ▸ Ayarlar’ı (⌘,) aç ve “{name}” kutusunu işaretle. macOS indirince burada ✓ olur.",
                                           "In the Dictionary app, open Dictionary ▸ Settings (⌘,) and tick “{name}”. Once macOS downloads it, it shows ✓ here.")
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
        }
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

    // MARK: 5 · İzinler

    private var permissionPage: some View {
        VStack(spacing: 14) {
            intro("hand.raised", T("Son olarak iki izin", "Finally, two permissions"),
                  T("macOS Sistem Ayarları’nı açar. İzni verdikten sonra buraya dönmen yeter.", "This opens macOS System Settings. Come back here once you’ve allowed it."))
            permissionCard(T("Ekran kaydı", "Screen Recording"), required: true, granted: model.screen,
                           text: T("Sözlük penceresi için imlecin altındaki kelimeyi okur ve karta ekran görüntüsü ekler.", "Reads the word under the pointer for the dictionary popup and adds a screenshot to the card."),
                           action: Permissions.requestScreen)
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

    func show() {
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
            window.center()
            self.window = window
        }
        model.step = 0
        model.checkAll()
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    /// Quietly check at launch; open the window only if something required is missing.
    func showIfNeeded() {
        model.checkAll()
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
            if !self.model.ready { self.show() }
        }
    }
}
