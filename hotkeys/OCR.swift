import AppKit
import CoreText
import Vision

/// Text recognition in a helper process (`Adit --ocr-worker`).
///
/// On macOS 27.3 Vision's text reader can hang the first time a process uses
/// it: it waits on the Neural Engine service for a model compile that takes
/// half a minute or never answers at all. Every later request in that process
/// then waits behind it, so in-process OCR left Adit's lookups dead until it
/// was restarted. In a helper such a hang costs a restart of the helper, not
/// of Adit: it is warmed up in the background at launch, a request that takes
/// too long kills it and starts a fresh one, and a lookup made while it warms
/// up says so instead of waiting.
final class OCR {
    static let shared = OCR()

    struct Word { let text: String; let box: CGRect }
    /// One recognized line: Vision's normalized boxes (bottom-left origin).
    struct Line { let text: String; let box: CGRect; let words: [Word] }

    enum Failure: Error {
        /// The helper is (re)starting; the lookup can be tried again shortly.
        case warmingUp
        case unavailable
    }

    /// Helper work goes one at a time, off Swift's cooperative threads.
    private let queue = DispatchQueue(label: "adit.ocr")
    private var process: Process?
    private var input: FileHandle?
    private var buffer = Data()
    private var answers: [Data] = []
    private let answered = DispatchSemaphore(value: 0)
    private let lock = NSLock()

    /// Ready: a helper answered its warm-up. Guarded by `stateLock`.
    private var ready = false
    private var warming = false
    private let stateLock = NSLock()

    /// A warm helper answers in ~0.1 s. A fresh one first loads its models:
    /// ~1 s usually, half a minute when macOS compiles them anew, never when stuck.
    private static let warmTimeout: TimeInterval = 60
    private static let requestTimeout: TimeInterval = 4
    private static let attempts = 3

    private var isReady: Bool { stateLock.lock(); defer { stateLock.unlock() }; return ready }

    /// Starts and warms up the helper in the background, unless that is under way or done.
    func warmUp(languages: [String]) {
        stateLock.lock()
        if ready || warming { stateLock.unlock(); return }
        warming = true
        stateLock.unlock()
        queue.async {
            var ok = false
            for attempt in 1...Self.attempts {
                self.start()
                if self.ask(["warmup": true, "languages": languages], timeout: Self.warmTimeout) != nil { ok = true; break }
                log("ocr: helper did not warm up in \(Int(Self.warmTimeout)) s (try \(attempt)), restarting it")
                self.stop()
            }
            if !ok { log("ocr: text recognition did not start; trying again at the next lookup") }
            self.stateLock.lock(); self.ready = ok; self.warming = false; self.stateLock.unlock()
        }
    }

    /// Lines in `image`, read for the given source languages ("it", "en"…).
    /// Waits up to `wait` seconds for a helper that is still warming up.
    /// Blocks; call it off the main thread.
    func lines(in image: CGImage, languages: [String], wait: TimeInterval = 3) throws -> [Line] {
        let file = FileManager.default.temporaryDirectory
            .appendingPathComponent("adit-ocr-\(UUID().uuidString).png")
        guard Self.writePNG(image, to: file) else { throw Failure.unavailable }
        defer { try? FileManager.default.removeItem(at: file) }
        // Twice: a helper that hangs or has died is replaced, and the fresh one asked once more.
        for _ in 1...2 {
            warmUp(languages: languages)
            let deadline = Date().addingTimeInterval(wait)
            while !isReady, Date() < deadline { Thread.sleep(forTimeInterval: 0.05) }
            guard isReady else { throw Failure.warmingUp }
            let answer: Data? = queue.sync {
                guard let process, process.isRunning else {
                    log("ocr: the helper is gone, starting a new one")
                    return nil
                }
                if let answer = ask(["image": file.path, "languages": languages], timeout: Self.requestTimeout) {
                    return answer
                }
                log("ocr: no answer in \(Int(Self.requestTimeout)) s, restarting the helper")
                return nil
            }
            if let answer { return Self.decode(answer) }
            queue.sync { stop() }
            stateLock.lock(); ready = false; stateLock.unlock()
        }
        throw Failure.warmingUp
    }

    // MARK: Main app side

    private func start() {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: Bundle.main.executablePath ?? CommandLine.arguments[0])
        process.arguments = ["--ocr-worker"]
        let stdin = Pipe(), stdout = Pipe()
        process.standardInput = stdin
        process.standardOutput = stdout
        process.standardError = FileHandle.nullDevice
        lock.lock(); buffer = Data(); answers = []; lock.unlock()
        while answered.wait(timeout: .now()) == .success {}   // forget answers of an old helper
        stdout.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard let self, !data.isEmpty else { handle.readabilityHandler = nil; return }
            self.lock.lock()
            self.buffer.append(data)
            var lines: [Data] = []
            while let newline = self.buffer.firstIndex(of: 0x0A) {
                lines.append(self.buffer[self.buffer.startIndex..<newline])
                self.buffer.removeSubrange(self.buffer.startIndex...newline)
            }
            self.answers.append(contentsOf: lines)
            self.lock.unlock()
            lines.forEach { _ in self.answered.signal() }
        }
        do { try process.run() } catch {
            log("ocr: could not start the helper: \(error.localizedDescription)")
            return
        }
        self.process = process
        input = stdin.fileHandleForWriting
    }

    private func stop() {
        if let process, process.isRunning { kill(process.processIdentifier, SIGKILL) }
        try? input?.close()
        process = nil
        input = nil
    }

    /// Sends one request line; its answer line, or nil after `timeout`.
    private func ask(_ request: [String: Any], timeout: TimeInterval) -> Data? {
        guard let input, var line = try? JSONSerialization.data(withJSONObject: request) else { return nil }
        line.append(0x0A)
        do { try input.write(contentsOf: line) } catch { return nil }
        guard answered.wait(timeout: .now() + timeout) == .success else { return nil }
        lock.lock(); defer { lock.unlock() }
        return answers.isEmpty ? nil : answers.removeFirst()
    }

    private static func decode(_ answer: Data) -> [Line] {
        guard let object = try? JSONSerialization.jsonObject(with: answer) as? [String: Any],
              let lines = object["lines"] as? [[String: Any]] else { return [] }
        func rect(_ value: Any?) -> CGRect? {
            guard let n = value as? [Double], n.count == 4 else { return nil }
            return CGRect(x: n[0], y: n[1], width: n[2], height: n[3])
        }
        return lines.compactMap { line in
            guard let text = line["text"] as? String, let box = rect(line["box"]) else { return nil }
            let words = (line["words"] as? [[String: Any]] ?? []).compactMap { word -> Word? in
                guard let text = word["text"] as? String, let box = rect(word["box"]) else { return nil }
                return Word(text: text, box: box)
            }
            return Line(text: text, box: box, words: words)
        }
    }

    private static func writePNG(_ image: CGImage, to url: URL) -> Bool {
        guard let destination = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil)
        else { return false }
        CGImageDestinationAddImage(destination, image, nil)
        return CGImageDestinationFinalize(destination)
    }

    // MARK: Helper side

    // Hyphenated words stay whole ("self-loathing"); the lookup falls back to
    // their parts when no dictionary has the compound.
    private static let wordPattern = try! NSRegularExpression(
        pattern: "[\\p{L}\\p{M}]+(?:['’][\\p{L}\\p{M}]+)?(?:[-‐‑][\\p{L}\\p{M}]+(?:['’][\\p{L}\\p{M}]+)?)*")

    /// `Adit --ocr-worker`: one JSON request per stdin line, one JSON answer
    /// per stdout line. Ends when Adit closes stdin (or exits).
    static func serve() -> Never {
        setvbuf(stdout, nil, _IOLBF, 0)
        // Gone with Adit, even while stuck inside Vision (stdin is then never read again).
        let parent = DispatchSource.makeProcessSource(identifier: getppid(), eventMask: .exit, queue: .global())
        parent.setEventHandler { exit(0) }
        parent.resume()
        if getppid() == 1 { exit(0) }
        while let line = readLine(strippingNewline: true) {
            guard let request = (try? JSONSerialization.jsonObject(with: Data(line.utf8))) as? [String: Any] else {
                print("{}"); continue
            }
            let languages = request["languages"] as? [String] ?? []
            var answer: [String: Any] = [:]
            if request["warmup"] as? Bool == true {
                answer["lines"] = read(sample(), languages: languages)
            } else if let path = request["image"] as? String,
                      let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil),
                      let image = CGImageSourceCreateImageAtIndex(source, 0, nil) {
                answer["lines"] = read(image, languages: languages)
            } else {
                answer["lines"] = []
            }
            let data = (try? JSONSerialization.data(withJSONObject: answer)) ?? Data("{}".utf8)
            print(String(decoding: data, as: UTF8.self))
        }
        exit(0)
    }

    /// Vision OCR of `image`: every line with the box of each word in it.
    private static func read(_ image: CGImage, languages: [String]) -> [[String: Any]] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.recognitionLanguages = recognitionLanguages(request, sources: languages)
        request.usesLanguageCorrection = true
        try? VNImageRequestHandler(cgImage: image).perform([request])
        func numbers(_ r: CGRect) -> [Double] { [r.minX, r.minY, r.width, r.height].map(Double.init) }
        return (request.results ?? []).compactMap { observation in
            guard let text = observation.topCandidates(1).first else { return nil }
            let string = text.string
            let words: [[String: Any]] = wordPattern.matches(in: string, range: NSRange(string.startIndex..., in: string))
                .compactMap { match in
                    guard let range = Range(match.range, in: string),
                          let box = try? text.boundingBox(for: range)?.boundingBox else { return nil }
                    return ["text": String(string[range]), "box": numbers(box)]
                }
            return ["text": string, "box": numbers(observation.boundingBox), "words": words]
        }
    }

    /// Vision languages for the pairs' source languages (Italian and English
    /// when none of them is supported).
    private static func recognitionLanguages(_ request: VNRecognizeTextRequest, sources: [String]) -> [String] {
        let supported = (try? request.supportedRecognitionLanguages()) ?? []
        let wanted = sources.compactMap { code in supported.first { $0.hasPrefix(code) } }
        return wanted.isEmpty ? ["it-IT", "en-US"] : Array(NSOrderedSet(array: wanted)) as! [String]
    }

    /// A line of text to read once, so the models are loaded before the first lookup.
    private static func sample() -> CGImage {
        let width = 600, height = 80
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpaceCreateDeviceRGB(),
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let font = CTFontCreateWithName("Helvetica" as CFString, 40, nil)
        let text = NSAttributedString(string: "Adit legge questa riga", attributes: [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(gray: 0, alpha: 1),
        ])
        context.textPosition = CGPoint(x: 16, y: 24)
        CTLineDraw(CTLineCreateWithAttributedString(text), context)
        return context.makeImage()!
    }
}
