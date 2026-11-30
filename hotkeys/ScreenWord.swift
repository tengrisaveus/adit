import AppKit
import NaturalLanguage
import ScreenCaptureKit
import Vision

/// Finds the word under the mouse pointer in any app: screenshot a strip
/// around the pointer, OCR it, pick the word whose box holds the pointer and
/// the text line(s) around it as the sentence.
enum ScreenWord {
    struct Hit {
        let word: String
        let sentence: String
        let profile: String       // "it" or "en", from the sentence's language
        let picture: CGImage?     // the whole screen, for the card
    }

    enum Failure: Error {
        case permission(String)
        case nothing
    }

    private static let wordPattern = try! NSRegularExpression(pattern: "[\\p{L}\\p{M}]+(?:['’][\\p{L}\\p{M}]+)?")

    static func atMouse() async throws -> Hit {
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
        guard let (word, sentence) = recognize(image, at: pointer) else { throw Failure.nothing }
        let fixed = Settings.shared.language
        return Hit(word: word, sentence: sentence,
                   profile: fixed == "auto" ? language(of: sentence) : fixed, picture: picture)
    }

    private static func recognize(_ image: CGImage, at pointer: CGPoint) -> (String, String)? {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.recognitionLanguages = ["it-IT", "en-US"]
        request.usesLanguageCorrection = true
        try? VNImageRequestHandler(cgImage: image).perform([request])
        let lines = (request.results ?? []).compactMap { obs -> (VNRecognizedText, CGRect)? in
            guard let text = obs.topCandidates(1).first else { return nil }
            return (text, obs.boundingBox)
        }

        var best: (word: String, line: Int, distance: CGFloat)?
        for (index, (text, _)) in lines.enumerated() {
            let string = text.string
            for match in wordPattern.matches(in: string, range: NSRange(string.startIndex..., in: string)) {
                guard let range = Range(match.range, in: string),
                      let box = try? text.boundingBox(for: range)?.boundingBox else { continue }
                let distance: CGFloat
                if box.insetBy(dx: -0.004, dy: -0.02).contains(pointer) {
                    distance = 0
                } else if pointer.y >= box.minY - 0.05 && pointer.y <= box.maxY + 0.05 {
                    distance = min(abs(pointer.x - box.minX), abs(pointer.x - box.maxX))  // same row
                } else {
                    continue
                }
                if distance < 0.06, best == nil || distance < best!.distance {
                    best = (String(string[range]), index, distance)
                }
            }
        }
        guard let best else { return nil }

        // Sentence: the word's line plus lines directly above/below it
        // (two-line subtitles), top to bottom.
        let anchor = lines[best.line].1
        let block = lines.filter { _, box in
            abs(box.midY - anchor.midY) <= anchor.height * 2.6
                && box.maxX > anchor.minX - 0.1 && box.minX < anchor.maxX + 0.1
        }
        let sentence = block.sorted { $0.1.midY > $1.1.midY }.map { $0.0.string }.joined(separator: " ")
        return (best.word, sentence)
    }

    private static func language(of text: String) -> String {
        let recognizer = NLLanguageRecognizer()
        recognizer.languageConstraints = [.italian, .english]
        recognizer.processString(text)
        return recognizer.dominantLanguage == .english ? "en" : "it"
    }
}
