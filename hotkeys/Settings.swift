import Carbon.HIToolbox
import Foundation

/// A global shortcut: virtual key code + Carbon modifier mask, and how to show it.
struct Hotkey: Codable, Equatable {
    var keyCode: Int
    var modifiers: Int
    var label: String

    // The test build uses ⌃⌥ so it can run next to Adit.
    #if ADIT_TEST
    static let lookup = Hotkey(keyCode: kVK_ANSI_D, modifiers: optionKey | controlKey, label: "⌃⌥D")
    static let safari = Hotkey(keyCode: kVK_ANSI_I, modifiers: optionKey | controlKey, label: "⌃⌥I")
    #else
    static let lookup = Hotkey(keyCode: kVK_ANSI_D, modifiers: cmdKey | controlKey, label: "⌃⌘D")
    static let safari = Hotkey(keyCode: kVK_ANSI_I, modifiers: cmdKey | controlKey, label: "⌃⌘I")
    #endif
}

/// Everything the settings window changes. App settings live in
/// UserDefaults; the ones the Python side reads (language pairs, decks,
/// sentence length, notifications) are written into config.json.
final class Settings: ObservableObject {
    static let shared = Settings()
    static var configPath: String { Adit.config.path }

    /// Called when a shortcut changes, to re-register.
    var onHotkeysChanged: (() -> Void)?

    @Published var lookupKey: Hotkey { didSet { store(lookupKey, "lookupKey"); onHotkeysChanged?() } }
    @Published var safariKey: Hotkey { didSet { store(safariKey, "safariKey"); onHotkeysChanged?() } }
    /// Interface language ("tr" / "en"); see Localization.swift.
    @Published var appLanguage: String {
        didSet {
            defaults.set(appLanguage, forKey: UILanguage.key)
            NotificationCenter.default.post(name: Settings.languageChanged, object: nil)
        }
    }
    static let languageChanged = Notification.Name("AditLanguageChanged")
    @Published var shiftLookup: Bool { didSet { defaults.set(shiftLookup, forKey: "shiftLookup"); onHotkeysChanged?() } }
    /// "auto" (from the text's language) or a pair id.
    @Published var language: String { didSet { defaults.set(language, forKey: "language") } }
    @Published var pictureEnabled: Bool { didSet { defaults.set(pictureEnabled, forKey: "pictureEnabled") } }
    @Published var pictureWidth: Double { didSet { defaults.set(pictureWidth, forKey: "pictureWidth") } }
    @Published var pictureQuality: Double { didSet { defaults.set(pictureQuality, forKey: "pictureQuality") } }
    /// "auto": video or reading from the window under the pointer
    /// (VideoContext); "video" / "reading": always that.
    @Published var cardMode: String { didSet { defaults.set(cardMode, forKey: "cardMode") } }
    /// Bundle ids of the apps whose windows count as video.
    @Published var videoApps: [String] { didSet { defaults.set(videoApps, forKey: "videoApps") } }

    // config.json
    @Published var pairs: [LanguagePair] { didSet { writeConfig() } }
    @Published var maxWords: Int { didSet { writeConfig() } }
    @Published var notify: Bool { didSet { writeConfig() } }
    /// Read the word aloud with a macOS voice (WordAudio); Anki plays it when
    /// the back of the card opens.
    @Published var wordAudio: Bool { didSet { writeConfig() } }
    /// Keep the Mac's sound in memory and attach the spoken sentence to cards
    /// made from the screen (SystemAudio.swift).
    @Published var videoAudio: Bool {
        didSet {
            defaults.set(videoAudio, forKey: "videoAudio")
            if videoAudio { SystemAudio.shared.start() } else { SystemAudio.shared.stop() }
        }
    }

    private let defaults = UserDefaults.standard
    private var loading = true

    private init() {
        func hotkey(_ key: String, _ fallback: Hotkey) -> Hotkey {
            guard let data = UserDefaults.standard.data(forKey: key),
                  let value = try? JSONDecoder().decode(Hotkey.self, from: data) else { return fallback }
            return value
        }
        lookupKey = hotkey("lookupKey", .lookup)
        safariKey = hotkey("safariKey", hotkey("italianKey", .safari))
        appLanguage = UILanguage.current
        shiftLookup = defaults.object(forKey: "shiftLookup") as? Bool ?? true
        language = defaults.string(forKey: "language") ?? "auto"
        if let stored = defaults.object(forKey: "pictureEnabled") as? Bool {
            pictureEnabled = stored
        } else {
            // Off on a new Mac (turned on in Settings ▸ Card); a Mac set up
            // before this default changed keeps getting screenshots.
            let setUpBefore = defaults.object(forKey: UILanguage.key) != nil || defaults.bool(forKey: "setupCompleted")
            pictureEnabled = setUpBefore
            defaults.set(setUpBefore, forKey: "pictureEnabled")
        }
        pictureWidth = defaults.object(forKey: "pictureWidth") as? Double ?? 800
        pictureQuality = defaults.object(forKey: "pictureQuality") as? Double ?? 0.5
        cardMode = defaults.string(forKey: "cardMode") ?? "auto"
        videoApps = defaults.stringArray(forKey: "videoApps") ?? VideoContext.defaultVideoApps

        let config = Self.readConfig()
        let profiles = config["profiles"] as? [String: [String: Any]] ?? [:]
        pairs = profiles.keys.sorted().map { LanguagePair(id: $0, config: profiles[$0]!) }
        maxWords = config["max_words"] as? Int ?? 20
        notify = config["notify"] as? Bool ?? true
        let oldAudio = config["audio"] as? [String: Any] ?? [:]  // the 1.0 macOS-voice setting
        wordAudio = config["word_audio"] as? Bool ?? oldAudio["word"] as? Bool ?? false
        videoAudio = defaults.object(forKey: "videoAudio") as? Bool ?? false
        if language != "auto" && !pairs.contains(where: { $0.id == language }) { language = "auto" }
        loading = false
    }

    /// The pair for a piece of text: the fixed choice, or by its language.
    func pair(for text: String) -> LanguagePair? {
        if language != "auto", let fixed = pairs.first(where: { $0.id == language }) { return fixed }
        return Languages.pair(for: text, among: pairs)
    }

    func nextPair(after id: String) -> LanguagePair? {
        guard let index = pairs.firstIndex(where: { $0.id == id }), !pairs.isEmpty else { return pairs.first }
        return pairs[(index + 1) % pairs.count]
    }

    private func store(_ hotkey: Hotkey, _ key: String) {
        if let data = try? JSONEncoder().encode(hotkey) { defaults.set(data, forKey: key) }
    }

    static func readConfig() -> [String: Any] {
        guard let data = FileManager.default.contents(atPath: configPath),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [:] }
        return json
    }

    /// Changes only the keys this window owns; the rest of config.json stays.
    private func writeConfig() {
        guard !loading else { return }
        var config = Self.readConfig()
        if config.isEmpty { config = Adit.defaultConfig }
        config["max_words"] = maxWords
        config["notify"] = notify
        config["word_audio"] = wordAudio
        config.removeValue(forKey: "audio")  // the old macOS-voice setting
        config["profiles"] = Dictionary(uniqueKeysWithValues: pairs.map { ($0.id, $0.config) })
        if let data = try? JSONSerialization.data(withJSONObject: config,
                                                  options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]) {
            try? (data + Data("\n".utf8)).write(to: URL(fileURLWithPath: Self.configPath))
        }
    }
}
