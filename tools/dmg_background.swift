// Draws the DMG window's background (design: "DMG · Kurulum penceresi"):
// a plain 640 × 400 sheet with a grey arrow from Adit to Applications.
// Writes background.png and background@2x.png into the given folder.
// Usage: swift tools/dmg_background.swift assets/dmg
import AppKit

let folder = URL(fileURLWithPath: CommandLine.arguments.dropFirst().first ?? "assets/dmg")
try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

func color(_ hex: Int) -> NSColor {
    NSColor(srgbRed: CGFloat(hex >> 16 & 255) / 255, green: CGFloat(hex >> 8 & 255) / 255,
            blue: CGFloat(hex & 255) / 255, alpha: 1)
}

for scale in [1, 2] {
    let width = 640 * scale, height = 400 * scale
    let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height,
                                  bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                  colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    bitmap.size = NSSize(width: 640, height: 400)  // 72 dpi at 1x, 144 dpi at 2x
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
    color(0xF7F6F4).setFill()
    NSRect(x: 0, y: 0, width: 640, height: 400).fill()

    // Top-left coordinates from the design, flipped: y = 400 - top.
    let arrow = NSBezierPath()
    arrow.move(to: NSPoint(x: 266, y: 248)); arrow.line(to: NSPoint(x: 370, y: 248))
    arrow.move(to: NSPoint(x: 358, y: 258)); arrow.line(to: NSPoint(x: 370, y: 248))
    arrow.line(to: NSPoint(x: 358, y: 238))
    arrow.lineWidth = 2.5
    arrow.lineCapStyle = .round
    arrow.lineJoinStyle = .round
    color(0xB9B4AA).setStroke()
    arrow.stroke()
    NSGraphicsContext.restoreGraphicsState()

    let name = scale == 1 ? "background.png" : "background@2x.png"
    try bitmap.representation(using: .png, properties: [:])!.write(to: folder.appendingPathComponent(name))
}
