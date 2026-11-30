import AppKit

/// Popup dictionary: word under the pointer -> every reading of it next to the
/// pointer (a phrase like "all'epoca" and the word "epoca"), each with its own
/// "+" that adds that entry to Anki. Everything goes through
/// safari_anki --json (--entries for the popup), so cards match the Safari ones.
final class Lookup {
    private let popup = LookupPopup()
    private let work = DispatchQueue(label: "lookup")
    private var current: (hit: ScreenWord.Hit, profile: String, source: String)?
    private var entries: [[String: Any]] = []
    private var generation = 0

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
        // Front app now, before anything of ours appears: that is the source.
        let app = NSWorkspace.shared.frontmostApplication?.localizedName ?? "Ekran"
        let clock = DateFormatter.localizedString(from: Date(), dateStyle: .short, timeStyle: .short)
        // Nothing of ours may be on screen while it is read.
        popup.close()
        Task {
            do {
                let hit = try await ScreenWord.atMouse()
                guard mine == self.generation else { return }
                self.current = (hit, hit.profile, "\(app) · \(clock)")
                await MainActor.run { self.popup.showLoading(at: anchor, word: hit.word) }
                self.preview()
            } catch ScreenWord.Failure.permission {
                await MainActor.run { self.popup.close(); Self.askForScreenRecording() }
            } catch {
                await MainActor.run { self.popup.showMessage("İmlecin altında kelime bulunamadı.", at: anchor) }
            }
        }
    }

    private func preview() {
        guard let current else { return }
        let mine = generation
        work.async {
            let result = self.runPython(["--json", "--entries"], profile: current.profile,
                                        payload: ["word": current.hit.word, "sentence": current.hit.sentence,
                                                  "source": current.source])
            DispatchQueue.main.async {
                guard mine == self.generation else { return }
                if let data = result.data(using: .utf8),
                   let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                   let entries = json["entries"] as? [[String: Any]], !entries.isEmpty {
                    self.entries = entries
                    self.popup.show(entries: entries.compactMap { $0["fields"] as? [String: String] },
                                    sentence: current.hit.sentence, word: current.hit.word, profile: current.profile)
                } else {
                    self.entries = []
                    self.popup.showMessage(result.isEmpty ? "Sözlük yanıt vermedi." : result,
                                           at: nil, word: current.hit.word, profile: current.profile)
                }
            }
        }
    }

    private func switchLanguage() {
        guard let current else { return }
        self.current = (current.hit, current.profile == "it" ? "en" : "it", current.source)
        popup.showLoading(at: nil, word: current.hit.word)
        preview()
    }

    private func add(_ index: Int) {
        guard let current, index < entries.count, let term = entries[index]["term"] as? String else { return }
        popup.setStatus("Ekleniyor…", entry: index)
        work.async {
            var payload = ["word": current.hit.word, "sentence": current.hit.sentence,
                           "source": current.source, "term": term]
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
            DispatchQueue.main.async {
                let done = result.hasPrefix("Added") || result.hasPrefix("Already")
                self.popup.setStatus(result.hasPrefix("Added") ? "Eklendi ✓"
                                     : result.hasPrefix("Already") ? "Zaten var" : result, entry: index)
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
        alert.messageText = "Ekran kaydı izni gerekli"
        alert.informativeText = "Adit imlecin altındaki kelimeyi ekrandan okuyor. "
            + "Sistem Ayarları → Gizlilik ve Güvenlik → Ekran ve Sistem Sesi Kaydı'nda Adit'i aç, "
            + "sonra uygulamayı menüden kapatıp yeniden aç."
        alert.addButton(withTitle: "Ayarları aç")
        alert.addButton(withTitle: "Kapat")
        NSApp.activate(ignoringOtherApps: true)
        if alert.runModal() == .alertFirstButtonReturn,
           let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(url)
        }
    }
}

/// The popup: borderless, non-activating, next to the pointer. One block per
/// entry (headword, part of speech, "+", verb form, short definition), the
/// sentence once at the bottom.
final class LookupPopup: NSObject {
    var onAdd: ((Int) -> Void)?
    var onSwitchLanguage: (() -> Void)?

    private let panel: NSPanel
    private let stack = NSStackView()
    private let languageButton = NSButton(title: "IT", target: nil, action: nil)
    private var statusLabels: [NSTextField] = []
    private var addButtons: [NSButton] = []
    private var anchor = NSPoint.zero
    private var clickMonitor: Any?
    private let width: CGFloat = 400

    var isVisible: Bool { panel.isVisible }

    override init() {
        panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 400, height: 120),
                        styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        super.init()
        panel.level = .popUpMenu
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]

        let background = NSVisualEffectView()
        background.material = .popover
        background.state = .active
        background.wantsLayer = true
        background.layer?.cornerRadius = 12
        background.layer?.masksToBounds = true

        languageButton.bezelStyle = .rounded
        languageButton.controlSize = .small
        languageButton.target = self
        languageButton.action = #selector(switchLanguage)

        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        stack.edgeInsets = NSEdgeInsets(top: 14, left: 16, bottom: 14, right: 16)
        background.addSubview(stack)
        stack.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: background.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: background.trailingAnchor),
            stack.topAnchor.constraint(equalTo: background.topAnchor),
            stack.bottomAnchor.constraint(equalTo: background.bottomAnchor),
            stack.widthAnchor.constraint(equalToConstant: width),
        ])
        panel.contentView = background
    }

    func showLoading(at point: NSPoint?, word: String) {
        if let point { anchor = point }
        rebuild([titleRow(word, pos: "", index: nil), label("Aranıyor…", size: 12, secondary: true)])
    }

    func showMessage(_ message: String, at point: NSPoint?, word: String? = nil, profile: String? = nil) {
        if let point { anchor = point }
        if let profile { languageButton.title = profile.uppercased() }
        rebuild([titleRow(word ?? "—", pos: "", index: nil), label(message, size: 12, secondary: true)])
    }

    func show(entries: [[String: String]], sentence: String, word: String, profile: String) {
        languageButton.title = profile.uppercased()
        statusLabels = []
        addButtons = []
        var views: [NSView] = []
        for (index, fields) in entries.enumerated() {
            if index > 0 { views.append(separator()) }
            views.append(titleRow(fields["Word"] ?? "", pos: (fields["PartOfSpeech"] ?? "").uppercased(), index: index))
            let form = Self.plain(fields["Form"] ?? "")
            if !form.isEmpty { views.append(label(form, size: 12, secondary: true)) }
            let definition = fields["Definition"] ?? ""
            if !definition.isEmpty {
                let text = label("", size: 14, secondary: false)
                text.attributedStringValue = Self.html(definition, size: 14, color: .labelColor)
                views.append(text)
            }
            let status = label("", size: 11, secondary: true)
            status.isHidden = true
            statusLabels.append(status)
            views.append(status)
        }
        views.append(separator())
        let context = label("", size: 13, secondary: true)
        let bold = (entries.first?["Sentence"] ?? "").isEmpty ? sentence : entries.first!["Sentence"]!
        context.attributedStringValue = Self.html(bold, size: 13, color: .secondaryLabelColor)
        let bottom = NSStackView(views: [context, NSView(), languageButton])
        bottom.orientation = .horizontal
        bottom.alignment = .top
        bottom.translatesAutoresizingMaskIntoConstraints = false
        bottom.widthAnchor.constraint(equalToConstant: width - 32).isActive = true
        views.append(bottom)
        rebuild(views)
    }

    func setStatus(_ text: String, entry: Int) {
        guard entry < statusLabels.count else { return }
        statusLabels[entry].stringValue = text
        statusLabels[entry].isHidden = false
        if entry < addButtons.count { addButtons[entry].isEnabled = false }
        resize()
    }

    func close() {
        panel.orderOut(nil)
        if let clickMonitor { NSEvent.removeMonitor(clickMonitor) }
        clickMonitor = nil
    }

    // MARK: building blocks

    private func titleRow(_ word: String, pos: String, index: Int?) -> NSView {
        let head = NSTextField(labelWithString: word)
        head.font = .systemFont(ofSize: 21, weight: .semibold)
        let kind = NSTextField(labelWithString: pos)
        kind.font = .systemFont(ofSize: 10, weight: .semibold)
        kind.textColor = .secondaryLabelColor
        var views: [NSView] = [head, kind, NSView()]
        if let index {
            let add = NSButton(title: "", target: self, action: #selector(add(_:)))
            add.image = NSImage(systemSymbolName: "plus.circle.fill", accessibilityDescription: "Anki'ye ekle")
            add.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 22, weight: .semibold)
            add.contentTintColor = .controlAccentColor
            add.isBordered = false
            add.toolTip = "Anki'ye ekle"
            add.tag = index
            addButtons.append(add)
            views.append(add)
        }
        let row = NSStackView(views: views)
        row.orientation = .horizontal
        row.alignment = .firstBaseline
        row.translatesAutoresizingMaskIntoConstraints = false
        row.widthAnchor.constraint(equalToConstant: width - 32).isActive = true
        return row
    }

    private func label(_ text: String, size: CGFloat, secondary: Bool) -> NSTextField {
        let field = NSTextField(wrappingLabelWithString: text)
        field.font = .systemFont(ofSize: size)
        field.textColor = secondary ? .secondaryLabelColor : .labelColor
        field.preferredMaxLayoutWidth = width - 32
        return field
    }

    private func separator() -> NSView {
        let line = NSBox()
        line.boxType = .separator
        line.translatesAutoresizingMaskIntoConstraints = false
        line.widthAnchor.constraint(equalToConstant: width - 32).isActive = true
        return line
    }

    private func rebuild(_ views: [NSView]) {
        stack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        views.forEach { stack.addArrangedSubview($0) }
        resize()
        if !panel.isVisible {
            panel.orderFrontRegardless()
            clickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
                self?.close()
            }
        }
    }

    private func resize() {
        stack.layoutSubtreeIfNeeded()
        let size = stack.fittingSize
        let screen = NSScreen.screens.first { NSMouseInRect(anchor, $0.frame, false) } ?? NSScreen.main!
        var origin = NSPoint(x: anchor.x - 24, y: anchor.y - 18 - size.height)
        if origin.y < screen.visibleFrame.minY { origin.y = anchor.y + 18 }  // no room below: above
        origin.x = min(max(origin.x, screen.visibleFrame.minX + 8), screen.visibleFrame.maxX - size.width - 8)
        panel.setFrame(NSRect(origin: origin, size: size), display: true)
    }

    @objc private func add(_ sender: NSButton) { onAdd?(sender.tag) }
    @objc private func switchLanguage() { onSwitchLanguage?() }

    static func plain(_ html: String) -> String {
        html.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
            .replacingOccurrences(of: "&amp;", with: "&")
    }

    /// Definition/sentence HTML (<ol>, <i>, <b>) in the popup's font.
    static func html(_ html: String, size: CGFloat, color: NSColor) -> NSAttributedString {
        var hex = "#000000"
        NSApp.effectiveAppearance.performAsCurrentDrawingAppearance {  // dark mode aware
            if let c = color.usingColorSpace(.sRGB) {
                hex = String(format: "#%02X%02X%02X", Int(c.redComponent * 255),
                             Int(c.greenComponent * 255), Int(c.blueComponent * 255))
            }
        }
        let page = "<div style=\"font-family:-apple-system;font-size:\(size)px;color:\(hex)\">\(html)</div>"
        guard let data = page.data(using: .utf8),
              let text = try? NSMutableAttributedString(
                data: data, options: [.documentType: NSAttributedString.DocumentType.html,
                                      .characterEncoding: String.Encoding.utf8.rawValue],
                documentAttributes: nil) else { return NSAttributedString(string: plain(html)) }
        while text.string.hasSuffix("\n") { text.deleteCharacters(in: NSRange(location: text.length - 1, length: 1)) }
        return text
    }
}
