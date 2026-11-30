import Carbon.HIToolbox
import Foundation

/// A global shortcut: virtual key code + Carbon modifier mask, and how to show it.
struct Hotkey: Codable, Equatable {
    var keyCode: Int
    var modifiers: Int
    var label: String

    static let lookup = Hotkey(keyCode: kVK_ANSI_D, modifiers: cmdKey | controlKey, label: "⌃⌘D")
    static let italian = Hotkey(keyCode: kVK_ANSI_I, modifiers: cmdKey | controlKey, label: "⌃⌘I")
    static let english = Hotkey(keyCode: kVK_ANSI_E, modifiers: cmdKey | controlKey, label: "⌃⌘E")
}

/// Everything the settings window changes. App settings live in
/// UserDefaults; the ones the Python side reads (sentence length,
/// notifications, decks) are written straight into safari-anki's config.json.
final class Settings: ObservableObject {
    static let shared = Settings()
    static var configPath: String { Adit.config.path }

    /// Called when a shortcut or the Shift setting changes, to re-register.
    var onHotkeysChanged: (() -> Void)?

    @Published var lookupKey: Hotkey { didSet { store(lookupKey, "lookupKey"); onHotkeysChanged?() } }
    @Published var italianKey: Hotkey { didSet { store(italianKey, "italianKey"); onHotkeysChanged?() } }
    @Published var englishKey: Hotkey { didSet { store(englishKey, "englishKey"); onHotkeysChanged?() } }
    @Published var shiftLookup: Bool { didSet { defaults.set(shiftLookup, forKey: "shiftLookup") } }
    /// "auto", "it" or "en"
    @Published var language: String { didSet { defaults.set(language, forKey: "language") } }
    @Published var pictureEnabled: Bool { didSet { defaults.set(pictureEnabled, forKey: "pictureEnabled") } }
    @Published var pictureWidth: Double { didSet { defaults.set(pictureWidth, forKey: "pictureWidth") } }
    @Published var pictureQuality: Double { didSet { defaults.set(pictureQuality, forKey: "pictureQuality") } }

    // config.json
    @Published var maxWords: Int { didSet { writeConfig() } }
    @Published var notify: Bool { didSet { writeConfig() } }
    @Published var italianDeck: String { didSet { writeConfig() } }
    @Published var englishDeck: String { didSet { writeConfig() } }

    private let defaults = UserDefaults.standard
    private var loading = true

    private init() {
        func hotkey(_ key: String, _ fallback: Hotkey) -> Hotkey {
            guard let data = UserDefaults.standard.data(forKey: key),
                  let value = try? JSONDecoder().decode(Hotkey.self, from: data) else { return fallback }
            return value
        }
        lookupKey = hotkey("lookupKey", .lookup)
        italianKey = hotkey("italianKey", .italian)
        englishKey = hotkey("englishKey", .english)
        shiftLookup = defaults.object(forKey: "shiftLookup") as? Bool ?? true
        language = defaults.string(forKey: "language") ?? "auto"
        pictureEnabled = defaults.object(forKey: "pictureEnabled") as? Bool ?? true
        pictureWidth = defaults.object(forKey: "pictureWidth") as? Double ?? 800
        pictureQuality = defaults.object(forKey: "pictureQuality") as? Double ?? 0.5

        let config = Self.readConfig()
        let profiles = config["profiles"] as? [String: [String: Any]] ?? [:]
        maxWords = config["max_words"] as? Int ?? 20
        notify = config["notify"] as? Bool ?? true
        italianDeck = profiles["it"]?["deck"] as? String ?? "ITA"
        englishDeck = profiles["en"]?["deck"] as? String ?? "EN"
        loading = false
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
        guard !config.isEmpty else { return }
        config["max_words"] = maxWords
        config["notify"] = notify
        var profiles = config["profiles"] as? [String: [String: Any]] ?? [:]
        profiles["it", default: [:]]["deck"] = italianDeck
        profiles["en", default: [:]]["deck"] = englishDeck
        config["profiles"] = profiles
        if let data = try? JSONSerialization.data(withJSONObject: config,
                                                  options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]) {
            try? (data + Data("\n".utf8)).write(to: URL(fileURLWithPath: Self.configPath))
        }
    }
}
