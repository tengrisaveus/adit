import AppKit
import ApplicationServices
import SwiftUI

/// Brand colours and small shared pieces for the Setup and Settings windows.
enum Brand {
    static let amber = Color(red: 0xF2 / 255, green: 0xA3 / 255, blue: 0x3A / 255)
    static let ink = NSColor(red: 0x10 / 255, green: 0x1A / 255, blue: 0x22 / 255, alpha: 1)
    static let cream = NSColor(red: 0xF3 / 255, green: 0xEB / 255, blue: 0xDD / 255, alpha: 1)

    static func dynamic(light: NSColor, dark: NSColor) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
        })
    }

    /// Amber text that stays readable on a light background.
    static let amberText = dynamic(light: NSColor(red: 0x8A / 255, green: 0x4E / 255, blue: 0, alpha: 1),
                                   dark: NSColor(red: 0xF2 / 255, green: 0xA3 / 255, blue: 0x3A / 255, alpha: 1))
    static let tint = amber.opacity(0.2)
    static let ok = dynamic(light: NSColor(red: 0x1B / 255, green: 0x6B / 255, blue: 0x37 / 255, alpha: 1),
                            dark: NSColor(red: 0x62 / 255, green: 0xD0 / 255, blue: 0x8B / 255, alpha: 1))
    static let mark = dynamic(light: ink, dark: cream)
}

/// The Adit mark: a mine entrance arch with an amber bar.
struct AditMark: View {
    var size: CGFloat = 20

    var body: some View {
        let unit = size / 24
        ZStack(alignment: .bottom) {
            UnevenRoundedRectangle(topLeadingRadius: 9 * unit, topTrailingRadius: 9 * unit)
                .fill(Brand.mark)
                .frame(width: 18 * unit, height: 20 * unit)
            RoundedRectangle(cornerRadius: unit)
                .fill(Brand.amber)
                .frame(width: 4 * unit, height: 11 * unit)
        }
        .frame(width: size, height: size, alignment: .bottom)
        .padding(.bottom, 2 * unit)
    }
}

/// A small coloured pill: "Hazır", "Gerekli", "İsteğe bağlı".
struct StatusPill: View {
    enum Kind { case ok, warn, muted }
    let text: String
    var kind: Kind = .ok
    var icon: String? = nil

    var body: some View {
        HStack(spacing: 4) {
            if let icon { Image(systemName: icon).font(.system(size: 10, weight: .bold)) }
            Text(text)
        }
        .font(.system(size: 11, weight: .semibold))
        .padding(.horizontal, 8).padding(.vertical, 2)
        .foregroundStyle(foreground)
        .background(Capsule().fill(background))
    }

    private var foreground: Color {
        switch kind {
        case .ok: return Brand.ok
        case .warn: return Brand.amberText
        case .muted: return .secondary
        }
    }

    private var background: Color {
        switch kind {
        case .ok: return Brand.ok.opacity(0.13)
        case .warn: return Brand.tint
        case .muted: return Color.primary.opacity(0.08)
        }
    }
}

/// A capsule on/off chip, for the Apple / Wiktionary sources.
struct SourceChip<Content: View>: View {
    let on: Bool
    let action: () -> Void
    @ViewBuilder let label: () -> Content

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                if on { Image(systemName: "checkmark").font(.system(size: 9, weight: .heavy)) }
                label()
            }
            .font(.system(size: 12, weight: on ? .semibold : .medium))
            .padding(.horizontal, 9)
            .frame(height: 22)
            .foregroundStyle(on ? Brand.amberText : .secondary)
            .background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(on ? Brand.tint : .clear))
            .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous)
                .strokeBorder(on ? Brand.amber : Color.primary.opacity(0.2), lineWidth: 1))
            .contentShape(RoundedRectangle(cornerRadius: 11))
            .fixedSize()
        }
        .buttonStyle(.plain)
    }
}

/// A row's title with a smaller grey line under it.
struct RowTitle: View {
    let title: String
    var detail: String? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
            if let detail { Text(detail).font(.caption).foregroundStyle(.secondary) }
        }
    }
}

enum Permissions {
    static func requestScreen() {
        CGRequestScreenCaptureAccess()
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(url)
        }
    }

    /// Whether Screen Recording is allowed now, asked from a new process
    /// (this one keeps the answer it had at launch).
    static func screenAllowedNow() -> Bool {
        guard let executable = Bundle.main.executableURL else { return false }
        let process = Process()
        let pipe = Pipe()
        process.executableURL = executable
        process.arguments = ["--check-screen"]
        process.standardOutput = pipe
        guard (try? process.run()) != nil else { return false }
        process.waitUntilExit()
        return String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines) == "yes"
    }

    static func requestAccessibility() {
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        _ = AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
    }
}

extension NSWindow {
    /// Into the middle of the screen, once the content has its size.
    /// (center() on a new window runs before SwiftUI sizes it, which put
    /// the window's left edge in the middle.) Only while it is not on
    /// screen, so a window the user moved stays where it is.
    func centerWhenShown() {
        guard !isVisible else { return }
        if let content = contentViewController?.view {
            content.layoutSubtreeIfNeeded()
            let fitting = content.fittingSize
            if fitting.width > 0, fitting.height > 0 { setContentSize(fitting) }
        }
        let visible = (screen ?? NSScreen.main ?? NSScreen.screens[0]).visibleFrame
        setFrameOrigin(NSPoint(x: (visible.midX - frame.width / 2).rounded(),
                               y: (visible.midY - frame.height / 2).rounded()))
    }
}
