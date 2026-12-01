import Foundation

/// Adit's own interface language. Chosen on the first setup page and in
/// Settings → General; until then the Mac's language if Adit has it,
/// otherwise English.
enum UILanguage {
    static let key = "appLanguage"
    static let all = [("en", "English"), ("tr", "Türkçe"), ("it", "Italiano"), ("de", "Deutsch"), ("fr", "Français")]

    static var current: String {
        if let chosen = UserDefaults.standard.string(forKey: key) { return chosen }
        for preferred in Locale.preferredLanguages {
            let code = String(preferred.prefix(2))
            if all.contains(where: { $0.0 == code }) { return code }
        }
        return "en"
    }

    static var locale: Locale { Locale(identifier: current) }
}

/// The text in the interface language: T("Türkçe metin", "English text").
/// Italian, German and French come from Translations.swift (by the English
/// text); anything missing there falls back to English.
func T(_ turkish: String, _ english: String) -> String {
    switch UILanguage.current {
    case "tr": return turkish
    case "en": return english
    case let code:
        guard let row = translations[english] else { return english }
        switch code {
        case "it": return row.it
        case "de": return row.de
        case "fr": return row.fr
        default: return english
        }
    }
}
