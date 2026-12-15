import AppKit
import NaturalLanguage
import ScreenCaptureKit

/// Finds the word under the mouse pointer in any app: screenshot a strip
/// around the pointer, OCR it, pick the word whose box holds the pointer and
/// the text line(s) around it as the sentence.
enum ScreenWord {
    struct Hit {
        let word: String
        let sentence: String
        let profile: String       // "it" or "en", from the sentence's language
        let picture: CGImage?     // the whole screen, for the card (video only)
        let context: VideoContext
    }

    enum Failure: Error {
        case permission(String)
        case nothing
    }

    static func atMouse() async throws -> Hit {
        // Video or reading, asked while the screen is read (browsers answer in ~0.2 s).
        let detection = Task.detached { VideoContext.detect() }
        let mouse = NSEvent.mouseLocation
        guard let screen = NSScreen.screens.first(where: { NSMouseInRect(mouse, $0.frame, false) }) ?? NSScreen.main
        else { throw Failure.nothing }

        let content: SCShareableContent
        do {
            content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        } catch {
            throw Failure.permission(error.localizedDescription)
        }
        let key = NSDeviceDescriptionKey("NSScreenNumber")
        let displayID = (screen.deviceDescription[key] as? NSNumber)?.uint32Value
        guard let display = content.displays.first(where: { $0.displayID == displayID }) else { throw Failure.nothing }
        // Our own windows never belong in the picture or the OCR.
        let ours = content.windows.filter { $0.owningApplication?.processID == getpid() }
        let filter = SCContentFilter(display: display, excludingWindows: ours)

        // Pointer in screen points, top-left origin.
        let local = CGPoint(x: mouse.x - screen.frame.minX, y: screen.frame.maxY - mouse.y)
        let bounds = CGRect(origin: .zero, size: screen.frame.size)
        let strip = CGRect(x: local.x - 450, y: local.y - 90, width: 900, height: 180).intersection(bounds)
        let scale = screen.backingScaleFactor

        let config = SCStreamConfiguration()
        config.sourceRect = strip
        config.width = Int(strip.width * scale)
        config.height = Int(strip.height * scale)
        config.showsCursor = false
        let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)

        // Card picture: the whole screen, as small as the settings say.
        var picture: CGImage?
        if Settings.shared.pictureEnabled {
            let width = Settings.shared.pictureWidth
            let whole = SCStreamConfiguration()
            whole.width = Int(width)
            whole.height = Int(width * screen.frame.height / screen.frame.width)
            whole.showsCursor = false
            picture = try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: whole)
        }

        // Vision uses normalized coordinates with a bottom-left origin.
        let pointer = CGPoint(x: (local.x - strip.minX) / strip.width,
                              y: 1 - (local.y - strip.minY) / strip.height)
        let lines = try await readLines(image)
        guard let (word, sentence) = recognize(lines, at: pointer) else { throw Failure.nothing }
        let profile = Settings.shared.pair(for: sentence)?.id ?? language(of: sentence)
        let context = await detection.value
        log("context: \(context.isVideo ? "video" : "reading") · \(context.appName ?? "?") \(context.url)")
        return Hit(word: word, sentence: sentence, profile: profile,
                   picture: context.isVideo ? picture : nil, context: context)
    }

    /// OCR of the strip in the helper process (OCR.swift), waited for off
    /// Swift's cooperative threads.
    static func readLines(_ image: CGImage) async throws -> [OCR.Line] {
        let languages = Settings.shared.pairs.map(\.source)
        return try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(with: Result { try OCR.shared.lines(in: image, languages: languages) })
            }
        }
    }

    static func recognize(_ lines: [OCR.Line], at pointer: CGPoint) -> (String, String)? {
        var best: (word: String, line: Int, distance: CGFloat)?
        for (index, line) in lines.enumerated() {
            for word in line.words {
                let box = word.box
                let distance: CGFloat
                if box.insetBy(dx: -0.004, dy: -0.02).contains(pointer) {
                    distance = 0
                } else if pointer.y >= box.minY - 0.05 && pointer.y <= box.maxY + 0.05 {
                    distance = min(abs(pointer.x - box.minX), abs(pointer.x - box.maxX))  // same row
                } else {
                    continue
                }
                if distance < 0.06, best == nil || distance < best!.distance {
                    best = (word.text, index, distance)
                }
            }
        }
        guard let best else { return nil }

        // Sentence: the word's line plus lines directly above/below it
        // (two-line subtitles), top to bottom.
        // Visual rows: Vision may split one line into pieces (left to right)
        // or read a piece twice. Pieces overlapping vertically form a row.
        let anchorBox = lines[best.line].box
        var rows: [(text: String, box: CGRect, hasWord: Bool)] = []
        let pieces = lines.enumerated().filter { _, line in
            line.box.maxX > anchorBox.minX - 0.02 && line.box.minX < anchorBox.maxX + 0.02  // not a sidebar
        }
        for (index, piece) in pieces.sorted(by: { $0.element.box.minX < $1.element.box.minX }) {
            let (text, box) = (piece.text, piece.box)
            if let r = rows.firstIndex(where: { row in
                let overlap = min(row.box.maxY, box.maxY) - max(row.box.minY, box.minY)
                return overlap > min(row.box.height, box.height) * 0.5
            }) {
                if rows[r].text.contains(text) { rows[r].hasWord = rows[r].hasWord || index == best.line; continue }
                if text.contains(rows[r].text) { rows[r].text = text } else { rows[r].text += " " + text }
                rows[r].box = rows[r].box.union(box)
                rows[r].hasWord = rows[r].hasWord || index == best.line
            } else {
                rows.append((text, box, index == best.line))
            }
        }
        // Top to bottom, grown one row at a time while the gap stays
        // line-sized, so a paragraph break (a bigger gap) ends it.
        rows.sort { $0.box.midY > $1.box.midY }
        guard let at = rows.firstIndex(where: \.hasWord) else { return nil }
        let height = rows[at].box.height
        func close(_ upper: CGRect, _ lower: CGRect) -> Bool {
            upper.minY - lower.maxY < height * 0.9 && abs(upper.height - lower.height) < height * 0.5
        }
        var top = at, bottom = at
        while top > 0, at - top < 2, close(rows[top - 1].box, rows[top].box) { top -= 1 }
        while bottom < rows.count - 1, bottom - at < 2, close(rows[bottom].box, rows[bottom + 1].box) { bottom += 1 }
        var sentence = rows[top...bottom].map(\.text).joined(separator: " ")
        // Italian "Io" read as "lo": a sentence never starts with lowercase "lo".
        if Settings.shared.pairs.contains(where: { $0.source == "it" }) {
            sentence = sentence.replacingOccurrences(of: #"(^|[.!?]\s+)lo\b"#, with: "$1Io", options: .regularExpression)
        }
        return (best.word, sentence)
    }

    private static func language(of text: String) -> String {
        let recognizer = NLLanguageRecognizer()
        recognizer.languageConstraints = [.italian, .english]
        recognizer.processString(text)
        return recognizer.dominantLanguage == .english ? "en" : "it"
    }
}
