import Foundation
import NaturalLanguage

/// A language pair: words in `source`, definitions in `target`, from Apple's
/// dictionary and/or Wiktionary. Stored in config.json under "profiles"
/// (key = id), where safari_anki.py reads it.
struct LanguagePair: Identifiable, Hashable {
    var id: String
    var source: String
    var target: String
    var deck: String
    var apple: Bool
    var wiktionary: Bool
    var dictionary: String?
    var appleFormat: String          // "bilingual" (Oxford X - English) or "monolingual"
    var filter: String?              // only entries of this side of a bilingual dictionary
    var filterGuessed = false
    var fallback: String?            // monolingual dictionary of the source language

    var title: String { "\(Languages.name(source)) → \(Languages.name(target))" }
    var short: String { "\(source.uppercased())→\(target.uppercased())" }

    init(id: String, source: String, target: String, deck: String, apple: Bool, wiktionary: Bool,
         dictionary: String?, appleFormat: String, filter: String?, filterGuessed: Bool = false, fallback: String? = nil) {
        self.id = id; self.source = source; self.target = target; self.deck = deck
        self.apple = apple; self.wiktionary = wiktionary; self.dictionary = dictionary
        self.appleFormat = appleFormat; self.filter = filter; self.filterGuessed = filterGuessed; self.fallback = fallback
    }

    /// From config.json; old profiles "it" / "en" are Italian→English and English→English.
    init(id: String, config p: [String: Any]) {
        let parts = id.split(separator: "-").map(String.init)
        let source = p["source"] as? String ?? parts.first ?? id
        let target = p["target"] as? String ?? (parts.count > 1 ? parts[1] : "en")
        let dictionary = p["dictionary"] as? String
        let format = p["apple_format"] as? String
            ?? (id == "en" ? "monolingual" : id == "it" ? "bilingual" : (source == target ? "monolingual" : "bilingual"))
        self.init(id: id, source: source, target: target, deck: p["deck"] as? String ?? "Adit",
                  apple: p["apple"] as? Bool ?? (dictionary != nil),
                  wiktionary: p["wiktionary"] as? Bool ?? true,
                  dictionary: dictionary, appleFormat: format,
                  filter: p["dictionary_filter"] as? String,
                  filterGuessed: p["filter_guessed"] as? Bool ?? false,
                  fallback: p["fallback_dictionary"] as? String)
    }

    var config: [String: Any] {
        var entry: [String: Any] = ["source": source, "target": target, "deck": deck,
                                    "apple": apple, "wiktionary": wiktionary, "apple_format": appleFormat]
        if let dictionary { entry["dictionary"] = dictionary }
        if let filter { entry["dictionary_filter"] = filter }
        if filterGuessed { entry["filter_guessed"] = true }
        if let fallback { entry["fallback_dictionary"] = fallback }
        return entry
    }

    /// Wiktionary index file name for this pair.
    var wiktionaryName: String { "kty-\(source)-\(target)" }
}

enum Languages {
    /// Not yet: no spaces between words, and other dictionary publishers.
    static let unsupported: Set<String> = ["ja", "zh", "ko", "th", "yue", "*"]

    /// Entry ids in Oxford bilingual dictionaries start with the language's letter.
    private static let knownPrefixes = ["it": "i", "en": "e", "tr": "t"]

    static func name(_ code: String) -> String {
        let locale = UILanguage.locale
        return locale.localizedString(forLanguageCode: code)?.capitalized(with: locale) ?? code
    }

    static func code(forEnglishName name: String) -> String? {
        let english = Locale(identifier: "en")
        for code in Locale.LanguageCode.isoLanguageCodes.map(\.identifier) where code.count == 2 {
            if english.localizedString(forLanguageCode: code)?.lowercased() == name.lowercased() { return code }
        }
        return nil
    }

    /// Short names and identifiers of the dictionaries switched on in Dictionary.app.
    static func installedDictionaries() -> [String] {
        let list = SetupModel.run(Adit.helper.path, ["--list"])
        return list.split(separator: "\n").flatMap { line -> [String] in
            let parts = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
            return parts.count >= 3 && !parts[2].isEmpty ? [parts[0], parts[2]] : Array(parts.prefix(1))
        }
    }

    /// One Apple dictionary macOS offers (switched on or not).
    struct CatalogEntry {
        let identifier: String
        let name: String
        let languages: [String]
        /// "Italian - English": the short name older configs store.
        let shortName: String?
    }

    /// Every dictionary macOS can download, from its asset catalog.
    static let catalog: [CatalogEntry] = {
        let path = "/System/Library/AssetsV2/com_apple_MobileAsset_DictionaryServices_dictionary3macOS/"
            + "com_apple_MobileAsset_DictionaryServices_dictionary3macOS.xml"
        guard let data = FileManager.default.contents(atPath: path),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let assets = plist["Assets"] as? [[String: Any]] else { return [] }
        var seen = Set<String>()
        return assets.compactMap { asset in
            guard let id = asset["DictionaryIdentifier"] as? String, seen.insert(id).inserted,
                  let languages = asset["IndexLanguages"] as? [String] else { return nil }
            let name = asset["DictionaryPackageDisplayName"] as? String ?? id
            let package = (asset["DictionaryPackageName"] as? String)?.replacingOccurrences(of: ".dictionary", with: "")
            return CatalogEntry(identifier: id, name: name,
                                languages: languages.map { String($0.prefix(while: { $0 != "_" && $0 != "-" })) },
                                shortName: package)
        }
    }()

    /// Display name of a dictionary (identifier or short name), as
    /// Dictionary ▸ Settings lists it.
    static func dictionaryName(_ dictionary: String) -> String {
        catalog.first { $0.identifier == dictionary || $0.shortName == dictionary }?.name ?? dictionary
    }

    /// Thesauri, idioms and the like: not word definitions.
    private static func isDefinitionDictionary(_ id: String) -> Bool {
        let skip = ["OAWT", "OTE", "thes", "idioms", "TTY", "AppleDictionary", "Wikipedia"]
        return !skip.contains { id.contains($0) }
    }

    /// Every pair Apple's dictionaries can serve, whether or not the
    /// dictionary is switched on yet (`Languages.isInstalled` tells).
    static func options(installed: [String] = installedDictionaries()) -> [LanguagePair] {
        let entries = catalog.isEmpty ? installedOnlyCatalog(installed) : catalog
        var monolingual: [String: String] = [:]
        // The American dictionary first for English.
        for entry in entries.sorted(by: { ($0.identifier.hasSuffix("NOAD") ? 0 : 1) < ($1.identifier.hasSuffix("NOAD") ? 0 : 1) })
        where entry.languages.count == 1 && isDefinitionDictionary(entry.identifier) {
            if monolingual[entry.languages[0]] == nil { monolingual[entry.languages[0]] = entry.identifier }
        }
        var pairs: [LanguagePair] = []
        for entry in entries where entry.languages.count == 2 && isDefinitionDictionary(entry.identifier) {
            let (a, b) = (entry.languages[0], entry.languages[1])
            for (source, target) in [(a, b), (b, a)] where !unsupported.contains(source) && !unsupported.contains(target) {
                let letter = knownPrefixes[source]
                    ?? String((Locale(identifier: "en").localizedString(forLanguageCode: source) ?? source).lowercased().prefix(1))
                pairs.append(LanguagePair(
                    id: "\(source)-\(target)", source: source, target: target, deck: defaultDeck(source),
                    apple: true, wiktionary: true, dictionary: entry.identifier, appleFormat: "bilingual",
                    filter: "id=\"\(letter)_", filterGuessed: knownPrefixes[source] == nil,
                    fallback: monolingual[source]))
            }
        }
        for (code, id) in monolingual where !unsupported.contains(code) {
            pairs.append(LanguagePair(id: "\(code)-\(code)", source: code, target: code, deck: defaultDeck(code),
                                      apple: true, wiktionary: true, dictionary: id,
                                      appleFormat: "monolingual", filter: nil))
        }
        var seen = Set<String>()
        return pairs.filter { seen.insert($0.id).inserted }.sorted { $0.title < $1.title }
    }

    /// Without the catalog file: only what is switched on, by English short name.
    private static func installedOnlyCatalog(_ installed: [String]) -> [CatalogEntry] {
        installed.compactMap { name in
            let codes = name.components(separatedBy: " - ").compactMap(code(forEnglishName:))
            return codes.isEmpty ? nil : CatalogEntry(identifier: name, name: name, languages: codes, shortName: name)
        }
    }

    /// The pair's Apple dictionaries that are not switched on in Dictionary.app.
    static func missingDictionaries(_ pair: LanguagePair, installed: Set<String>) -> [String] {
        guard pair.apple else { return [] }
        return [pair.dictionary, pair.fallback].compactMap { $0 }.filter { !installed.contains($0) }
    }

    /// "Adit::İtalyanca": a subdeck per language under one "Adit" deck in Anki.
    static func defaultDeck(_ source: String) -> String {
        Adit.isTest ? "Adit Test" : "Adit::\(name(source))"
    }

    /// Which configured pair a piece of text belongs to (by its language).
    /// closest: the text right around the word, nearest first. A dictionary
    /// card mixes languages ("(far cessare di ardere) to blow out"), so the
    /// first of these with a clear language decides before the whole text does.
    static func pair(for text: String, closest: [String] = [], among pairs: [LanguagePair]) -> LanguagePair? {
        guard !pairs.isEmpty else { return nil }
        let sources = Set(pairs.map(\.source))
        func detect(_ text: String) -> (source: String, confidence: Double)? {
            let recognizer = NLLanguageRecognizer()
            recognizer.languageConstraints = sources.map { NLLanguage(rawValue: $0) }
            recognizer.processString(text)
            return recognizer.languageHypotheses(withMaximum: 1).first.map { ($0.key.rawValue, $0.value) }
        }
        let clear = closest.lazy.compactMap(detect).first { $0.confidence >= 0.8 }
        let detected = (clear ?? detect(text))?.source
        return pairs.first { $0.source == detected } ?? pairs.first
    }
}
