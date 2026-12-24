import AppKit
import AVFoundation
import SwiftUI

/// Popup dictionary: word under the pointer -> every reading of it next to the
/// pointer (a phrase like "all'epoca" and the word "epoca"), each with its own
/// "+" that adds that entry to Anki. Everything goes through
/// safari_anki --json (--entries for the popup).
final class Lookup {
    private let popup = LookupPopup()
    private let work = DispatchQueue(label: "lookup")
    private var current: (hit: ScreenWord.Hit, profile: String, source: String)?
    private var entries: [[String: Any]] = []
    private var generation = 0
    /// The sentence as heard in the video (.m4a), when that setting is on.
    private var audioClip: URL?

    init() {
        popup.onAdd = { [weak self] index in self?.add(index) }
        popup.onSwitchLanguage = { [weak self] in self?.switchLanguage() }
    }

    var isShowing: Bool { popup.isVisible }
    func close() { popup.close() }

    func trigger() {
        generation += 1
        let mine = generation
        let anchor = NSEvent.mouseLocation
        // Front app now, before anything of ours appears (the app under the pointer is preferred).
        let front = NSWorkspace.shared.frontmostApplication?.localizedName ?? T("Ekran", "Screen")
        let clock = DateFormatter.localizedString(from: Date(), dateStyle: .short, timeStyle: .short)
        // What was just heard, taken at the key press: the line spoken before the pause.
        let heard = Settings.shared.videoAudio ? SystemAudio.shared.snapshot() : nil
        if Settings.shared.videoAudio && !SystemAudio.shared.isRunning { SystemAudio.shared.start() }
        if let old = audioClip { try? FileManager.default.removeItem(at: old) }
        audioClip = nil
        popup.setAudio(nil)
        // Nothing of ours may be on screen while it is read.
        popup.close()
        Task {
            do {
                let hit = try await ScreenWord.atMouse()
                guard mine == self.generation else { return }
                self.current = (hit, hit.profile, "\(hit.context.appName ?? front) · \(clock)")
                await MainActor.run {
                    self.popup.setKind(video: hit.context.isVideo)
                    self.popup.showLoading(at: anchor, word: hit.word)
                }
                self.preview(tryOthers: true)
                // The spoken sentence only belongs on cards from a video.
                if let heard, hit.context.isVideo { self.cutSentence(heard, generation: mine) }
            } catch ScreenWord.Failure.permission {
                await MainActor.run { self.popup.close(); Self.askForScreenRecording() }
            } catch OCR.Failure.warmingUp {
                await MainActor.run {
                    self.popup.showMessage(T("Metin tanıma hazırlanıyor; birazdan tekrar dene.",
                                             "Text recognition is getting ready; try again in a moment."), at: anchor)
                }
            } catch {
                await MainActor.run { self.popup.showMessage(T("İmlecin altında kelime bulunamadı.", "No word found under the pointer."), at: anchor) }
            }
        }
    }

    /// The spoken sentence from the audio buffer, written next to the screenshot.
    private func cutSentence(_ heard: (samples: [Float], rate: Double), generation mine: Int) {
        work.async {
            guard let clip = SystemAudio.sentence(in: heard.samples, rate: heard.rate) else {
                log("video audio: no speech in the last \(Int(SystemAudio.seconds)) s")
                return
            }
            let url = FileManager.default.temporaryDirectory
                .appendingPathComponent("adit-audio-\(Int(Date().timeIntervalSince1970 * 1000)).m4a")
            guard SystemAudio.writeM4A(clip, rate: heard.rate, to: url) else { return }
            DispatchQueue.main.async {
                guard mine == self.generation else { try? FileManager.default.removeItem(at: url); return }
                self.audioClip = url
                self.popup.setAudio(url)
            }
        }
    }

    /// tryOthers: a word the detected language's dictionary lacks is looked up
    /// in the other source languages too (not when the language was chosen).
    private func preview(tryOthers: Bool = false) {
        guard var current else { return }
        let mine = generation
        var others: [String] = []
        if tryOthers, Settings.shared.language == "auto" {
            var sources = Set(Settings.shared.pairs.filter { $0.id == current.profile }.map(\.source))
            others = Settings.shared.pairs.filter { sources.insert($0.source).inserted }.map(\.id)
        }
        work.async {
            func look(_ profile: String) -> String {
                self.runPython(["--json", "--entries"], profile: profile,
                               payload: ["word": current.hit.word, "sentence": current.hit.sentence,
                                         "source": current.source])
            }
            var result = look(current.profile)
            if result.hasPrefix("No dictionary entry") {
                for other in others {
                    let answer = look(other)
                    if answer.hasPrefix("{") { result = answer; current.profile = other; break }
                }
            }
            DispatchQueue.main.async {
                guard mine == self.generation else { return }
                self.current?.profile = current.profile  // "+" adds to this pair's deck
                if let data = result.data(using: .utf8),
                   let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                   let entries = json["entries"] as? [[String: Any]], !entries.isEmpty {
                    self.entries = entries
                    self.popup.show(entries: entries.compactMap { $0["fields"] as? [String: String] },
                                    sentence: current.hit.sentence, word: current.hit.word, profile: current.profile)
                } else {
                    self.entries = []
                    self.popup.showMessage(result.isEmpty ? T("Sözlük yanıt vermedi.", "The dictionary did not answer.") : result,
                                           at: nil, word: current.hit.word, profile: current.profile)
                }
            }
        }
    }

    private func switchLanguage() {
        guard let current else { return }
        let next = Settings.shared.nextPair(after: current.profile)?.id ?? current.profile
        self.current = (current.hit, next, current.source)
        popup.showLoading(at: nil, word: current.hit.word)
        preview()
    }

    private func add(_ index: Int) {
        guard let current, index < entries.count, let term = entries[index]["term"] as? String else { return }
        popup.setStatus(.adding, entry: index)
        let audio = audioClip
        work.async {
            var payload = ["word": current.hit.word, "sentence": current.hit.sentence,
                           "source": current.source, "term": term]
            if let audio, FileManager.default.fileExists(atPath: audio.path) { payload["audio"] = audio.path }
            // Reading in a browser: the card links to the page instead of a screenshot.
            if !current.hit.context.isVideo, !current.hit.context.url.isEmpty {
                payload["url"] = current.hit.context.url
                payload["title"] = current.hit.context.title
            }
            if let deck = Settings.shared.pairs.first(where: { $0.id == current.profile })?.deck {
                SetupModel.ensureAnki(decks: [deck])
            }
            var picture: URL?
            if let image = current.hit.picture, let jpeg = Self.jpeg(image) {
                let url = FileManager.default.temporaryDirectory
                    .appendingPathComponent("anki-miner-\(Int(Date().timeIntervalSince1970 * 1000)).jpg")
                if (try? jpeg.write(to: url)) != nil {
                    payload["picture"] = url.path
                    picture = url
                }
            }
            let result = self.runPython(["--json"], profile: current.profile, payload: payload)
            if let picture { try? FileManager.default.removeItem(at: picture) }
            log("lookup add \(current.profile): \(term) -> \(result)")
            Notify.shared.post(Adit.localized(result))
            DispatchQueue.main.async {
                let done = result.hasPrefix("Added") || result.hasPrefix("Already")
                self.popup.setStatus(result.hasPrefix("Added") ? .added
                                     : result.hasPrefix("Already") ? .already : .failed(Adit.localized(result)), entry: index)
                if done { DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { self.popup.close() } }
            }
        }
    }

    private func runPython(_ flags: [String], profile: String, payload: [String: String]) -> String {
        Adit.runMiner(profile, flags, payload: payload)
    }

    static func jpeg(_ image: CGImage) -> Data? {
        NSBitmapImageRep(cgImage: image).representation(
            using: .jpeg, properties: [.compressionFactor: Settings.shared.pictureQuality])
    }

    static func askForScreenRecording() {
        let alert = NSAlert()
        alert.messageText = T("Ekran kaydı izni gerekli", "Screen Recording permission needed")
        alert.informativeText = T("Adit imlecin altındaki kelimeyi ekrandan okuyor. Sistem Ayarları → Gizlilik ve Güvenlik → Ekran ve Sistem Sesi Kaydı'nda Adit'i aç, sonra uygulamayı menüden kapatıp yeniden aç.",
            "Adit reads the word under the pointer from the screen. Turn Adit on in System Settings → Privacy & Security → Screen & System Audio Recording, then quit Adit from its menu and open it again.")
        alert.addButton(withTitle: T("Ayarları aç", "Open Settings"))
        alert.addButton(withTitle: T("Kapat", "Close"))
        NSApp.activate(ignoringOtherApps: true)
        if alert.runModal() == .alertFirstButtonReturn,
           let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(url)
        }
    }
}

/// The popup (design: "Sözlük penceresi"): borderless, non-activating, next
/// to the pointer. One block per entry (headword, part of speech, "+",
/// numbered senses), the sentence and the language pair once at the bottom.
final class LookupPopup: NSObject {
    var onAdd: ((Int) -> Void)?
    var onSwitchLanguage: (() -> Void)?

    private let panel: NSPanel
    private let model = PopupModel()
    private var anchor = NSPoint.zero
    private var clickMonitor: Any?
    private var hosting: PopupHostingView<PopupView>!
    private var player: AVAudioPlayer?

    var isVisible: Bool { panel.isVisible }

    override init() {
        panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: PopupView.width, height: 120),
                        styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        super.init()
        panel.level = .popUpMenu
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        hosting = PopupHostingView(rootView: PopupView(
            model: model,
            add: { [weak self] index in self?.onAdd?(index) },
            switchLanguage: { [weak self] in self?.onSwitchLanguage?() },
            play: { [weak self] in self?.playAudio() },
            resized: { [weak self] in DispatchQueue.main.async { self?.resize() } }))
        panel.contentView = hosting
    }

    func showLoading(at point: NSPoint?, word: String) {
        if let point { anchor = point }
        model.content = .message(word: word, text: T("Aranıyor…", "Looking up…"))
        present()
    }

    func showMessage(_ message: String, at point: NSPoint?, word: String? = nil, profile: String? = nil) {
        if let point { anchor = point }
        if let profile { model.pair = Self.pairLabel(profile) }
        model.content = .message(word: word ?? "—", text: message)
        present()
    }

    /// "IT → EN"; clicking it switches to the next language pair.
    static func pairLabel(_ id: String) -> String {
        guard let pair = Settings.shared.pairs.first(where: { $0.id == id }) else { return id.uppercased() }
        return "\(pair.source.uppercased()) → \(pair.target.uppercased())"
    }

    func show(entries: [[String: String]], sentence: String, word: String, profile: String) {
        model.pair = Self.pairLabel(profile)
        let bold = (entries.first?["Sentence"] ?? "").isEmpty ? sentence : entries.first!["Sentence"]!
        model.sentence = bold
        model.hint = Self.takeVideoHint(video: model.video)
        model.content = .entries(entries.map { fields in
            PopupEntry(word: fields["Word"] ?? "", pos: Self.plain(fields["PartOfSpeech"] ?? ""),
                       form: Self.plain(fields["Form"] ?? ""), senses: Self.senses(fields["Definition"] ?? ""))
        })
        model.status = [:]
        present()
    }

    /// Which kind of card "+" makes: from a video or from reading.
    func setKind(video: Bool) { model.video = video }

    /// The first word from a video, with screenshot or sentence audio off:
    /// say once that the card could have them. Shown once, ever.
    static let videoHintKey = "videoExtrasHintShown"
    private static func takeVideoHint(video: Bool) -> Bool {
        let settings = Settings.shared
        guard video, !settings.pictureEnabled || !settings.videoAudio,
              !UserDefaults.standard.bool(forKey: videoHintKey) else { return false }
        UserDefaults.standard.set(true, forKey: videoHintKey)
        return true
    }

    func setStatus(_ status: PopupEntry.Status, entry: Int) {
        model.status[entry] = status
    }

    /// The sentence audio the card will get; the speaker button plays it.
    func setAudio(_ url: URL?) {
        player?.stop()
        player = nil
        model.audio = url
    }

    private func playAudio() {
        guard let url = model.audio else { return }
        player?.stop()
        player = try? AVAudioPlayer(contentsOf: url)
        player?.play()
    }

    func close() {
        panel.orderOut(nil)
        if let clickMonitor { NSEvent.removeMonitor(clickMonitor) }
        clickMonitor = nil
    }

    private func present() {
        resize()
        if !panel.isVisible {
            panel.orderFrontRegardless()
            clickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
                self?.close()
            }
        }
    }

    private func resize() {
        let screen = NSScreen.screens.first { NSMouseInRect(anchor, $0.frame, false) } ?? NSScreen.main!
        let cap = (screen.visibleFrame.height * 0.6).rounded()
        if model.maxEntriesHeight != cap { model.maxEntriesHeight = cap }
        hosting.layoutSubtreeIfNeeded()
        let size = hosting.fittingSize
        var origin = NSPoint(x: anchor.x - 24, y: anchor.y - 18 - size.height)
        if origin.y < screen.visibleFrame.minY { origin.y = anchor.y + 18 }  // no room below: above
        origin.y = max(min(origin.y, screen.visibleFrame.maxY - size.height - 8), screen.visibleFrame.minY + 8)
        origin.x = min(max(origin.x, screen.visibleFrame.minX + 8), screen.visibleFrame.maxX - size.width - 8)
        panel.setFrame(NSRect(origin: origin, size: size), display: true)
    }

    static func plain(_ html: String) -> String {
        html.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
            .replacingOccurrences(of: "&amp;", with: "&").replacingOccurrences(of: "&#x27;", with: "’")
            .replacingOccurrences(of: "&quot;", with: "\"").replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Definition HTML ("<ol><li><i>(forma)</i> mould British…</li>…</ol>") as senses.
    static func senses(_ html: String) -> [String] {
        let items = html.components(separatedBy: "<li>").dropFirst()
        let parts = items.isEmpty ? [html] : items.map { $0.components(separatedBy: "</li>")[0] }
        return parts.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !plain($0).isEmpty }
    }
}

/// Clicks reach the popup's buttons without first activating Adit.
final class PopupHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

struct PopupEntry {
    enum Status: Equatable { case adding, added, already, failed(String) }
    let word: String
    let pos: String
    let form: String
    let senses: [String]
}

final class PopupModel: ObservableObject {
    enum Content { case message(word: String, text: String), entries([PopupEntry]) }
    @Published var content = Content.message(word: "", text: "")
    @Published var sentence = ""
    @Published var pair = ""
    @Published var status: [Int: PopupEntry.Status] = [:]
    @Published var audio: URL?
    @Published var video = false
    /// Once: a word from a video while screenshot or sentence audio is off.
    @Published var hint = false
    @Published var maxEntriesHeight: CGFloat = 600
}

/// As tall as its content, up to cap; a ScrollView inside scrolls the rest.
struct CappedHeight: Layout {
    let cap: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let size = subviews[0].sizeThatFits(ProposedViewSize(width: proposal.width, height: nil))
        return CGSize(width: size.width, height: min(size.height, cap))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews[0].place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
    }
}

struct PopupView: View {
    static let width: CGFloat = 360
    @ObservedObject var model: PopupModel
    let add: (Int) -> Void
    let switchLanguage: () -> Void
    let play: () -> Void
    let resized: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            switch model.content {
            case .message(let word, let text):
                Text(word).font(.system(size: 26, weight: .semibold)).kerning(-0.5)
                Text(text).font(.system(size: 13)).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            case .entries(let entries):
                // Words with several entries ("found") can be taller than the screen.
                CappedHeight(cap: model.maxEntriesHeight) {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 11) {
                            ForEach(Array(entries.enumerated()), id: \.offset) { index, entry in
                                if index > 0 { Divider().padding(.vertical, 2) }
                                entryView(entry, index: index)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .scrollBounceBehavior(.basedOnSize)
                }
                footer
            }
        }
        .padding(.horizontal, 16).padding(.top, 14).padding(.bottom, 12)
        .frame(width: Self.width, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Self.background))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Color.primary.opacity(0.18), lineWidth: 0.5))
        .onChange(of: model.status) { _, _ in resized() }
        .onChange(of: settings.pictureEnabled) { _, _ in resized() }
        .onChange(of: settings.videoAudio) { _, _ in resized() }
    }

    static let background = Brand.dynamic(light: NSColor(white: 0.97, alpha: 1),
                                          dark: NSColor(red: 0x2C / 255, green: 0x2C / 255, blue: 0x2E / 255, alpha: 1))

    private func entryView(_ entry: PopupEntry, index: Int) -> some View {
        VStack(alignment: .leading, spacing: 11) {
            HStack(alignment: .top, spacing: 10) {
                VStack(alignment: .leading, spacing: 5) {
                    Text(entry.word).font(.system(size: 26, weight: .semibold)).kerning(-0.5)
                        .fixedSize(horizontal: false, vertical: true)
                    if !entry.pos.isEmpty {
                        Text(entry.pos).font(.system(size: 12)).foregroundStyle(.secondary)
                    }
                    if !entry.form.isEmpty {
                        Text(entry.form).font(.system(size: 12)).foregroundStyle(Brand.amberText)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 0)
                addButton(index)
            }
            if !entry.senses.isEmpty {
                VStack(alignment: .leading, spacing: 7) {
                    ForEach(Array(entry.senses.enumerated()), id: \.offset) { number, sense in
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            if entry.senses.count > 1 {
                                Text("\(number + 1)").font(.system(size: 12)).monospacedDigit()
                                    .foregroundStyle(.secondary).frame(width: 14, alignment: .leading)
                            }
                            Text(Self.sense(sense)).font(.system(size: 14)).lineSpacing(2)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }
            if case .failed(let message) = model.status[index] {
                Text(message).font(.caption).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    @ViewBuilder
    private func addButton(_ index: Int) -> some View {
        switch model.status[index] {
        case .adding:
            ProgressView().controlSize(.small).frame(width: 30, height: 30)
        case .added:
            Label(T("Eklendi", "Added"), systemImage: "checkmark")
                .font(.system(size: 12, weight: .semibold)).foregroundStyle(Brand.ok)
                .padding(.horizontal, 10).frame(height: 30)
                .background(Capsule().fill(Brand.ok.opacity(0.13)))
        case .already:
            Text(T("Zaten var", "Already added"))
                .font(.system(size: 12, weight: .semibold)).foregroundStyle(.secondary)
                .padding(.horizontal, 10).frame(height: 30)
                .background(Capsule().fill(Color.primary.opacity(0.08)))
        default:
            Button { add(index) } label: {
                Image(systemName: "plus").font(.system(size: 14, weight: .bold))
                    .foregroundStyle(Color(nsColor: Brand.ink))
                    .frame(width: 30, height: 30)
                    .background(Circle().fill(Brand.amber))
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .help(T("Anki’ye ekle", "Add to Anki"))
        }
    }

    private var footer: some View {
        VStack(spacing: 9) {
            Divider()
            if model.hint { videoHint }
            HStack(alignment: .bottom, spacing: 14) {
                Text(Self.sentence(model.sentence)).font(.system(size: 12)).foregroundStyle(.secondary)
                    .lineSpacing(2).lineLimit(2).frame(maxWidth: .infinity, alignment: .leading)
                if model.audio != nil {
                    Button(action: play) {
                        Image(systemName: "speaker.wave.2.fill").font(.system(size: 12))
                            .foregroundStyle(Brand.amberText)
                    }
                    .buttonStyle(.plain)
                    .help(T("Videodan alınan cümle sesi: dinle", "Sentence audio from the video: listen"))
                }
                Image(systemName: model.video ? "film" : "book")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
                    .help(model.video
                          ? T("Video kartı: ekran görüntüsü ve cümle sesiyle", "Video card: with a screenshot and the sentence audio")
                          : T("Okuma kartı: görüntüsüz, sayfa bağlantısıyla", "Reading card: no screenshot, with the page link"))
                Button(action: switchLanguage) {
                    Text(model.pair).font(.system(size: 11, weight: .semibold)).kerning(0.4)
                        .foregroundStyle(.secondary).fixedSize()
                }
                .buttonStyle(.plain)
                .help(T("Başka dil çiftine geç", "Switch to another language pair"))
            }
        }
    }

    /// Once, for a word from a video: what the card could also get.
    @ObservedObject private var settings = Settings.shared

    @ViewBuilder
    private var videoHint: some View {
        let text: String? = switch (settings.pictureEnabled, settings.videoAudio) {
        case (false, false): T("Videodan eklenen kartlara ekran görüntüsü ve cümle sesi de eklenebilir.",
                               "Cards from videos can also get a screenshot and the sentence audio.")
        case (false, true): T("Videodan eklenen kartlara ekran görüntüsü de eklenebilir.",
                              "Cards from videos can also get a screenshot.")
        case (true, false): T("Videodan eklenen kartlara cümle sesi de eklenebilir.",
                              "Cards from videos can also get the sentence audio.")
        case (true, true): nil
        }
        if let text {
            HStack(alignment: .center, spacing: 8) {
                Image(systemName: "lightbulb").font(.system(size: 12)).foregroundStyle(Brand.amberText)
                Text(text).font(.system(size: 12)).fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Button(T("Ayarlar", "Settings")) {
                    SettingsWindow.shared.show()
                    SettingsWindow.shared.select(2)
                }
                .controlSize(.small)
            }
            .padding(.horizontal, 10).padding(.vertical, 8)
            .background(RoundedRectangle(cornerRadius: 8).fill(Brand.tint))
        }
    }

    /// A sense: "(context)" in grey italics, "British"/"US" as small UK/US marks.
    static func sense(_ html: String) -> AttributedString {
        var result = AttributedString()
        var rest = Substring(html)
        while !rest.isEmpty {
            if let open = rest.range(of: "<i>"), let close = rest.range(of: "</i>", range: open.upperBound..<rest.endIndex) {
                result += plainRun(rest[rest.startIndex..<open.lowerBound])
                var context = AttributedString(text(rest[open.upperBound..<close.lowerBound]))
                context.foregroundColor = .secondary
                context.font = .system(size: 14).italic()
                result += context
                rest = rest[close.upperBound...]
            } else {
                result += plainRun(rest)
                break
            }
        }
        return result
    }

    private static func plainRun(_ html: Substring) -> AttributedString {
        var result = AttributedString()
        var remaining = Substring(text(html))
        let marks = [(" British", "UK"), (" US", "US")]
        while let (range, mark) = marks.compactMap({ pair -> (Range<Substring.Index>, String)? in
            guard let r = remaining.range(of: pair.0) else { return nil }
            let after = r.upperBound == remaining.endIndex || !remaining[r.upperBound].isLetter
            return after ? (r, pair.1) : nil
        }).min(by: { $0.0.lowerBound < $1.0.lowerBound }) {
            result += AttributedString(String(remaining[remaining.startIndex..<range.lowerBound]))
            var sup = AttributedString(mark)
            sup.font = .system(size: 9, weight: .semibold)
            sup.foregroundColor = .secondary
            sup.baselineOffset = 4
            result += sup
            remaining = remaining[range.upperBound...]
        }
        result += AttributedString(String(remaining))
        return result
    }

    /// The sentence with the looked-up word in bold on an amber highlight.
    static func sentence(_ html: String) -> AttributedString {
        var result = AttributedString()
        var rest = Substring(html)
        while let open = rest.range(of: "<b>"), let close = rest.range(of: "</b>", range: open.upperBound..<rest.endIndex) {
            result += AttributedString(text(rest[rest.startIndex..<open.lowerBound]))
            // Highlighted like a marker: amber tint behind, a hair of room on each side.
            var word = AttributedString("\u{2009}" + text(rest[open.upperBound..<close.lowerBound]) + "\u{2009}")
            word.font = .system(size: 12, weight: .semibold)
            word.foregroundColor = .primary
            word.backgroundColor = Brand.tint
            result += word
            rest = rest[close.upperBound...]
        }
        result += AttributedString(text(rest))
        return result
    }

    /// HTML to text, spaces kept.
    static func text(_ html: Substring) -> String {
        String(html).replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
            .replacingOccurrences(of: "&amp;", with: "&").replacingOccurrences(of: "&#x27;", with: "’")
            .replacingOccurrences(of: "&quot;", with: "\"").replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
    }
}
