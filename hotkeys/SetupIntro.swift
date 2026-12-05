import Combine
import SwiftUI

/// Setup step 2, right after the app language is chosen (design: "Kurulum 1 ·
/// Adit nedir"): what Adit is, a looping demo (point at a word, tap Shift,
/// the popup, "+", added to Anki) and three one-line benefits.
struct IntroPage: View {
    /// 0 idle · 1 pointer on the word · 2 Shift, popup · 4 "+" pressed ·
    /// 5 added · 6–8 toast · 9 fade out. One tick every 0.8 s.
    @State private var phase = 0
    @StateObject private var popup = PopupModel()
    @ObservedObject private var settings = Settings.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private let tick = Timer.publish(every: 0.8, on: .main, in: .common).autoconnect()

    /// Reduce Motion: the last frame, still.
    private var shown: Int { reduceMotion ? 6 : phase }

    var body: some View {
        VStack(spacing: 12) {
            VStack(spacing: 6) {
                Text(T("Adit nedir?", "What is Adit?")).font(.system(size: 24, weight: .semibold))
                Text(T("Ekranında rastladığın kelimeleri sözlükten bulup Anki’ye kart olarak ekleyen, menü çubuğunda çalışan küçük bir uygulama.",
                       "A small menu bar app that looks up the words you meet on screen and adds them to Anki as cards."))
                    .font(.system(size: 14)).foregroundStyle(.secondary)
                    .multilineTextAlignment(.center).frame(maxWidth: 430)
                    .fixedSize(horizontal: false, vertical: true)
            }
            stage
            benefits
        }
        .onAppear(perform: fillPopup)
        .onChange(of: settings.appLanguage) { _, _ in fillPopup() }
        .onReceive(tick) { _ in
            guard !reduceMotion else { return }
            phase = (phase + 1) % 10
            withAnimation(.easeOut(duration: 0.2)) { popup.status = phase >= 5 ? [1: .added] : [:] }
        }
    }

    private func fillPopup() {
        popup.content = .entries([
            PopupEntry(word: "all’epoca", pos: T("zarf deyimi", "adverbial phrase"), form: "", senses: []),
            PopupEntry(word: "epoca", pos: T("dişil isim", "noun, feminine"), form: "",
                       senses: [T("çağ, dönem; belirli bir tarihî süreç", "era, period; a particular stretch of history")]),
        ])
        popup.sentence = "All’<b>epoca</b> non c’era niente."
        popup.pair = "IT → EN"
        popup.video = true
        if reduceMotion { popup.status = [1: .added] }
    }

    // MARK: demo

    private var stage: some View {
        let hover = (1...8).contains(shown), open = (2...7).contains(shown), toast = (6...8).contains(shown)
        let cream = Color(nsColor: Brand.cream), ink = Color(nsColor: Brand.ink)
        return ZStack(alignment: .topLeading) {
            LinearGradient(colors: [Color(red: 0x1B / 255, green: 0x2A / 255, blue: 0x35 / 255), ink],
                           startPoint: .top, endPoint: .bottom)

            Text(T("ÖRNEK · İTALYANCA DİZİ", "EXAMPLE · ITALIAN SHOW"))
                .font(.system(size: 10)).tracking(0.4).foregroundStyle(cream.opacity(0.55))
                .offset(x: 14, y: 10)

            // The subtitle, the word lit while the pointer is on it.
            HStack(spacing: 0) {
                Text("Si vede che all’")
                Text("epoca").padding(.horizontal, 2)
                    .background(RoundedRectangle(cornerRadius: 3).fill(Brand.amber.opacity(hover ? 0.4 : 0)))
                Text(" non c’era niente.")
            }
            .font(.system(size: 19, weight: .medium)).foregroundStyle(cream)
            .frame(maxWidth: .infinity).offset(y: 30)
            .animation(.easeOut(duration: 0.25), value: hover)

            PopupView(model: popup, add: { _ in }, switchLanguage: {}, play: {}, resized: {})
                .compositingGroup()
                .shadow(color: .black.opacity(0.5), radius: 16, y: 12)
                .scaleEffect(0.72, anchor: .topLeading)
                .offset(x: 200, y: 54 + (open ? 0 : 6))
                .opacity(open ? 1 : 0)
                .allowsHitTesting(false)
                .animation(.easeOut(duration: 0.25), value: open)

            Pointer()
                .fill(.white)
                .overlay(Pointer().stroke(ink, lineWidth: 1.2))
                .frame(width: 16, height: 22)
                .shadow(color: .black.opacity(0.5), radius: 1, y: 1)
                .offset(x: hover ? 240 : 330, y: hover ? 40 : 100)
                .opacity(hover ? 1 : 0)
                .animation(.timingCurve(0.3, 0.7, 0.2, 1, duration: 0.5), value: hover)

            VStack {
                Spacer()
                HStack(alignment: .bottom) {
                    Text("⇧ Shift").font(.system(size: 12, weight: .semibold)).foregroundStyle(ink)
                        .padding(.horizontal, 9).padding(.vertical, 3)
                        .background(RoundedRectangle(cornerRadius: 5).fill(shown == 2 ? Brand.amber : cream)
                            .shadow(color: .black.opacity(0.4), radius: 0, y: 1))
                        .offset(y: shown == 2 ? 1 : 0)
                        .opacity(open ? 1 : 0)
                        .animation(.easeOut(duration: 0.15), value: shown)
                    Spacer()
                    HStack(spacing: 8) {
                        Image(systemName: "checkmark").font(.system(size: 8, weight: .heavy)).foregroundStyle(.white)
                            .frame(width: 16, height: 16).background(Circle().fill(Color(red: 0x1B / 255, green: 0x6B / 255, blue: 0x37 / 255)))
                        Text(T("epoca · Anki’ye eklendi", "epoca · added to Anki")).font(.system(size: 12, weight: .semibold))
                    }
                    .foregroundStyle(ink)
                    .padding(.horizontal, 10).padding(.vertical, 6)
                    .background(RoundedRectangle(cornerRadius: 8).fill(cream))
                    .offset(y: toast ? 0 : 8).opacity(toast ? 1 : 0)
                    .animation(.easeOut(duration: 0.35), value: toast)
                }
                .padding(12)
            }
        }
        .frame(height: 212).frame(maxWidth: .infinity)
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.black.opacity(0.3), lineWidth: 0.5))
        .environment(\.colorScheme, .light)
    }

    // MARK: benefits

    private var benefits: some View {
        let rows = [
            (T("Ekranda ne varsa", "Anything on screen"),
             T("Altyazı, web sayfası, PDF: kelimeye gel, Shift’e bas.", "Subtitles, web pages, PDFs: point at a word, tap Shift.")),
            (T("Tek tıkla Anki’ye", "One click to Anki"),
             T("Cümlesi, fiil biçimi, küçük ekran görüntüsü ve videodaki ses kaydıyla.", "With its sentence, verb form, a small screenshot and the spoken line.")),
            (T("Öğreten kartlar", "Cards that teach"),
             T("Sözlük biçimi, kısa tanım ve kelimenin kendi cümlesi.", "Dictionary form, a short definition and the word’s own sentence.")),
        ]
        return VStack(spacing: 0) {
            ForEach(Array(rows.enumerated()), id: \.offset) { index, row in
                if index > 0 { Divider() }
                HStack(spacing: 12) {
                    Text("\(index + 1)").font(.system(size: 13, weight: .bold)).foregroundStyle(Brand.amberText)
                        .frame(width: 26, height: 26).background(RoundedRectangle(cornerRadius: 8).fill(Brand.tint))
                    VStack(alignment: .leading, spacing: 1) {
                        Text(row.0).font(.system(size: 13, weight: .semibold))
                        Text(row.1).font(.system(size: 12)).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 12).padding(.vertical, 5)
            }
        }
        .background(RoundedRectangle(cornerRadius: 10).fill(Color(nsColor: .controlBackgroundColor)))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.5))
    }
}

/// The standard arrow pointer, 16 × 22.
private struct Pointer: Shape {
    func path(in rect: CGRect) -> Path {
        let x = rect.width / 16, y = rect.height / 22
        var path = Path()
        for (index, point) in [(1, 1), (1, 17), (5, 13), (8, 20), (11, 18.5), (8, 12), (14, 12)].enumerated() {
            let p = CGPoint(x: CGFloat(point.0) * x, y: CGFloat(point.1) * y)
            if index == 0 { path.move(to: p) } else { path.addLine(to: p) }
        }
        path.closeSubpath()
        return path
    }
}
