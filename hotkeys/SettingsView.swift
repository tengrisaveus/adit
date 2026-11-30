import AppKit
import ApplicationServices
import ServiceManagement
import SwiftUI

/// The settings window: shortcuts, popup, card, Anki, permissions.
struct SettingsView: View {
    @ObservedObject var settings = Settings.shared
    @State private var decks: [String] = []
    @State private var ankiStatus = "…"
    @State private var screenAllowed = CGPreflightScreenCaptureAccess()
    @State private var accessibilityAllowed = AXIsProcessTrusted()
    @State private var launchAtLogin = SMAppService.mainApp.status == .enabled
    @State private var failures = HotkeyManager.shared.failures

    var body: some View {
        Form {
            Section("Kısayollar") {
                LabeledContent("Açılır sözlük") { KeyRecorder(hotkey: $settings.lookupKey) }
                Toggle("Shift'e tek başına basınca da ara", isOn: $settings.shiftLookup)
                if settings.shiftLookup && !accessibilityAllowed {
                    permissionRow("Shift için Erişilebilirlik izni gerekiyor.", button: "İzin ver") {
                        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
                        _ = AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
                    }
                }
                LabeledContent("Safari seçimi → İtalyanca") { KeyRecorder(hotkey: $settings.italianKey) }
                LabeledContent("Safari seçimi → İngilizce") { KeyRecorder(hotkey: $settings.englishKey) }
                if !failures.isEmpty {
                    Text("Başka bir uygulama kullanıyor: \(failures.joined(separator: ", "))")
                        .foregroundStyle(.red).font(.callout)
                }
            }

            Section("Açılır sözlük") {
                Picker("Dil", selection: $settings.language) {
                    Text("Otomatik (cümleden)").tag("auto")
                    Text("İtalyanca").tag("it")
                    Text("İngilizce").tag("en")
                }
            }

            Section("Kart") {
                Toggle("Ekran görüntüsü ekle", isOn: $settings.pictureEnabled)
                if settings.pictureEnabled {
                    LabeledContent("Genişlik") {
                        HStack {
                            Slider(value: $settings.pictureWidth, in: 480...1280, step: 80)
                            Text("\(Int(settings.pictureWidth)) px").monospacedDigit().frame(width: 64, alignment: .trailing)
                        }
                    }
                    LabeledContent("Kalite") {
                        HStack {
                            Slider(value: $settings.pictureQuality, in: 0.3...0.9, step: 0.05)
                            Text("%\(Int(settings.pictureQuality * 100))").monospacedDigit().frame(width: 64, alignment: .trailing)
                        }
                    }
                    Text("Tahmini boyut: ≈ \(estimatedKB) KB / görsel")
                        .font(.callout).foregroundStyle(.secondary)
                }
                Stepper("Cümle en fazla \(settings.maxWords) kelime", value: $settings.maxWords, in: 8...60, step: 2)
                Toggle("Eklenince bildirim göster", isOn: $settings.notify)
            }

            Section("Anki") {
                LabeledContent("AnkiConnect") {
                    HStack {
                        Text(ankiStatus).foregroundStyle(ankiStatus == "Bağlı" ? .green : .secondary)
                        Button("Yenile") { Task { await refreshAnki() } }
                    }
                }
                deckPicker("İtalyanca destesi", selection: $settings.italianDeck)
                deckPicker("İngilizce destesi", selection: $settings.englishDeck)
            }

            Section("İzinler ve başlangıç") {
                statusRow("Ekran kaydı (açılır sözlük için)", ok: screenAllowed) {
                    CGRequestScreenCaptureAccess()
                    if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
                        NSWorkspace.shared.open(url)
                    }
                }
                statusRow("Erişilebilirlik (Shift ve Esc için)", ok: accessibilityAllowed) {
                    let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
                    _ = AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
                }
                Toggle("Oturum açılınca başlat", isOn: $launchAtLogin)
                    .onChange(of: launchAtLogin) { _, enabled in
                        do {
                            if enabled { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
                        } catch {
                            launchAtLogin = SMAppService.mainApp.status == .enabled
                        }
                    }
            }
        }
        .formStyle(.grouped)
        .frame(width: 500)
        .frame(minHeight: 560)
        .task { await refreshAnki() }
        .onReceive(Timer.publish(every: 2, on: .main, in: .common).autoconnect()) { _ in
            screenAllowed = CGPreflightScreenCaptureAccess()
            accessibilityAllowed = AXIsProcessTrusted()
            failures = HotkeyManager.shared.failures
        }
    }

    /// Rough size of an 16:9 JPEG at this width and quality (measured on video frames).
    private var estimatedKB: Int {
        let pixels = settings.pictureWidth * settings.pictureWidth * 9 / 16
        return Int(pixels * (0.03 + 0.11 * settings.pictureQuality) / 1024)
    }

    private func deckPicker(_ title: String, selection: Binding<String>) -> some View {
        Picker(title, selection: selection) {
            ForEach(Array(Set(decks + [selection.wrappedValue])).sorted(), id: \.self) { Text($0).tag($0) }
        }
    }

    private func statusRow(_ title: String, ok: Bool, action: @escaping () -> Void) -> some View {
        LabeledContent(title) {
            if ok {
                Label("Verildi", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
            } else {
                Button("İzin ver", action: action)
            }
        }
    }

    private func permissionRow(_ text: String, button: String, action: @escaping () -> Void) -> some View {
        HStack {
            Text(text).font(.callout).foregroundStyle(.secondary)
            Spacer()
            Button(button, action: action)
        }
    }

    private func refreshAnki() async {
        var request = URLRequest(url: URL(string: "http://127.0.0.1:8765")!)
        request.httpMethod = "POST"
        request.httpBody = Data(#"{"action":"deckNames","version":6}"#.utf8)
        request.timeoutInterval = 3
        do {
            let (data, _) = try await URLSession.shared.data(for: request)
            let json = try JSONSerialization.jsonObject(with: data) as? [String: Any]
            decks = (json?["result"] as? [String] ?? []).sorted()
            ankiStatus = "Bağlı"
        } catch {
            ankiStatus = "Anki kapalı"
        }
    }
}

/// Click, then press the new shortcut (Esc cancels).
struct KeyRecorder: View {
    @Binding var hotkey: Hotkey
    @State private var recording = false

    var body: some View {
        HStack(spacing: 6) {
            Button(recording ? "Tuşlara bas…" : hotkey.label) {
                recording = true
                HotkeyManager.record { new in
                    if let new { hotkey = new }
                    recording = false
                }
            }
            .frame(minWidth: 110)
            .disabled(recording)
        }
    }
}

/// Window controller: one settings window, brought to the front on demand.
final class SettingsWindow {
    static let shared = SettingsWindow()
    private var window: NSWindow?

    func show() {
        if window == nil {
            let window = NSWindow(contentViewController: NSHostingController(rootView: SettingsView()))
            window.title = "Adit Ayarları"
            window.styleMask = [.titled, .closable, .miniaturizable]
            window.isReleasedWhenClosed = false
            window.center()
            self.window = window
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }
}
