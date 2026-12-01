import Foundation

/// Downloads and indexes Wiktionary data per language pair, one at a time,
/// in the background. Setup and Settings both show its progress.
final class Wiktionary: ObservableObject {
    static let shared = Wiktionary()
    static let base = "https://pub-c3d38cca4dc2403b88934c56748f5144.r2.dev/releases/latest/"

    enum State: Equatable {
        case missing                 // not downloaded
        case queued
        case downloading(Double)     // 0...1
        case preparing
        case ready
        case unavailable             // no Wiktionary data for this pair
    }

    @Published private(set) var states: [String: State] = [:]
    /// Download sizes in bytes, by pair file name.
    @Published private(set) var sizes: [String: Int64] = [:]

    private var queue: [LanguagePair] = []
    private var running = false
    private var observation: NSKeyValueObservation?

    private var unavailable: [String] {
        get { UserDefaults.standard.stringArray(forKey: "wiktionaryUnavailable") ?? [] }
        set { UserDefaults.standard.set(newValue, forKey: "wiktionaryUnavailable") }
    }

    func state(_ pair: LanguagePair) -> State {
        if let state = states[pair.wiktionaryName], state != .missing { return state }
        if FileManager.default.fileExists(atPath: Adit.wiktionaryDB(pair).path) { return .ready }
        if unavailable.contains(pair.wiktionaryName) { return .unavailable }
        return .missing
    }

    func isBusy(_ pair: LanguagePair) -> Bool {
        switch state(pair) {
        case .queued, .downloading, .preparing: return true
        default: return false
        }
    }

    /// "38 MB", once known.
    func sizeText(_ pair: LanguagePair) -> String? {
        guard let bytes = sizes[pair.wiktionaryName] else { return nil }
        return ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    /// Asks the server for the size (HEAD request), once per pair.
    func fetchSize(_ pair: LanguagePair) {
        let name = pair.wiktionaryName
        guard sizes[name] == nil, let url = URL(string: Self.base + "\(name).zip") else { return }
        var request = URLRequest(url: url)
        request.httpMethod = "HEAD"
        URLSession.shared.dataTask(with: request) { _, response, _ in
            guard let http = response as? HTTPURLResponse else { return }
            DispatchQueue.main.async {
                if http.statusCode == 200, http.expectedContentLength > 0 {
                    self.sizes[name] = http.expectedContentLength
                } else if http.statusCode == 404 || http.statusCode == 403 {
                    var list = self.unavailable
                    if !list.contains(name) { list.append(name); self.unavailable = list }
                    self.objectWillChange.send()
                }
            }
        }.resume()
    }

    /// Queues every pair that wants Wiktionary and does not have it yet.
    func downloadMissing(_ pairs: [LanguagePair]) {
        for pair in pairs where pair.wiktionary { download(pair) }
    }

    func download(_ pair: LanguagePair) {
        guard state(pair) == .missing, !queue.contains(where: { $0.wiktionaryName == pair.wiktionaryName }) else { return }
        queue.append(pair)
        set(pair.wiktionaryName, .queued)
        next()
    }

    private func set(_ name: String, _ state: State) {
        if Thread.isMainThread { states[name] = state } else { DispatchQueue.main.async { self.states[name] = state } }
    }

    private func next() {
        guard !running, !queue.isEmpty else { return }
        running = true
        let pair = queue.removeFirst()
        let name = pair.wiktionaryName
        set(name, .downloading(0))
        let url = URL(string: Self.base + "\(name).zip")!
        let task = URLSession.shared.downloadTask(with: url) { file, response, error in
            let zip = Adit.support.appendingPathComponent("\(name).zip")
            var ok = false
            if let file, error == nil, (response as? HTTPURLResponse)?.statusCode == 200 {
                try? FileManager.default.removeItem(at: zip)
                ok = (try? FileManager.default.moveItem(at: file, to: zip)) != nil
            }
            DispatchQueue.global(qos: .userInitiated).async { self.prepare(name, zip: zip, downloaded: ok) }
        }
        observation = task.progress.observe(\.fractionCompleted) { progress, _ in
            DispatchQueue.main.async {
                if case .downloading = self.states[name] { self.states[name] = .downloading(progress.fractionCompleted) }
            }
        }
        task.resume()
    }

    private func prepare(_ name: String, zip: URL, downloaded: Bool) {
        if downloaded {
            set(name, .preparing)
            try? FileManager.default.createDirectory(at: Adit.wiktionaryDir, withIntermediateDirectories: true)
            let target = Adit.wiktionaryDir.appendingPathComponent("\(name).sqlite")
            let result = Adit.runPython([Adit.buildForms.path, zip.path, target.path])
            try? FileManager.default.removeItem(at: zip)
            log("wiktionary \(name): \(result.status) \(result.output)")
            set(name, FileManager.default.fileExists(atPath: target.path) ? .ready : .missing)
        } else {
            DispatchQueue.main.async {
                var list = self.unavailable
                if !list.contains(name) { list.append(name); self.unavailable = list }
            }
            set(name, .unavailable)
        }
        DispatchQueue.main.async {
            self.running = false
            self.observation = nil
            self.next()
        }
    }
}
