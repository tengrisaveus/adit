import AppKit
import Combine
import SwiftUI

/// The short tour after setup (design: "Adit Tour"): the user tries Adit on
/// a sample video in the window itself. The pointer really has to be on the
/// word, Shift really has to be tapped, "+" really has to be clicked; nothing
/// is sent to Anki.
final class TourModel: ObservableObject {
    static let last = 5
    @Published var step = 0
    /// The pointer is on the sample word (step 1 asks for it).
    @Published var hovered = false
    @Published var popupOpen = false
    @Published var added = false
    let popup = PopupModel()

    func go(_ step: Int) {
        self.step = step
        hovered = step >= 2
        popupOpen = step == 3
        added = false
        popup.status = [:]
    }

    /// Shift tapped in the tour window: what Shift does on a real screen.
    func shiftTapped() {
        guard (step == 1 && hovered) || step == 2 else { return }
        withAnimation(.easeOut(duration: 0.18)) { popupOpen = true; step = 3 }
    }

    func add() {
        guard !added else { return }
        added = true
        withAnimation(.easeOut(duration: 0.2)) { popup.status = [0: .added] }
    }

    func next() {
        switch step {
        case 1 where !hovered: withAnimation { hovered = true }
        case 2: shiftTapped()
        case 3 where !added: add()
        case 3: withAnimation(.easeOut(duration: 0.2)) { popupOpen = false; step = 4 }
        case Self.last: TourWindow.shared.close()
        default: withAnimation(.easeOut(duration: 0.2)) { go(step + 1) }
        }
    }

    func back() {
        guard step > 0 else { return }
        withAnimation(.easeOut(duration: 0.2)) { go(step - 1) }
    }

    // MARK: sample

    /// A subtitle line in the language being learned, and the word to look up.
    struct Sample { let before, word, after: String }

    /// One line per language; the tour uses the first language the user
    /// added that has one here.
    static let samples: [String: Sample] = [
        "it": Sample(before: "All’", word: "epoca", after: " si vede che nessuno ci faceva caso."),
        "en": Sample(before: "Back then, nobody seemed to ", word: "notice", after: " the change."),
        "de": Sample(before: "Damals hat niemand die ", word: "Veränderung", after: " bemerkt."),
        "fr": Sample(before: "À l’", word: "époque", after: ", personne ne faisait attention."),
        "es": Sample(before: "En aquella ", word: "época", after: " nadie se daba cuenta."),
        "pt": Sample(before: "Naquela ", word: "época", after: " ninguém prestava atenção."),
        "nl": Sample(before: "In die ", word: "tijd", after: " lette niemand erop."),
        "sv": Sample(before: "På den tiden brydde sig ingen om ", word: "förändringen", after: "."),
        "da": Sample(before: "Dengang lagde ingen ", word: "mærke", after: " til det."),
        "nb": Sample(before: "Den gangen la ingen ", word: "merke", after: " til det."),
        "tr": Sample(before: "O zamanlar kimse bu ", word: "değişikliği", after: " fark etmedi."),
        "ru": Sample(before: "В то ", word: "время", after: " никто этого не замечал."),
        "pl": Sample(before: "W tamtych czasach nikt nie zauważył ", word: "zmiany", after: "."),
    ]

    @Published private(set) var sample = samples["it"]!
    @Published private(set) var source = "it"
    @Published private(set) var target = "en"
    /// The looked-up entry, for the card step.
    @Published private(set) var entry: PopupEntry?
    private var lookedUp: String?

    var pairLabel: String { "\(source.uppercased()) → \(target.uppercased())" }
    var languageName: String { Languages.name(source).uppercased(with: UILanguage.locale) }
    var sentenceHTML: String { sample.before + "<b>" + sample.word + "</b>" + sample.after }

    /// The user's first language (with a sample line), and a real lookup of
    /// the sample word with that pair, as Shift would do it.
    func prepare() {
        let pairs = Settings.shared.pairs
        let pair = pairs.first { Self.samples[$0.source] != nil }
        source = pair?.source ?? pairs.first?.source ?? "it"
        target = pair?.target ?? pairs.first?.target ?? "en"
        sample = Self.samples[source] ?? Self.samples["it"]!
        popup.sentence = sentenceHTML
        popup.pair = pairLabel
        popup.video = true
        guard let pair, lookedUp != pair.id else { return }
        lookedUp = pair.id
        entry = nil
        popup.content = .message(word: sample.word, text: T("Aranıyor…", "Looking up…"))
        let sample = sample, sentence = sample.before + sample.word + sample.after
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Adit.runMiner(pair.id, ["--json", "--entries"],
                                       payload: ["word": sample.word, "sentence": sentence, "source": "tour"])
            let json = (try? JSONSerialization.jsonObject(with: Data(result.utf8))) as? [String: Any]
            let entries = (json?["entries"] as? [[String: Any]] ?? []).compactMap { $0["fields"] as? [String: String] }
                .map { fields in
                    PopupEntry(word: fields["Word"] ?? sample.word, pos: LookupPopup.plain(fields["PartOfSpeech"] ?? ""),
                               form: LookupPopup.plain(fields["Form"] ?? ""),
                               senses: Array(LookupPopup.senses(fields["Definition"] ?? "").prefix(2)))
                }
            DispatchQueue.main.async {
                guard self.lookedUp == pair.id else { return }
                let shown = entries.isEmpty ? [PopupEntry(word: sample.word, pos: "", form: "", senses: [])] : Array(entries.prefix(1))
                self.popup.content = .entries(shown)
                self.entry = shown.first
            }
        }
    }
}

final class TourWindow {
    static let shared = TourWindow()
    let model = TourModel()
    private var window: NSWindow?
    private var monitor: Any?
    private var shiftDown: Date?

    func show(step: Int = 0) {
        if window == nil {
            // As large as the design, but never bigger than the screen.
            let visible = (NSScreen.main ?? NSScreen.screens[0]).visibleFrame
            var size = CGSize(width: min(1180, visible.width - 40), height: min(720, visible.height - 40))
            #if ADIT_TEST
            // `ADIT_TOUR_SIZE=1000x620`: as on a small screen.
            if let custom = ProcessInfo.processInfo.environment["ADIT_TOUR_SIZE"]?.split(separator: "x").compactMap({ Double($0) }),
               custom.count == 2 { size = CGSize(width: custom[0], height: custom[1]) }
            #endif
            let window = NSWindow(contentViewController: NSHostingController(rootView: TourView(model: model, size: size)))
            window.title = T("Adit turu", "Adit tour")
            window.styleMask = [.titled, .closable, .miniaturizable, .fullSizeContentView]
            window.titlebarAppearsTransparent = true
            window.titleVisibility = .hidden
            window.isMovableByWindowBackground = true
            window.isReleasedWhenClosed = false
            window.appearance = NSAppearance(named: .darkAqua)
            window.center()
            self.window = window
        }
        model.prepare()
        model.go(step)
        listenForShift()
        if let window { DockIcon.show(window) }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    func close() {
        window?.close()
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }

    /// Shift tapped alone while the tour is in front (the global lookup
    /// only hears other apps, so the tour listens itself).
    private func listenForShift() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.flagsChanged, .keyDown]) { [weak self] event in
            guard let self, event.window === self.window else { return event }
            if event.type == .keyDown { self.shiftDown = nil; return event }
            let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
                .subtracting([.capsLock, .numericPad, .function])
            if flags == .shift { self.shiftDown = Date() }
            else if flags.isEmpty, let start = self.shiftDown {
                if Date().timeIntervalSince(start) < 0.5 { self.model.shiftTapped() }
                self.shiftDown = nil
            } else { self.shiftDown = nil }
            return event
        }
    }
}

// MARK: view

private let cream = Color(nsColor: Brand.cream)
private let ink = Color(nsColor: Brand.ink)
private func hex(_ value: Int) -> Color {
    Color(red: Double(value >> 16 & 255) / 255, green: Double(value >> 8 & 255) / 255, blue: Double(value & 255) / 255)
}

struct TourView: View {
    @ObservedObject var model: TourModel
    var size = CGSize(width: 1180, height: 720)
    @ObservedObject private var settings = Settings.shared
    @State private var popupHeight: CGFloat = 0
    /// The popup as the user will see it: in the Mac's own appearance.
    private let systemScheme: ColorScheme =
        NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? .dark : .light

    var body: some View {
        HStack(spacing: 0) {
            panel
            stage
        }
        .frame(width: size.width, height: size.height)
        .background(hex(0x080F14))
        .foregroundStyle(cream)
    }

    // MARK: left panel

    private struct Copy { let label, title, body, next: String }

    private var copy: Copy {
        switch model.step {
        case 0:
            return Copy(label: T("KURULUM TAMAMLANDI", "SETUP COMPLETE"), title: T("Adit kullanıma hazır.", "Adit is ready."),
                        body: T("Adit menü çubuğunda çalışıyor. Kısa bir turla ilk kelimeni eklemeyi deneyelim. Örnek olarak İtalyanca altyazılı bir video kullanacağız.",
                                "Adit runs in the menu bar. Let’s try adding your first word in a short tour, using a video with Italian subtitles."),
                        next: T("Turu başlat", "Start the tour"))
        case 1:
            return Copy(label: T("ADIM 1 / 4", "STEP 1 / 4"), title: T("İmleci kelimenin üstüne getir.", "Point at the word."),
                        body: model.hovered
                        ? T("Tamam. Adit kelimeyi ekrandan okur; video oynatıcıda, tarayıcıda ve PDF’te aynı şekilde çalışır.",
                            "That’s it. Adit reads the word from the screen, so it works the same in video players, browsers and PDFs.")
                        : String(format: T("Altyazıdaki “%@” kelimesinin üstüne imleci getir. Tıklaman gerekmez.",
                                           "Move the pointer onto “%@” in the subtitle. No need to click."), model.sample.word),
                        next: T("İleri", "Next"))
        case 2:
            return Copy(label: T("ADIM 2 / 4", "STEP 2 / 4"), title: T("Shift tuşuna bir kez bas.", "Tap Shift once."),
                        body: T("Klavyendeki Shift’e tek başına dokun, başka tuşla birlikte değil. İmlecin yanında sözlük penceresi açılır.",
                                "Tap Shift on your keyboard on its own, not with another key. The dictionary opens next to the pointer."),
                        next: T("İleri", "Next"))
        case 3:
            return Copy(label: T("ADIM 3 / 4", "STEP 3 / 4"), title: T("Eklemek için + düğmesine tıkla.", "Click + to add it."),
                        body: model.added
                        ? T("Eklendi. Gerçekte kart şimdi Anki’de; bu turda hiçbir şey gönderilmedi.",
                            "Added. For real, the card would now be in Anki; nothing was sent during this tour.")
                        : T("Pencerede kelimenin anlamları, geçtiği cümle ve dil çifti var. + kelimeyi cümlesiyle birlikte Anki’ye ekler.",
                            "The window shows the meanings, the sentence and the language pair. + adds the word to Anki with its sentence."),
                        next: model.added ? T("İleri", "Next") : T("Ekle", "Add"))
        case 4:
            return Copy(label: T("ADIM 4 / 4", "STEP 4 / 4"), title: T("Kartın hazır.", "Your card is ready."),
                        body: T("Kart, kelimenin sözlük biçimini, kısa bir tanımı ve kendi cümlesini içerir. Videodan eklenen kartlara istersen bunları da ekleyebilirsin:",
                                "The card has the word’s dictionary form, a short definition and its own sentence. Cards from videos can also get these, if you like:"),
                        next: T("İleri", "Next"))
        default:
            return Copy(label: T("SON", "LAST"), title: T("Bilmen gereken üç şey daha.", "Three more things to know."),
                        body: T("Safari için ayrı bir kısayol var, dil çiftini pencereden değiştirebilirsin; kalan her şey menü çubuğundaki Adit simgesinden Ayarlar’da.",
                                "Safari has its own shortcut and you can switch the language pair from the window; everything else is in Settings, from the Adit icon in the menu bar."),
                        next: T("Kullanmaya başla", "Start using Adit"))
        }
    }

    private var panel: some View {
        let copy = copy
        return VStack(alignment: .leading, spacing: size.height < 700 ? 16 : 24) {
            AditMark(size: 34).environment(\.colorScheme, .dark)
            HStack(spacing: 6) {
                ForEach(0...TourModel.last, id: \.self) { index in
                    Capsule().fill(index <= model.step ? Brand.amber : cream.opacity(0.18)).frame(height: 4)
                }
            }
            Text(copy.label).font(.system(size: 11, weight: .semibold)).tracking(0.8)
                .foregroundStyle(Brand.amber)
                .padding(.horizontal, 12).padding(.vertical, 5)
                .background(Capsule().fill(Brand.amber.opacity(0.14)))
            Text(copy.title).font(.system(size: 34, weight: .semibold)).kerning(-0.8)
                .fixedSize(horizontal: false, vertical: true)
            Text(copy.body).font(.system(size: 16)).lineSpacing(5).foregroundStyle(cream.opacity(0.8))
                .fixedSize(horizontal: false, vertical: true)
                .id(copy.body).transition(.opacity)
            if model.step == 4 {
                VStack(alignment: .leading, spacing: 10) { extras; extrasNote }.transition(.opacity)
            }
            Spacer(minLength: 0)
            HStack(spacing: 10) {
                Button(action: model.back) {
                    Text(T("Geri", "Back")).font(.system(size: 14, weight: .medium))
                        .padding(.horizontal, 20).frame(height: 44)
                        .overlay(Capsule().strokeBorder(cream.opacity(0.22)))
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain).opacity(model.step > 0 ? 1 : 0.35).disabled(model.step == 0)
                Button(action: model.next) {
                    Text(copy.next).font(.system(size: 15, weight: .semibold)).foregroundStyle(ink)
                        .padding(.horizontal, 26).frame(height: 44)
                        .background(Capsule().fill(Brand.amber))
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain).keyboardShortcut(.defaultAction)
            }
        }
        .padding(.horizontal, 36).padding(.top, size.height < 700 ? 36 : 48).padding(.bottom, size.height < 700 ? 24 : 36)
        .frame(width: 380, alignment: .leading)
        .frame(maxHeight: .infinity)
        .background(hex(0x0C151B))
        .overlay(alignment: .trailing) { Rectangle().fill(cream.opacity(0.1)).frame(width: 1) }
        .animation(.easeOut(duration: 0.2), value: model.step)
    }

    /// Step 4: screenshot and sentence audio, off for a new user; the card
    /// on the right changes as they are switched.
    private var extras: some View {
        VStack(alignment: .leading, spacing: 0) {
            extraRow(T("Ekran görüntüsü", "Screenshot"),
                     T("Kelimenin geçtiği kare, küçük bir resim olarak.", "The frame the word appeared in, as a small picture."),
                     isOn: $settings.pictureEnabled)
            Rectangle().fill(cream.opacity(0.1)).frame(height: 1)
            extraRow(T("Cümle sesi", "Sentence audio"),
                     T("Videoda az önce söylenen cümle. Açıkken macOS menü çubuğunda ekran kaydı simgesini gösterir.",
                       "The line just spoken in the video. While it is on, macOS shows the screen recording icon in the menu bar."),
                     isOn: $settings.videoAudio)
        }
        .background(RoundedRectangle(cornerRadius: 12).fill(cream.opacity(0.06)))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(cream.opacity(0.12)))
    }

    private var extrasNote: some View {
        Text(T("Yeni bir izin gerekmez. Sonradan Ayarlar → Kart’tan değiştirebilirsin.",
               "No new permission needed. You can change these later in Settings → Card."))
            .font(.system(size: 12)).foregroundStyle(cream.opacity(0.55))
            .fixedSize(horizontal: false, vertical: true)
    }

    private func extraRow(_ title: String, _ detail: String, isOn: Binding<Bool>) -> some View {
        Toggle(isOn: isOn) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.system(size: 14, weight: .semibold))
                Text(detail).font(.system(size: 12)).foregroundStyle(cream.opacity(0.65))
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .toggleStyle(.switch).tint(Brand.amber)
        .accessibilityLabel(title)
        .padding(.horizontal, 14).padding(.vertical, 11)
    }

    // MARK: stage

    private var stage: some View {
        ZStack {
            RadialGradient(colors: [Brand.amber.opacity(0.08), .clear], center: UnitPoint(x: 0.75, y: 0.15), startRadius: 0, endRadius: 520)
            RadialGradient(colors: [hex(0x467896).opacity(0.10), .clear], center: UnitPoint(x: 0.1, y: 0.95), startRadius: 0, endRadius: 420)
            desktop
                .aspectRatio(16 / 10, contentMode: .fit)
                .padding(32)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var desktop: some View {
        VStack(spacing: 0) {
            menuBar
            video
        }
        .onPreferenceChange(PopupHeight.self) { height in popupHeight = height }
        .background(hex(0x1B2A35))
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(cream.opacity(0.1)))
        .shadow(color: .black.opacity(0.55), radius: 50, y: 40)
    }

    private var menuBar: some View {
        let hint = model.step == 0 || model.step == TourModel.last
        return HStack(spacing: 7) {
            ForEach([0xFF5F57, 0xFEBC2E, 0x28C840], id: \.self) { Circle().fill(hex($0)).frame(width: 10, height: 10) }
            Text("Video").font(.system(size: 12, weight: .semibold)).padding(.leading, 8)
            Spacer()
            if hint {
                Text(T("Adit burada", "Adit is here")).font(.system(size: 11, weight: .semibold)).foregroundStyle(Brand.amber)
                    .transition(.opacity)
            }
            AditMark(size: 14).environment(\.colorScheme, .dark)
                .padding(2)
                .background(RoundedRectangle(cornerRadius: 4).fill(Brand.amber.opacity(hint ? 0.3 : 0)))
                .padding(.horizontal, 7)
            Text(Date.now.formatted(.dateTime.weekday(.abbreviated).hour().minute())).font(.system(size: 12))
        }
        .padding(.horizontal, 14).frame(height: 28)
        .background(hex(0x0C141A))
        .overlay(alignment: .bottom) { Rectangle().fill(cream.opacity(0.08)).frame(height: 1) }
        .animation(.easeOut(duration: 0.2), value: hint)
    }

    private var video: some View {
        ZStack(alignment: .bottom) {
            EllipticalGradient(colors: [hex(0x3A5163), hex(0x16232D), hex(0x0C141A)], center: UnitPoint(x: 0.5, y: 0.25),
                               startRadiusFraction: 0, endRadiusFraction: 0.85)
            Text(T("ÖRNEK VİDEO", "SAMPLE VIDEO") + " · " + model.languageName).font(.system(size: 11, weight: .semibold)).tracking(0.8)
                .foregroundStyle(cream.opacity(0.45))
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading).padding(.leading, 24).padding(.top, 20)
            VStack(spacing: 0) {
                subtitle
                timeline.padding(.top, 38)
            }
            .padding(.horizontal, 24).padding(.bottom, 22)
            if model.step == 2 && !model.popupOpen { shiftKey }
            if model.step == 4 { card.transition(.opacity.combined(with: .scale(scale: 0.98))) }
            if model.step == TourModel.last { tips.transition(.opacity.combined(with: .scale(scale: 0.98))) }
        }
        .overlayPreferenceValue(WordBounds.self) { anchor in
            GeometryReader { proxy in
                if model.popupOpen, let anchor {
                    let word = proxy[anchor]
                    PopupView(model: model.popup, add: { _ in model.add() }, switchLanguage: {}, play: {}, resized: {})
                        .compositingGroup()
                        .shadow(color: .black.opacity(0.45), radius: 20, y: 12)
                        .overlay(alignment: .topTrailing) {
                            if !model.added { PulseRing(cornerRadius: 15).frame(width: 30, height: 30).padding(.top, 14).padding(.trailing, 16) }
                        }
                        .foregroundStyle(Color.primary)
                        .environment(\.colorScheme, systemScheme)
                        .fixedSize()
                        .background(GeometryReader { Color.clear.preference(key: PopupHeight.self, value: $0.size.height) })
                        // Smaller when the room above the word is less than its height.
                        .scaleEffect(popupScale(room: word.minY - 20), anchor: .bottomLeading)
                        // Just above the word, its left edge near the word's.
                        .padding(.leading, max(16, min(word.minX - 20, proxy.size.width - PopupView.width * popupScale(room: word.minY - 20) - 16)))
                        .frame(width: proxy.size.width, height: max(0, word.minY - 12), alignment: .bottomLeading)
                        .transition(.opacity.combined(with: .offset(y: 6)))
                }
            }
        }
    }

    private func popupScale(room: CGFloat) -> CGFloat {
        popupHeight > 0 ? max(0.6, min(1, room / popupHeight)) : 1
    }

    /// One line always, at the largest size that fits the stage.
    private var subtitle: some View {
        ViewThatFits(in: .horizontal) {
            ForEach([28, 24, 20, 17, 14], id: \.self) { subtitleLine(size: CGFloat($0)) }
        }
    }

    private func subtitleLine(size: CGFloat) -> some View {
        let lit = model.hovered && model.step >= 1
        return HStack(spacing: 0) {
            Text(model.sample.before)
            Text(model.sample.word)
                .padding(.horizontal, 2)
                .background(RoundedRectangle(cornerRadius: 4).fill(Brand.amber.opacity(lit ? 0.35 : 0)))
                .overlay(RoundedRectangle(cornerRadius: 4)
                    .strokeBorder(Brand.amber.opacity(model.step >= 1 ? 0.8 : 0), style: StrokeStyle(lineWidth: 1, dash: lit ? [] : [4, 3])))
                .anchorPreference(key: WordBounds.self, value: .bounds) { $0 }
                .onHover { inside in if inside { pointedAt() } }
                // A click counts too (hover needs the window in front).
                .onTapGesture { pointedAt() }
            Text(model.sample.after)
        }
        .lineLimit(1).fixedSize()
        .font(.system(size: size, weight: .medium)).kerning(-0.3)
        .shadow(color: .black.opacity(0.6), radius: 1.5, y: 1)
        .padding(.horizontal, size - 4).padding(.vertical, size * 0.43)
        .background(RoundedRectangle(cornerRadius: 12).fill(.black.opacity(0.5)))
    }

    private func pointedAt() {
        guard model.step >= 1, !model.hovered else { return }
        withAnimation(.easeOut(duration: 0.2)) { model.hovered = true }
    }

    private var timeline: some View {
        HStack(spacing: 12) {
            Text("12:41")
            GeometryReader { proxy in
                Capsule().fill(cream.opacity(0.18))
                    .overlay(alignment: .leading) { Capsule().fill(Brand.amber).frame(width: proxy.size.width * 0.34) }
            }
            .frame(height: 4)
            Text("36:20")
        }
        .font(.system(size: 11)).foregroundStyle(cream.opacity(0.6))
    }

    private var shiftKey: some View {
        Button(action: model.shiftTapped) {
            Text("⇧ Shift").font(.system(size: 15, weight: .semibold)).foregroundStyle(ink)
                .padding(.horizontal, 22).frame(height: 44)
                .background(RoundedRectangle(cornerRadius: 10).fill(cream))
                .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(cream.opacity(0.4)))
                .background(PulseRing(cornerRadius: 10))
        }
        .buttonStyle(.plain)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
        .padding(.trailing, 24).padding(.bottom, 150)
        .transition(.opacity)
    }

    // MARK: step 4 · the card

    private var card: some View {
        ZStack {
            ink.opacity(0.7)
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("ANKI · " + model.languageName)
                    Spacer()
                    Text(Settings.shared.pairs.first { $0.source == model.source }?.deck ?? Languages.defaultDeck(model.source))
                }
                .font(.system(size: 11, weight: .semibold)).tracking(0.4).foregroundStyle(Brand.amberText)
                Text(model.entry?.word ?? model.sample.word).font(.system(size: 34, weight: .semibold)).kerning(-0.7)
                if let pos = model.entry?.pos, !pos.isEmpty {
                    Text(pos).font(.system(size: 13)).foregroundStyle(Brand.amberText)
                }
                Divider().overlay(ink.opacity(0.15))
                (Text(model.sample.before) + Text(model.sample.word).bold() + Text(model.sample.after))
                    .font(.system(size: 15)).lineSpacing(3)
                if let sense = model.entry?.senses.first {
                    Text(PopupView.sense(sense)).font(.system(size: 14)).foregroundStyle(ink.opacity(0.75)).lineLimit(2)
                }
                if settings.videoAudio || settings.pictureEnabled {
                    HStack(spacing: 8) {
                        if settings.videoAudio {
                            Label(T("cümle sesi", "sentence audio"), systemImage: "play.fill")
                                .font(.system(size: 12)).foregroundStyle(cream)
                                .padding(.horizontal, 10).frame(height: 26)
                                .background(Capsule().fill(ink))
                        }
                        if settings.pictureEnabled {
                            Label(T("ekran görüntüsü", "screenshot"), systemImage: "photo")
                                .font(.system(size: 12)).foregroundStyle(ink.opacity(0.6))
                        }
                    }
                }
            }
            .foregroundStyle(ink)
            .padding(22).frame(width: 380, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 12).fill(cream))
            .shadow(color: .black.opacity(0.5), radius: 30, y: 20)
            .environment(\.colorScheme, .light)
            .animation(.easeOut(duration: 0.2), value: settings.pictureEnabled)
            .animation(.easeOut(duration: 0.2), value: settings.videoAudio)
        }
    }

    // MARK: step 5 · shortcuts

    private var tips: some View {
        let rows: [(String, String, String)] = [
            (settings.shiftLookup ? "⇧" : "—", T("Ekrandan arama", "Look up on screen"),
             T("Shift’e tek başına dokun; imlecin altındaki kelime açılır.", "Tap Shift on its own; the word under the pointer opens.")),
            (settings.safariKey.label, T("Safari seçimi", "Safari selection"),
             T("Safari’de seçtiğin kelime cümlesi ve sayfa bağlantısıyla eklenir.", "The word you select in Safari is added with its sentence and the page link.")),
            (model.pairLabel, T("Dil çifti", "Language pair"),
             T("Penceredeki etikete tıklayınca sıradaki dil çiftine geçer.", "Click the label in the window to switch to the next language pair.")),
        ]
        return ZStack {
            ink.opacity(0.9)
            VStack(spacing: 12) {
                ForEach(rows, id: \.1) { key, title, detail in
                    HStack(spacing: 14) {
                        Text(key).font(.system(size: 13, weight: .semibold)).foregroundStyle(ink)
                            .padding(.horizontal, 10).frame(minWidth: 64, minHeight: 30)
                            .background(RoundedRectangle(cornerRadius: 8).fill(cream))
                        VStack(alignment: .leading, spacing: 2) {
                            Text(title).font(.system(size: 15, weight: .semibold))
                            Text(detail).font(.system(size: 13)).foregroundStyle(cream.opacity(0.7))
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 16).padding(.vertical, 14)
                    .background(RoundedRectangle(cornerRadius: 12).fill(hex(0x1A252D)))
                    .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(cream.opacity(0.12)))
                }
            }
            .frame(width: 440)
        }
    }
}

private struct PopupHeight: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

/// Where the sample word is, so the popup opens next to it.
private struct WordBounds: PreferenceKey {
    static var defaultValue: Anchor<CGRect>?
    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) { value = value ?? nextValue() }
}

/// An amber ring that grows and fades, over and over: "press here".
private struct PulseRing: View {
    let cornerRadius: CGFloat
    @State private var out = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        RoundedRectangle(cornerRadius: cornerRadius + (out ? 8 : 0))
            .strokeBorder(Brand.amber.opacity(out ? 0 : 0.7), lineWidth: 3)
            .padding(out ? -8 : -1)
            .allowsHitTesting(false)
            .onAppear {
                guard !reduceMotion else { return }
                withAnimation(.easeOut(duration: 1.6).repeatForever(autoreverses: false)) { out = true }
            }
    }
}
