import AppKit
import ApplicationServices
import ServiceManagement
import SwiftUI

/// Settings: three tabs (Genel · Diller · Kart), each with its own closed
/// "Advanced settings" at the bottom; macOS toolbar style.
final class SettingsWindow {
    static let shared = SettingsWindow()
    private var window: NSWindow?
    private var tabs: NSTabViewController?

    func select(_ index: Int) { tabs?.selectedTabViewItemIndex = index }

    func show() {
        if window == nil {
            let tabs = SettingsTabs()
            self.tabs = tabs
            tabs.tabStyle = .toolbar
            func add<V: View>(_ title: String, _ symbol: String, _ view: V) {
                let host = NSHostingController(rootView: FittingScroll { view })
                host.sizingOptions = .preferredContentSize
                host.title = title
                let item = NSTabViewItem(viewController: host)
                item.label = title
                item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: title)
                tabs.addTabViewItem(item)
            }
            add(T("Genel", "General"), "gearshape", GeneralTab())
            add(T("Diller", "Languages"), "globe", LanguagesTab())
            add(T("Kart", "Card"), "rectangle.on.rectangle", CardTab())
            NotificationCenter.default.addObserver(forName: Settings.languageChanged, object: nil, queue: .main) { _ in
                let titles = [T("Genel", "General"), T("Diller", "Languages"), T("Kart", "Card")]
                for (item, title) in zip(tabs.tabViewItems, titles) {
                    item.label = title
                    item.viewController?.title = title
                }
                tabs.view.window?.title = titles[tabs.selectedTabViewItemIndex]
            }
            let window = NSWindow(contentViewController: tabs)
            window.styleMask = [.titled, .closable, .miniaturizable]
            window.toolbarStyle = .preference
            window.isReleasedWhenClosed = false
            self.window = window
        }
        window?.centerWhenShown()
        if let window { DockIcon.show(window) }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }
}

/// Tabs that also follow their page's height after it changes (an
/// "Advanced settings" section opening), not only when switching tabs.
final class SettingsTabs: NSTabViewController {
    override func preferredContentSizeDidChange(for viewController: NSViewController) {
        super.preferredContentSizeDidChange(for: viewController)
        guard let window = view.window, selectedTabViewItemIndex >= 0,
              tabViewItems[selectedTabViewItemIndex].viewController === viewController else { return }
        let size = viewController.preferredContentSize
        guard size.height > 0, abs(size.height - window.contentLayoutRect.height) > 1 else { return }
        var frame = window.frameRect(forContentRect: NSRect(origin: .zero, size: NSSize(width: window.contentLayoutRect.width, height: size.height)))
        frame.origin.x = window.frame.minX
        frame.origin.y = window.frame.maxY - frame.height   // keep the top edge where it is
        if let screen = window.screen?.visibleFrame, frame.minY < screen.minY { frame.origin.y = screen.minY }
        window.setFrame(frame, display: true, animate: true)
    }
}

private struct PageHeight: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

/// A settings page at its full height, or as high as the screen allows and
/// scrolling beyond that.
struct FittingScroll<Content: View>: View {
    @ViewBuilder var content: Content
    @State private var height: CGFloat = 0

    private var maxHeight: CGFloat { (NSScreen.main?.visibleFrame.height ?? 800) - 90 }

    var body: some View {
        ScrollView {
            content.background(GeometryReader { Color.clear.preference(key: PageHeight.self, value: $0.size.height) })
        }
        .scrollBounceBehavior(.basedOnSize)
        .frame(width: tabWidth, height: height == 0 ? nil : min(height, maxHeight))
        .onPreferenceChange(PageHeight.self) { height = $0 }
    }
}

/// Permission state, refreshed every 2 s while a tab is open.
final class PermissionState: ObservableObject {
    static let shared = PermissionState()
    @Published var screen = CGPreflightScreenCaptureAccess()
    @Published var accessibility = AXIsProcessTrusted()
    @Published var failures = HotkeyManager.shared.failures
    private var timer: Timer?

    private init() {
        timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in self?.refresh() }
    }

    func refresh() {
        let screen = CGPreflightScreenCaptureAccess(), accessibility = AXIsProcessTrusted()
        if screen != self.screen { self.screen = screen }
        if accessibility != self.accessibility { self.accessibility = accessibility }
        if failures != HotkeyManager.shared.failures { failures = HotkeyManager.shared.failures }
    }
}

private let tabWidth: CGFloat = 520

/// "Advanced settings" at the bottom of a tab: closed until clicked, for
/// the settings few people need.
struct MoreSettings<Content: View>: View {
    @ViewBuilder var content: Content
    #if ADIT_TEST
    @State private var open = CommandLine.arguments.contains("--open-more")
    #else
    @State private var open = false
    #endif

    var body: some View {
        Section {
            Button { withAnimation(.easeOut(duration: 0.15)) { open.toggle() } } label: {
                HStack {
                    Text(T("Gelişmiş ayarlar", "Advanced settings"))
                    Spacer()
                    Image(systemName: "chevron.right").font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .rotationEffect(.degrees(open ? 90 : 0))
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if open { content }
        }
    }
}

// MARK: - Genel

struct GeneralTab: View {
    @ObservedObject var settings = Settings.shared
    @ObservedObject var permissions = PermissionState.shared
    @State private var launchAtLogin = SMAppService.mainApp.status == .enabled

    var body: some View {
        Form {
            Section {
                Picker(T("Uygulama dili", "App language"), selection: $settings.appLanguage) {
                    ForEach(UILanguage.all, id: \.0) { Text($0.1).tag($0.0) }
                }
            }
            Section(T("Kısayollar", "Shortcuts")) {
                LabeledContent {
                    Text("⇧ Shift").font(.system(size: 13, weight: .semibold))
                        .padding(.horizontal, 10).frame(height: 24)
                        .background(Capsule().fill(Color.primary.opacity(0.07)))
                } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(T("Açılır sözlük", "Popup dictionary"))
                        Text(T("Kelimenin üstünde Shift’e tek başına bas.", "Press Shift alone over a word."))
                            .font(.caption).foregroundStyle(.secondary)
                        if !permissions.accessibility {
                            HStack(spacing: 4) {
                                Image(systemName: "exclamationmark.triangle")
                                Text(T("Erişilebilirlik izni gerekiyor ·", "Needs Accessibility permission ·"))
                                Button(T("İzin ver", "Allow"), action: Permissions.requestAccessibility)
                                    .buttonStyle(.plain).fontWeight(.semibold)
                            }
                            .font(.caption).foregroundStyle(Brand.amberText)
                        }
                    }
                }
                LabeledContent {
                    KeyRecorder(hotkey: $settings.safariKey)
                } label: {
                    RowTitle(title: T("Safari’de seçili kelimeyi ekle", "Add the word selected in Safari"), detail: T("Seçimi doğrudan Anki’ye gönderir.", "Sends the selection straight to Anki."))
                }
                if !permissions.failures.isEmpty {
                    Label(T("Başka bir uygulama kullanıyor: ", "Used by another app: ") + "\(permissions.failures.joined(separator: ", "))",
                          systemImage: "exclamationmark.triangle")
                        .font(.callout).foregroundStyle(.red)
                }
            }
            Section(T("Başlangıç", "Startup")) {
                Toggle(T("Oturum açılınca başlat", "Open at login"), isOn: $launchAtLogin)
                    .onChange(of: launchAtLogin) { _, enabled in
                        do {
                            if enabled { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
                        } catch {
                            launchAtLogin = SMAppService.mainApp.status == .enabled
                        }
                    }
            }
            Section(T("İzinler", "Permissions")) {
                PermissionRows()
            }
            MoreSettings {
                Toggle(isOn: $settings.shiftLookup) {
                    RowTitle(title: T("Shift ile ara", "Look up with Shift"),
                             detail: T("Kapalıyken açılır sözlüğü Adit menüsünden açarsın.", "When off, open the popup dictionary from Adit’s menu."))
                }
                AnkiStatusRow()
                LabeledContent {
                    Button(T("Yeniden çalıştır…", "Run again…")) { SetupWindow.shared.show() }
                } label: {
                    RowTitle(title: T("Kurulum yardımcısı", "Setup assistant"), detail: T("Eksik bir şey olursa adımları yeniden gösterir.", "Shows the steps again if something is missing."))
                }
                LabeledContent {
                    Button(T("Göster", "Show")) { NSWorkspace.shared.open(Adit.runsLog) }
                } label: {
                    RowTitle(title: T("Çalışma kaydı", "Log"), detail: T("Bir şey ters giderse ne olduğunu yazar.", "Says what happened when something goes wrong."))
                }
                LabeledContent {
                    Button(T("Finder’da göster", "Show in Finder")) { NSWorkspace.shared.activateFileViewerSelecting([Adit.support]) }
                } label: {
                    RowTitle(title: T("Adit klasörü", "Adit folder"), detail: T("Ayarlar, sözlük verisi ve Python burada.", "Settings, dictionary data and Python live here."))
                }
            }
        }
        .formStyle(.grouped)
        .toggleStyle(AmberSwitch())
        .scrollDisabled(true)
        .frame(width: tabWidth)
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// Click, then press the new shortcut (Esc cancels).
struct KeyRecorder: View {
    @Binding var hotkey: Hotkey
    @ObservedObject private var settings = Settings.shared
    @State private var recording = false

    var body: some View {
        Button {
            recording = true
            HotkeyManager.record { new in
                if let new { hotkey = new }
                recording = false
            }
        } label: {
            HStack(spacing: 8) {
                Text(recording ? T("Tuşlara bas…", "Press keys…") : hotkey.label)
                    .font(.system(size: 13, weight: .semibold)).kerning(recording ? 0 : 1)
                Image(systemName: recording ? "record.circle" : "pencil")
                    .font(.system(size: 10)).foregroundStyle(.secondary)
            }
            .frame(minWidth: 64)
        }
        .buttonBorderShape(.capsule)
        .disabled(recording)
        .help(T("Tıkla, sonra yeni kısayola bas (Esc vazgeçer)", "Click, then press the new shortcut (Esc cancels)"))
    }
}

// MARK: - Diller

struct LanguagesTab: View {
    @ObservedObject var settings = Settings.shared
    @ObservedObject var wiktionary = Wiktionary.shared
    @State private var decks: [String] = []
    @State private var options: [LanguagePair] = []
    @State private var installed: Set<String> = []

    var body: some View {
        Form {
            Section {
                if settings.pairs.isEmpty {
                    Text(T("Henüz dil yok. Öğrendiğin dili ekle.", "No languages yet. Add the one you are learning.")).foregroundStyle(.secondary)
                }
                ForEach($settings.pairs) { $pair in
                    PairRow(pair: $pair, decks: decks, installed: installed) {
                        settings.pairs.removeAll { $0.id == pair.id }
                        if settings.language == pair.id { settings.language = "auto" }
                    }
                }
            } header: {
                Text(T("Dil çiftleri", "Language pairs"))
            } footer: {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 14) {
                        Menu {
                            let available = options.filter { option in
                                !settings.pairs.contains { $0.source == option.source && $0.target == option.target }
                            }
                            let sources = Array(Set(available.map(\.source)))
                                .sorted { Languages.name($0).localizedCompare(Languages.name($1)) == .orderedAscending }
                            ForEach(sources, id: \.self) { source in
                                Menu(Languages.name(source)) {
                                    ForEach(available.filter { $0.source == source }) { option in
                                        Button("→ " + Languages.name(option.target)
                                               + (option.target == source ? " " + T("(tek dilli)", "(monolingual)") : "")) {
                                            settings.pairs.append(option)
                                            if option.wiktionary { wiktionary.download(option) }
                                        }
                                    }
                                }
                            }
                        } label: {
                            Label(T("Dil çifti ekle", "Add language pair"), systemImage: "plus")
                        }
                        .fixedSize()
                    }
                    Text(LocalizedStringKey(T("**Apple** macOS sözlüğünü kullanır. **Wiktionary** kalıplar ve fiil çekimleri için ayrıntılı, çevrimdışı veridir; açınca indirilir. İkisi açıksa birlikte kullanılır.", "**Apple** uses the macOS dictionary. **Wiktionary** is detailed offline data for phrases and verb forms; it downloads when you turn it on. With both on, both are used.")))
                        .font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.top, 4)
            }
            MoreSettings {
                Picker(selection: $settings.language) {
                    Text(T("Otomatik", "Automatic")).tag("auto")
                    ForEach(settings.pairs) { Text($0.title).tag($0.id) }
                } label: {
                    RowTitle(title: T("Aranan dil", "Lookup language"), detail: T("“Otomatik”, kelimenin dilini kendisi bulur.", "“Automatic” detects the word’s language."))
                }
            }
        }
        .formStyle(.grouped)
        .toggleStyle(AmberSwitch())
        .scrollDisabled(true)
        .frame(width: tabWidth)
        .fixedSize(horizontal: false, vertical: true)
        .task {
            decks = await Task.detached { (SetupModel.anki("deckNames") as? [String] ?? []).sorted() }.value
            let found = await Task.detached { () -> ([String], [LanguagePair]) in
                let installed = Languages.installedDictionaries()
                return (installed, Languages.options(installed: installed))
            }.value
            installed = Set(found.0)
            options = found.1
            for pair in settings.pairs where pair.wiktionary { wiktionary.fetchSize(pair) }
        }
    }
}

/// One language pair on one line: title and deck, source chips, more menu.
struct PairRow: View {
    @Binding var pair: LanguagePair
    let decks: [String]
    let installed: Set<String>
    let remove: () -> Void
    @ObservedObject var wiktionary = Wiktionary.shared

    var body: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(pair.title).fontWeight(.medium)
                HStack(spacing: 3) {
                    Text(T("Deste:", "Deck:"))
                    Menu(pair.deck) {
                        ForEach(Array(Set(decks + [pair.deck])).sorted(), id: \.self) { deck in
                            Button(deck) { pair.deck = deck }
                        }
                        Divider()
                        Button(T("Yeni deste…", "New deck…")) { newDeck() }
                    }
                    .menuStyle(.borderlessButton).fixedSize()
                }
                .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            let missing = installed.isEmpty ? [] : Languages.missingDictionaries(pair, installed: installed)
            SourceChip(on: pair.apple && pair.dictionary != nil && missing.isEmpty) {
                guard pair.dictionary != nil else { return }
                if !missing.isEmpty {
                    DictionaryApp.turnOn(missing)
                    return
                }
                pair.apple.toggle()
                if !pair.apple && !pair.wiktionary { pair.wiktionary = true }
            } label: {
                if missing.isEmpty { Text("Apple") }
                else { Label("Apple", systemImage: "exclamationmark.triangle").labelStyle(.titleAndIcon) }
            }
                .disabled(pair.dictionary == nil)
                .help(missing.isEmpty
                      ? (pair.dictionary.map { "macOS: " + Languages.dictionaryName($0) } ?? T("Bu dil için Apple sözlüğü yok", "No Apple dictionary for this language"))
                      : T("“{name}” kapalı. Tıkla: Sözlük ayarlarında açılır.",
                          "“{name}” is off. Click to turn it on in Dictionary settings.")
                        .replacingOccurrences(of: "{name}", with: missing.map(Languages.dictionaryName).joined(separator: ", ")))
            wiktionaryChip
            Menu {
                if pair.wiktionary, wiktionary.state(pair) == .missing {
                    Button(T("Wiktionary verisini indir", "Download Wiktionary data")) { wiktionary.download(pair) }
                }
                Button(T("Kaldır", "Remove"), role: .destructive, action: remove)
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            .foregroundStyle(.secondary)
        }
        .padding(.vertical, 2)
    }

    /// Asks for a name and creates the deck in Anki right away (or with the first card).
    private func newDeck() {
        let alert = NSAlert()
        alert.messageText = T("Yeni deste", "New deck")
        alert.informativeText = T("Bu dilin kartları bu desteye eklenir. Alt deste için iki nokta üst üste kullan: Adit::İtalyanca",
                                  "Cards for this language go into this deck. For a subdeck use two colons: Adit::Italian")
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
        field.stringValue = Languages.defaultDeck(pair.source)
        alert.accessoryView = field
        alert.addButton(withTitle: T("Oluştur", "Create"))
        alert.addButton(withTitle: T("Vazgeç", "Cancel"))
        alert.window.initialFirstResponder = field
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let name = field.stringValue.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { return }
        pair.deck = name
        DispatchQueue.global(qos: .userInitiated).async { SetupModel.ensureAnki(decks: [name]) }
    }

    @ViewBuilder
    private var wiktionaryChip: some View {
        let state = wiktionary.state(pair)
        switch state {
        case .downloading, .preparing, .queued:
            VStack(alignment: .leading, spacing: 2) {
                HStack {
                    Text("Wiktionary")
                    Spacer()
                    if case .downloading(let p) = state { Text(T("%{n}", "{n}%").replacingOccurrences(of: "{n}", with: "\(Int(p * 100))")) }
                    else { Text(state == .queued ? T("sırada", "queued") : T("hazırlanıyor", "preparing")) }
                }
                .font(.system(size: 11, weight: .semibold))
                if case .downloading(let p) = state { ProgressView(value: p).progressViewStyle(.linear).controlSize(.mini) }
                else { ProgressView().progressViewStyle(.linear).controlSize(.mini) }
            }
            .foregroundStyle(Brand.amberText)
            .padding(.horizontal, 9).padding(.vertical, 3)
            .frame(width: 124)
            .background(Capsule().fill(Brand.tint))
            .overlay(Capsule().strokeBorder(Brand.amber))
        default:
            let on = pair.wiktionary && state == .ready
            SourceChip(on: on) {
                if on {
                    pair.wiktionary = false
                    if !pair.apple && pair.dictionary != nil { pair.apple = true }
                } else if state != .unavailable {
                    pair.wiktionary = true
                    wiktionary.download(pair)
                }
            } label: {
                if state == .unavailable {
                    Text(T("Wiktionary yok", "No Wiktionary"))
                } else if !on, let size = wiktionary.sizeText(pair) {
                    Text("Wiktionary · \(size)")
                } else {
                    Text("Wiktionary")
                }
            }
            .disabled(state == .unavailable)
            .help(state == .unavailable ? T("Bu dil çifti için Wiktionary verisi yok", "No Wiktionary data for this language pair") : on ? T("Wiktionary açık", "Wiktionary on") : T("Tıkla: indir ve aç", "Click: download and turn on"))
        }
    }
}

// MARK: - Kart

struct CardTab: View {
    @ObservedObject var settings = Settings.shared

    var body: some View {
        Form {
            Section(T("Ekran görüntüsü", "Screenshot")) {
                Toggle(isOn: $settings.pictureEnabled) {
                    RowTitle(title: T("Karta ekran görüntüsü ekle", "Add a screenshot to the card"), detail: T("Videodan eklenen kartlara kelimenin göründüğü kare kaydedilir.", "Cards from a video get the frame where the word appeared."))
                }
            }
            Section {
                Toggle(isOn: $settings.videoAudio) {
                    RowTitle(title: T("Videodan cümle sesini kaydet", "Record the sentence audio from videos"),
                             detail: T("Shift’e bastığın anda az önce konuşulan cümle karta eklenir.",
                                       "When you press Shift, the line just spoken is added to the card."))
                }
                Toggle(isOn: $settings.wordAudio) {
                    RowTitle(title: T("Kelimeyi bilgisayar sesiyle oku", "Read the word with the Mac’s voice"),
                             detail: T("Kartın arka yüzü açılınca kelime seslendirilir.",
                                       "The word is spoken when the back of the card opens."))
                }
            } header: {
                Text(T("Ses", "Audio"))
            } footer: {
                Text(T("Adit, Mac’in çaldığı sesin son 30 saniyesini yalnızca bellekte tutar; diske yalnızca karta eklenen cümle yazılır. Açıkken macOS menü çubuğunda ekran kaydı simgesi görünür.",
                       "Adit keeps only the last 30 seconds of your Mac’s sound, in memory; only the sentence added to a card is saved. While this is on, macOS shows its screen-recording indicator in the menu bar.")
                     + " " + T("Cümle sesi kartta kendiliğinden çalmaz, oynat düğmesine dokununca çalar. Kelime sesi için o dilin Mac sesi gerekir (Sistem Ayarları ▸ Erişilebilirlik ▸ Seslendirilmiş İçerik).",
                               "On the card the sentence audio does not play by itself; tap its play button. The word needs a Mac voice for its language (System Settings ▸ Accessibility ▸ Spoken Content)."))
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Section(T("Bildirim", "Notification")) {
                Toggle(T("Eklenince bildirim göster", "Show a notification when added"), isOn: $settings.notify)
            }
            MoreSettings {
                LabeledContent {
                    HStack(spacing: 6) {
                        Text(T("{n} kelime", "{n} words").replacingOccurrences(of: "{n}", with: "\(settings.maxWords)")).monospacedDigit()
                        Stepper("", value: $settings.maxWords, in: 8...60, step: 2).labelsHidden()
                    }
                } label: {
                    RowTitle(title: T("Cümle uzunluğu", "Sentence length"),
                             detail: T("Karttaki cümle en fazla bu kadar kelime olur.", "The sentence on the card has at most this many words."))
                }
                Group {
                    LabeledContent(T("Ekran görüntüsü genişliği", "Screenshot width")) {
                        HStack {
                            Slider(value: Binding(get: { settings.pictureWidth },
                                                  set: { settings.pictureWidth = ($0 / 80).rounded() * 80 }),
                                   in: 480...1280).tint(Brand.amber)
                            Text("\(Int(settings.pictureWidth)) px").monospacedDigit().foregroundStyle(.secondary)
                                .frame(width: 64, alignment: .trailing)
                        }
                    }
                    LabeledContent(T("Ekran görüntüsü kalitesi", "Screenshot quality")) {
                        HStack {
                            Slider(value: Binding(get: { settings.pictureQuality },
                                                  set: { settings.pictureQuality = ($0 / 0.05).rounded() * 0.05 }),
                                   in: 0.3...0.9).tint(Brand.amber)
                            Text(T("%{n}", "{n}%").replacingOccurrences(of: "{n}", with: "\(Int((settings.pictureQuality * 100).rounded()))")).monospacedDigit().foregroundStyle(.secondary)
                                .frame(width: 64, alignment: .trailing)
                        }
                    }
                    LabeledContent(T("Tahmini boyut", "Estimated size")) {
                        Text("≈ \(estimatedKB) KB").monospacedDigit()
                    }
                    .foregroundStyle(.secondary)
                }
                .disabled(!settings.pictureEnabled)
                Picker(selection: $settings.cardMode) {
                    Text(T("Otomatik", "Automatic")).tag("auto")
                    Text(T("Her zaman video", "Always video")).tag("video")
                    Text(T("Her zaman okuma", "Always reading")).tag("reading")
                } label: {
                    RowTitle(title: T("Kart türü", "Card type"),
                             detail: T("Video kartında ekran görüntüsü ve cümle sesi olur; okuma kartında sayfa bağlantısı.",
                                       "Video cards get a screenshot and the sentence audio; reading cards get the page link."))
                }
                VideoAppsRow(settings: settings)
                    .disabled(settings.cardMode != "auto")
            }
        }
        .formStyle(.grouped)
        .toggleStyle(AmberSwitch())
        .scrollDisabled(true)
        .frame(width: tabWidth)
        .fixedSize(horizontal: false, vertical: true)
    }

    /// Rough size of a 16:9 JPEG at this width and quality (measured on video frames).
    private var estimatedKB: Int {
        let pixels = settings.pictureWidth * settings.pictureWidth * 9 / 16
        return Int(pixels * (0.03 + 0.11 * settings.pictureQuality) / 1024)
    }
}

// MARK: - Shared rows

/// Screen Recording and Accessibility, with "Allow" when missing.
struct PermissionRows: View {
    @ObservedObject var permissions = PermissionState.shared

    var body: some View {
        LabeledContent {
            permission(permissions.screen, action: Permissions.requestScreen)
        } label: {
            RowTitle(title: T("Ekran kaydı", "Screen Recording"), detail: T("Kelimeyi ekrandan okumak için. Ekran görüntüsü ve cümle sesi de bunu kullanır.", "To read the word from the screen. Screenshots and sentence audio use it too."))
        }
        LabeledContent {
            permission(permissions.accessibility, action: Permissions.requestAccessibility)
        } label: {
            RowTitle(title: T("Erişilebilirlik", "Accessibility"), detail: T("Shift ile arama için.", "For looking up with Shift."))
        }
    }

    @ViewBuilder
    private func permission(_ granted: Bool, action: @escaping () -> Void) -> some View {
        if granted {
            StatusPill(text: T("Verildi", "Granted"), icon: "checkmark")
        } else {
            HStack(spacing: 8) {
                StatusPill(text: T("Verilmedi", "Not granted"), kind: .muted)
                Button(T("İzin ver", "Allow"), action: action)
            }
        }
    }
}

/// Whether Anki answers, with a refresh button.
struct AnkiStatusRow: View {
    @State private var connected: Bool?

    var body: some View {
        LabeledContent {
            HStack(spacing: 8) {
                switch connected {
                case .some(true): StatusPill(text: T("Bağlı", "Connected"), icon: "checkmark")
                case .some(false): StatusPill(text: T("Anki kapalı", "Anki is closed"), kind: .warn)
                case .none: ProgressView().controlSize(.small)
                }
                Button(T("Yenile", "Refresh")) { Task { await refresh() } }
            }
        } label: {
            RowTitle(title: T("Anki bağlantısı", "Anki connection"), detail: T("Kartların eklendiği Anki bağlantısı.", "The Anki connection cards are added through."))
        }
        .task { await refresh() }
    }

    private func refresh() async {
        connected = nil
        connected = await Task.detached { SetupModel.anki("version") != nil }.value
    }
}

/// "Video apps": the installed apps whose windows count as video, with their
/// icons; one can be removed or another .app added. Browsers are not listed:
/// there the page itself is checked for a video.
struct VideoAppsRow: View {
    @ObservedObject var settings: Settings

    private var installed: [(id: String, name: String, icon: NSImage)] {
        settings.videoApps.compactMap { id in
            guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) else { return nil }
            return (id, FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: ""),
                    NSWorkspace.shared.icon(forFile: url.path))
        }
        .sorted { $0.name.localizedCompare($1.name) == .orderedAscending }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                RowTitle(title: T("Video uygulamaları", "Video apps"),
                         detail: T("Bunlarda okunan kelimeler video kartı olur. Tarayıcılarda sayfadaki video kendiliğinden algılanır.",
                                   "Words read in these become video cards. In browsers, a video on the page is detected by itself."))
                Spacer()
                Button(T("Ekle…", "Add…"), action: add)
            }
            ForEach(installed, id: \.id) { app in
                HStack(spacing: 8) {
                    Image(nsImage: app.icon).resizable().frame(width: 18, height: 18)
                    Text(app.name)
                    Spacer()
                    Button {
                        settings.videoApps.removeAll { $0 == app.id }
                    } label: {
                        Image(systemName: "minus.circle").foregroundStyle(.secondary)
                    }
                    .buttonStyle(.borderless)
                    .help(T("Listeden çıkar", "Remove from the list"))
                }
            }
        }
    }

    private func add() {
        let panel = NSOpenPanel()
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.allowedContentTypes = [.application]
        panel.allowsMultipleSelection = true
        panel.prompt = T("Ekle", "Add")
        guard panel.runModal() == .OK else { return }
        for url in panel.urls {
            if let id = Bundle(url: url)?.bundleIdentifier, !settings.videoApps.contains(id) { settings.videoApps.append(id) }
        }
    }
}

/// The system switch in the brand colour (only switches; buttons stay neutral).
struct AmberSwitch: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        Toggle(isOn: configuration.$isOn) { configuration.label }
            .toggleStyle(.switch).tint(Brand.amber)
    }
}
