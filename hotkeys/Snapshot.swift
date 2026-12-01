import AppKit
import AVFoundation
import ImageIO

#if ADIT_TEST
/// Test build only: `--snapshot DIR` saves every setup step and settings
/// tab, in light and dark mode, as PNGs, then quits.
enum Snapshot {
    static func runIfAsked() {
        let args = CommandLine.arguments
        // `--ensure-anki DECK`: create Adit's note type and DECK in Anki if missing.
        if let i = args.firstIndex(of: "--ensure-anki"), i + 1 < args.count {
            DispatchQueue.global().async { print(SetupModel.ensureAnki(decks: [args[i + 1]])); exit(0) }
            return
        }
        // `--clip IN OUT`: the sentence SystemAudio would cut from an audio file.
        if let i = args.firstIndex(of: "--clip"), i + 2 < args.count,
           let file = try? AVAudioFile(forReading: URL(fileURLWithPath: args[i + 1])),
           let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)),
           (try? file.read(into: buffer)) != nil, let data = buffer.floatChannelData {
            let rate = file.processingFormat.sampleRate
            let samples = Array(UnsafeBufferPointer(start: data[0], count: Int(buffer.frameLength)))
            let clip = SystemAudio.sentence(in: samples, rate: rate)
            let wrote = clip.map { SystemAudio.writeM4A($0, rate: rate, to: URL(fileURLWithPath: args[i + 2])) } ?? false
            let report = String(format: "in %.2f s, clip %.2f s, written %@\n", Double(samples.count) / rate,
                                Double(clip?.count ?? 0) / rate, wrote ? "yes" : "no")
            try? report.write(toFile: args[i + 2] + ".txt", atomically: true, encoding: .utf8)
            exit(0)
        }
        // `--record SECONDS OUT`: record the Mac's sound for SECONDS, then cut and save the sentence.
        if let i = args.firstIndex(of: "--record"), i + 2 < args.count, let seconds = Double(args[i + 1]) {
            SystemAudio.shared.start()
            DispatchQueue.main.asyncAfter(deadline: .now() + seconds) {
                let out = args[i + 2]
                var report = "running \(SystemAudio.shared.isRunning)\n"
                if let heard = SystemAudio.shared.snapshot() {
                    let peak = heard.samples.reduce(Float(0)) { max($0, abs($1)) }
                    report += String(format: "buffer %.2f s, peak %.3f\n", Double(heard.samples.count) / heard.rate, peak)
                    _ = SystemAudio.writeM4A(heard.samples, rate: heard.rate, to: URL(fileURLWithPath: out + "-full.m4a"))
                    if let clip = SystemAudio.sentence(in: heard.samples, rate: heard.rate) {
                        report += String(format: "clip %.2f s\n", Double(clip.count) / heard.rate)
                        _ = SystemAudio.writeM4A(clip, rate: heard.rate, to: URL(fileURLWithPath: out))
                    } else { report += "no speech found\n" }
                } else { report += "buffer empty\n" }
                try? report.write(toFile: out + ".txt", atomically: true, encoding: .utf8)
                exit(0)
            }
            return
        }
        // `--ocr IMAGE X Y OUT`: the word and sentence OCR finds at pixel (X, Y), written to OUT.
        if let i = args.firstIndex(of: "--ocr"), i + 4 < args.count,
           let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: args[i + 1]) as CFURL, nil),
           let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
           let x = Double(args[i + 2]), let y = Double(args[i + 3]) {
            // Same strip the app reads: 900×180 points around the pointer (2x pixels).
            let rect = CGRect(x: max(0, x - 900), y: max(0, y - 180), width: 1800, height: 360)
                .intersection(CGRect(x: 0, y: 0, width: image.width, height: image.height))
            let strip = image.cropping(to: rect)!
            let pointer = CGPoint(x: (x - rect.minX) / rect.width, y: 1 - (y - rect.minY) / rect.height)
            let found = ScreenWord.recognize(strip, at: pointer)
            try? "\(found?.0 ?? "-")\n\(found?.1 ?? "-")\n".write(toFile: args[i + 4], atomically: true, encoding: .utf8)
            exit(0)
        }
        guard let index = args.firstIndex(of: "--snapshot"), index + 1 < args.count else { return }
        let dir = URL(fileURLWithPath: args[index + 1])
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var jobs: [(String, () -> Void)] = []
        let original = UserDefaults.standard.string(forKey: UILanguage.key)
        for mode in ["light", "dark", "en", "de"] {
            jobs.append(("", {
                NSApp.appearance = NSAppearance(named: mode == "dark" ? .darkAqua : .aqua)
                Settings.shared.appLanguage = ["en", "de"].contains(mode) ? mode : "tr"
            }))
            for step in 0..<SetupModel.steps.count {
                jobs.append(("\(mode)-setup-\(step + 1)", {
                    SetupWindow.shared.show(); SetupWindow.shared.model.step = step
                }))
            }
            for tab in 0..<4 {
                jobs.append(("\(mode)-settings-\(tab + 1)", {
                    SettingsWindow.shared.show(); SettingsWindow.shared.select(tab)
                }))
            }
        }
        // The popup dictionary, with a real lookup.
        let popup = LookupPopup()
        for mode in ["light", "dark"] {
            jobs.append(("popup-\(mode)", {
                NSApp.appearance = NSAppearance(named: mode == "dark" ? .darkAqua : .aqua)
                Settings.shared.appLanguage = "tr"
                let profile = Settings.shared.pairs.first { $0.source == "it" }?.id ?? "it"
                let sentence = "combinati a uno stampo per ghiaccio a forma di sfera e un bicchiere"
                let result = Adit.runMiner(profile, ["--json", "--entries"],
                                           payload: ["word": "stampo", "sentence": sentence, "source": "test"])
                let json = (try? JSONSerialization.jsonObject(with: Data(result.utf8))) as? [String: Any]
                let entries = (json?["entries"] as? [[String: Any]] ?? []).compactMap { $0["fields"] as? [String: String] }
                popup.show(entries: entries, sentence: sentence, word: "stampo", profile: profile)
                if mode == "dark" { popup.setStatus(.added, entry: 0) }
                popup.setAudio(URL(fileURLWithPath: NSTemporaryDirectory() + "adit-preview.m4a"))
            }))
        }
        // `--snapshot DIR popup,light-settings-3`: only the screens whose name contains one of these.
        if index + 2 < args.count, !args[index + 2].hasPrefix("--") {
            let only = args[index + 2].split(separator: ",").map(String.init)
            jobs = jobs.filter { name, _ in name.isEmpty || only.contains { name.contains($0) } }
        }
        func next(_ rest: ArraySlice<(String, () -> Void)>) {
            guard let (name, job) = rest.first else {
                if let original { UserDefaults.standard.set(original, forKey: UILanguage.key) }
                else { UserDefaults.standard.removeObject(forKey: UILanguage.key) }
                exit(0)
            }
            job()
            DispatchQueue.main.asyncAfter(deadline: .now() + (name.isEmpty ? 0.3 : 2.5)) {
                let panel = name.hasPrefix("popup") ? NSApp.windows.first(where: { $0 is NSPanel && $0.isVisible }) : nil
                if !name.isEmpty, let window = panel ?? NSApp.keyWindow ?? NSApp.windows.last(where: \.isVisible) {
                    save(window, to: dir.appendingPathComponent("\(name).png"))
                }
                next(rest.dropFirst())
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 4) { next(jobs[...]) }
    }

    static func save(_ window: NSWindow, to url: URL) {
        guard let view = window.contentView?.superview ?? window.contentView,
              let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: url)
    }
}
#endif
