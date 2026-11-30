import AppKit
import ApplicationServices
import SwiftUI

/// The setup checklist: everything Adit needs on a new Mac, each with a
/// button that fixes or explains it.
final class SetupModel: ObservableObject {
    enum State: Equatable {
        case checking, ok, missing, working(String)
    }

    struct Item: Identifiable {
        let id: String
        let title: String
        var state: State = .checking
        var detail = ""
        var required = true
    }

    @Published var items: [Item] = [
        Item(id: "python", title: "Python 3"),
        Item(id: "anki", title: "Anki ve AnkiConnect"),
        Item(id: "dictionaries", title: "macOS sözlükleri"),
        Item(id: "wiktionary", title: "Wiktionary verisi (İtalyanca)"),
        Item(id: "notetype", title: "Anki not tipi ve desteler"),
        Item(id: "screen", title: "Ekran kaydı izni"),
        Item(id: "accessibility", title: "Erişilebilirlik izni (Shift ve Esc için)", required: false),
    ]

    var ready: Bool { items.allSatisfy { !$0.required || $0.state == .ok } }

    private func set(_ id: String, _ state: State, _ detail: String = "") {
        DispatchQueue.main.async {
            guard let index = self.items.firstIndex(where: { $0.id == id }) else { return }
            self.items[index].state = state
            self.items[index].detail = detail
        }
    }

    // MARK: checks

    func checkAll() {
        DispatchQueue.global(qos: .userInitiated).async {
            self.checkPython()
            let anki = self.checkAnki()
            self.checkDictionaries()
            self.checkWiktionary()
            self.checkNotetype(ankiRunning: anki)
            self.set("screen", CGPreflightScreenCaptureAccess() ? .ok : .missing,
                     "İmlecin altındaki kelimeyi okumak için gerekiyor.")
            self.set("accessibility", AXIsProcessTrusted() ? .ok : .missing,
                     "İsteğe bağlı: Shift'e dokunarak arama ve Esc ile kapatma.")
        }
    }

    private func checkPython() {
        let result = Adit.runPython(["-c", "import sqlite3, json; print('ok')"])
        set("python", result.output == "ok" ? .ok : .missing,
            result.output == "ok" ? "" : "Apple'ın Komut Satırı Araçları ile gelir (Python 3.9+).")
    }

    private func checkAnki() -> Bool {
        if Self.anki("version") != nil {
            set("anki", .ok)
            return true
        }
        let installed = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "net.ankiweb.anki") != nil
        let addon = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Anki2/addons21/2055492159").path
        if !installed {
            set("anki", .missing, "Anki yüklü değil.")
        } else if !FileManager.default.fileExists(atPath: addon) {
            set("anki", .missing, "AnkiConnect eklentisi yok: Anki → Araçlar → Eklentiler → Eklenti Al → kod 2055492159, sonra Anki'yi yeniden başlat.")
        } else {
            set("anki", .missing, "Anki kapalı. Adit çalışırken Anki'nin açık olması gerekiyor.")
        }
        return false
    }

    private func checkDictionaries() {
        let config = Settings.readConfig()
        let profiles = config["profiles"] as? [String: [String: Any]] ?? [:]
        let needed = profiles.values.flatMap { [$0["dictionary"], $0["fallback_dictionary"]].compactMap { $0 as? String } }
        let list = Self.run(Adit.helper.path, ["--list"])
        let available = Set(list.split(separator: "\n").compactMap { $0.split(separator: "\t").first.map(String.init) })
        let missing = Set(needed).subtracting(available).sorted()
        set("dictionaries", missing.isEmpty ? .ok : .missing,
            missing.isEmpty ? "" : "Sözlük uygulamasında açılması gerekenler: \(missing.joined(separator: ", ")).")
    }

    private func checkWiktionary() {
        let ok = FileManager.default.fileExists(atPath: Adit.formsDB.path)
        set("wiktionary", ok ? .ok : .missing,
            ok ? "" : "Fiil çekimleri, kalıplar ve eksik kelimeler için (~25 MB indirilir).")
    }

    private func checkNotetype(ankiRunning: Bool) {
        guard ankiRunning else {
            set("notetype", .missing, "Önce Anki açık olmalı.")
            return
        }
        let config = Settings.readConfig()
        let model = (config["anki"] as? [String: Any])?["model"] as? String ?? "Adit"
        let profiles = config["profiles"] as? [String: [String: Any]] ?? [:]
        let decks = profiles.values.compactMap { $0["deck"] as? String }
        let models = Self.anki("modelNames") as? [String] ?? []
        let existing = Self.anki("deckNames") as? [String] ?? []
        let missingDecks = decks.filter { !existing.contains($0) }
        if models.contains(model) && missingDecks.isEmpty {
            set("notetype", .ok, "\(model) · \(decks.sorted().joined(separator: ", "))")
        } else {
            var parts: [String] = []
            if !models.contains(model) { parts.append("not tipi \"\(model)\"") }
            if !missingDecks.isEmpty { parts.append("deste \(missingDecks.joined(separator: ", "))") }
            set("notetype", .missing, "Oluşturulacak: \(parts.joined(separator: ", ")).")
        }
    }

    // MARK: fixes

    func fix(_ id: String) {
        switch id {
        case "python":
            Self.run("/usr/bin/xcode-select", ["--install"])
        case "anki":
            if NSWorkspace.shared.urlForApplication(withBundleIdentifier: "net.ankiweb.anki") == nil {
                NSWorkspace.shared.open(URL(string: "https://apps.ankiweb.net")!)
            } else {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString("2055492159", forType: .string)
                NSWorkspace.shared.launchApplication("Anki")
            }
        case "dictionaries":
            NSWorkspace.shared.launchApplication("Dictionary")
        case "wiktionary":
            downloadWiktionary()
            return
        case "notetype":
            createNotetype()
            return
        case "screen":
            CGRequestScreenCaptureAccess()
            NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")!)
        case "accessibility":
            let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
            _ = AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
        default:
            break
        }
    }

    func actionTitle(_ id: String) -> String {
        switch id {
        case "python": return "Yükle"
        case "anki":
            return NSWorkspace.shared.urlForApplication(withBundleIdentifier: "net.ankiweb.anki") == nil
                ? "Anki'yi indir" : "Anki'yi aç (kodu kopyala)"
        case "dictionaries": return "Sözlük'ü aç"
        case "wiktionary": return "İndir ve hazırla"
        case "notetype": return "Oluştur"
        default: return "İzin ver"
        }
    }

    private func downloadWiktionary() {
        set("wiktionary", .working("İndiriliyor…"))
        let url = URL(string: "https://pub-c3d38cca4dc2403b88934c56748f5144.r2.dev/releases/latest/kty-it-en.zip")!
        URLSession.shared.downloadTask(with: url) { file, _, error in
            guard let file, error == nil else {
                self.set("wiktionary", .missing, "İndirilemedi: \(error?.localizedDescription ?? "bilinmeyen hata")")
                return
            }
            let zip = Adit.support.appendingPathComponent("kty-it-en.zip")
            try? FileManager.default.removeItem(at: zip)
            try? FileManager.default.moveItem(at: file, to: zip)
            self.set("wiktionary", .working("Hazırlanıyor… (1–2 dakika)"))
            let result = Adit.runPython([Adit.buildForms.path, zip.path, Adit.formsDB.path])
            try? FileManager.default.removeItem(at: zip)
            log("wiktionary build: \(result.status) \(result.output)")
            self.checkWiktionary()
        }.resume()
    }

    private func createNotetype() {
        set("notetype", .working("Oluşturuluyor…"))
        DispatchQueue.global(qos: .userInitiated).async {
            let config = Settings.readConfig()
            let model = (config["anki"] as? [String: Any])?["model"] as? String ?? "Adit"
            let profiles = config["profiles"] as? [String: [String: Any]] ?? [:]
            if !(Self.anki("modelNames") as? [String] ?? []).contains(model),
               let params = Self.notetypeParams(name: model) {
                _ = Self.anki("createModel", params)
            }
            for deck in profiles.values.compactMap({ $0["deck"] as? String }) {
                _ = Self.anki("createDeck", ["deck": deck])
            }
            self.checkNotetype(ankiRunning: Self.anki("version") != nil)
        }
    }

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
                    "Back": back.replacingOccurrences(of: "/*MARK_JS*/", with: mark)]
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

struct SetupView: View {
    @ObservedObject var model: SetupModel

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 14) {
                Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 64, height: 64)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Adit kurulumu").font(.title2.bold())
                    Text("Ekrandaki kelimeleri sözlükte açar, tek tıkla Anki'ye ekler. Aşağıdakiler tamam olunca hazır.")
                        .foregroundStyle(.secondary)
                }
            }
            Divider()
            ForEach(model.items) { item in
                HStack(alignment: .top, spacing: 10) {
                    icon(item.state, required: item.required).frame(width: 20)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.title).font(.body.weight(.medium))
                        if case .working(let text) = item.state {
                            Text(text).font(.callout).foregroundStyle(.secondary)
                        } else if !item.detail.isEmpty {
                            Text(item.detail).font(.callout).foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    Spacer()
                    if item.state == .missing {
                        Button(model.actionTitle(item.id)) { model.fix(item.id) }
                    }
                }
            }
            Divider()
            HStack {
                Text(model.ready ? "Hazır. Bir kelimenin üstünde \(Settings.shared.lookupKey.label) ile dene."
                                 : "Bir adımı tamamlayınca \"Yeniden kontrol et\"e bas.")
                    .foregroundStyle(model.ready ? .green : .secondary)
                Spacer()
                Button("Yeniden kontrol et") { model.checkAll() }
                    .keyboardShortcut("r")
            }
        }
        .padding(20)
        .frame(width: 560)
        .onAppear { model.checkAll() }
    }

    @ViewBuilder
    private func icon(_ state: SetupModel.State, required: Bool) -> some View {
        switch state {
        case .ok: Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
        case .missing: Image(systemName: required ? "exclamationmark.circle.fill" : "circle.dashed")
            .foregroundStyle(required ? .orange : .secondary)
        case .checking, .working: ProgressView().controlSize(.small)
        }
    }
}

final class SetupWindow {
    static let shared = SetupWindow()
    let model = SetupModel()
    private var window: NSWindow?

    func show() {
        if window == nil {
            let window = NSWindow(contentViewController: NSHostingController(rootView: SetupView(model: model)))
            window.title = "Adit Kurulum"
            window.styleMask = [.titled, .closable, .miniaturizable]
            window.isReleasedWhenClosed = false
            window.center()
            self.window = window
        }
        model.checkAll()
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    /// Quietly check at launch; open the window only if something required is missing.
    func showIfNeeded() {
        model.checkAll()
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) {
            if !self.model.ready { self.show() }
        }
    }
}
