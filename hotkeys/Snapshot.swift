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
        // `--dictionary-search NAME OUT [tick]`: open Dictionary ▸ Settings filtered to NAME;
        // with "tick", also switch it on (macOS downloads it).
        if let i = args.firstIndex(of: "--dictionary-search"), i + 2 < args.count {
            DictionaryApp.turnOn([args[i + 1]], tick: args.dropFirst(i + 3).first == "tick") { ok in
                try? "trusted \(AXIsProcessTrusted()), ticked \(ok)\n".write(toFile: args[i + 2], atomically: true, encoding: .utf8)
                exit(0)
            }
            return
        }
        // `--install-ankiconnect DIR`: fetch and unpack AnkiConnect into DIR/addons21 (Anki is not touched).
        if let i = args.firstIndex(of: "--install-ankiconnect"), i + 1 < args.count {
            AnkiAddon.testBase = URL(fileURLWithPath: args[i + 1])
            DispatchQueue.global().async {
                let failure = AnkiAddon.download()
                try? "\(failure ?? "ok")\n".write(toFile: args[i + 1] + "/result.txt", atomically: true, encoding: .utf8)
                exit(0)
            }
            return
        }
        // `--dictionary-job NAME OUT`: what setup does: tick NAME quietly, wait for the download, close Dictionary.
        if let i = args.firstIndex(of: "--dictionary-job"), i + 2 < args.count {
            let name = args[i + 1], start = Date()
            var lines: [String] = []
            func note(_ text: String) { lines.append(String(format: "%5.1fs %@", Date().timeIntervalSince(start), text)) }
            note("installed before: \(Languages.installedDictionaries().contains(name))")
            DictionaryApp.turnOnEach([name], quietly: true) { ticked in
                note("ticked: \(ticked.contains(name)); Adit frontmost: \(NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "-")")
                DispatchQueue.global().async {
                    while !Languages.installedDictionaries().contains(name), Date().timeIntervalSince(start) < 180 { Thread.sleep(forTimeInterval: 1) }
                    note("installed: \(Languages.installedDictionaries().contains(name))")
                    DispatchQueue.main.async {
                        DictionaryApp.closeIfOpenedByAdit()
                        DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                            note("Dictionary running: \(!NSRunningApplication.runningApplications(withBundleIdentifier: DictionaryApp.bundleID).isEmpty)")
                            try? (lines.joined(separator: "\n") + "\n").write(toFile: args[i + 2], atomically: true, encoding: .utf8)
                            exit(0)
                        }
                    }
                }
            }
            return
        }
        // `--notify TEXT`: show an "added" notification the way Adit does.
        if let i = args.firstIndex(of: "--notify"), i + 1 < args.count {
            Notify.shared.post(args[i + 1])
            DispatchQueue.main.asyncAfter(deadline: .now() + 20) { exit(0) }
            return
        }
        // `--context BUNDLE_ID OUT`: video or reading, as if that app's window were under the pointer.
        if let i = args.firstIndex(of: "--context"), i + 2 < args.count {
            DispatchQueue.global().async {
                let app = NSRunningApplication.runningApplications(withBundleIdentifier: args[i + 1]).first
                let c = VideoContext.detect(app.map { ($0, "") })
                let host = URL(string: c.url)?.host ?? "-"
                try? "video \(c.isVideo) · \(c.appName ?? "-") · \(host)\n".write(toFile: args[i + 2], atomically: true, encoding: .utf8)
                exit(0)
            }
            return
        }
        // `--python-check OUT`: which Python runs the scripts, and whether it works.
        if let i = args.firstIndex(of: "--python-check"), i + 1 < args.count {
            DispatchQueue.global().async {
                let start = Date()
                let result = Adit.runPython(["-c", "import sqlite3, json, ssl, sys; print(sys.version.split()[0])"])
                let report = "path \(PythonRuntime.shared.path ?? "-")\nstatus \(result.status) version \(result.output)\nseconds \(Int(Date().timeIntervalSince(start)))\n"
                try? report.write(toFile: args[i + 1], atomically: true, encoding: .utf8)
                exit(0)
            }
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
        // `--ocr IMAGE X Y OUT`: the word, sentence and language pair OCR finds at pixel (X, Y), written to OUT.
        if let i = args.firstIndex(of: "--ocr"), i + 4 < args.count,
           let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: args[i + 1]) as CFURL, nil),
           let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
           let x = Double(args[i + 2]), let y = Double(args[i + 3]) {
            // Same strip the app reads: 900×180 points around the pointer (2x pixels).
            let rect = CGRect(x: max(0, x - 900), y: max(0, y - 180), width: 1800, height: 360)
                .intersection(CGRect(x: 0, y: 0, width: image.width, height: image.height))
            let strip = image.cropping(to: rect)!
            let pointer = CGPoint(x: (x - rect.minX) / rect.width, y: 1 - (y - rect.minY) / rect.height)
            let lines = (try? OCR.shared.lines(in: strip, languages: Settings.shared.pairs.map(\.source), wait: 200)) ?? []
            let found = ScreenWord.recognize(lines, at: pointer)
            let profile = found.flatMap { Settings.shared.pair(for: $0.sentence, closest: $0.closest)?.id } ?? "-"
            try? "\(found?.word ?? "-")\n\(found?.sentence ?? "-")\n\(profile)\n".write(toFile: args[i + 4], atomically: true, encoding: .utf8)
            exit(0)
        }
        guard let index = args.firstIndex(of: "--snapshot"), index + 1 < args.count else { return }
        let dir = URL(fileURLWithPath: args[index + 1])
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var jobs: [(String, () -> Void)] = []
        /// Run before quitting: settings a job changed for its screen go back.
        var cleanups: [() -> Void] = []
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
            for step in 0...TourModel.last {
                jobs.append(("\(mode)-tour-\(step + 1)", {
                    TourWindow.shared.show(step: step)
                    if step == 3 && mode == "dark" { TourWindow.shared.model.add() }
                }))
            }
            for tab in 0..<3 {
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
                popup.setKind(video: true)
            }))
        }
        // Several entries of one word: taller than the popup may be, so they scroll.
        jobs.append(("popup-many", {
            NSApp.appearance = NSAppearance(named: .aqua)
            let long = "perceive with the eyes; discern visually (someone or something), especially after a deliberate search or by chance"
            popup.show(entries: (1...4).map { n in
                ["Word": "found", "PartOfSpeech": "verb \(n)", "Definition": "<ol><li>\(long)</li><li>\(long)</li><li>\(long)</li></ol>",
                 "Sentence": "We <b>found</b> it."]
            }, sentence: "", word: "found", profile: "en")
        }))
        // The one-time hint, for a word from a video with screenshot or audio off.
        jobs.append(("popup-hint", {
            NSApp.appearance = NSAppearance(named: .aqua)
            Settings.shared.appLanguage = "tr"
            UserDefaults.standard.removeObject(forKey: LookupPopup.videoHintKey)
            let (picture, audio) = (Settings.shared.pictureEnabled, Settings.shared.videoAudio)
            Settings.shared.pictureEnabled = false
            Settings.shared.videoAudio = false
            popup.setKind(video: true)
            popup.show(entries: [["Word": "epoca", "PartOfSpeech": "dişil isim", "Definition": "çağ, dönem",
                                  "Sentence": "All’<b>epoca</b> non c’era niente."]],
                       sentence: "", word: "epoca", profile: "it")
            cleanups.append {
                Settings.shared.pictureEnabled = picture
                Settings.shared.videoAudio = audio
                UserDefaults.standard.removeObject(forKey: LookupPopup.videoHintKey)
            }
        }))
        // `--snapshot DIR popup,light-settings-3`: only the screens whose name contains one of these.
        if index + 2 < args.count, !args[index + 2].hasPrefix("--") {
            let only = args[index + 2].split(separator: ",").map(String.init)
            jobs = jobs.filter { name, _ in name.isEmpty || only.contains { name.contains($0) } }
        }
        func next(_ rest: ArraySlice<(String, () -> Void)>) {
            guard let (name, job) = rest.first else {
                cleanups.forEach { $0() }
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
