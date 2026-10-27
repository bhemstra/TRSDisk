// Draws the app icon (a 5.25" floppy) into an .iconset folder.
//   swift make-icon.swift OUT.iconset
import AppKit

let out = URL(fileURLWithPath: CommandLine.arguments[1])
try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)

func draw(_ px: Int) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                               colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let s = CGFloat(px) / 1024
    func r(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) -> NSRect {
        NSRect(x: x * s, y: y * s, width: w * s, height: h * s)
    }
    // background tile
    let bg = NSBezierPath(roundedRect: r(100, 100, 824, 824), xRadius: 180 * s, yRadius: 180 * s)
    NSGradient(starting: NSColor(calibratedRed: 0.15, green: 0.35, blue: 0.62, alpha: 1),
               ending: NSColor(calibratedRed: 0.06, green: 0.14, blue: 0.30, alpha: 1))!.draw(in: bg, angle: -90)
    // floppy jacket
    NSColor(calibratedWhite: 0.10, alpha: 1).setFill()
    NSBezierPath(roundedRect: r(212, 212, 600, 600), xRadius: 24 * s, yRadius: 24 * s).fill()
    // label
    NSColor(calibratedWhite: 0.95, alpha: 1).setFill()
    NSBezierPath(roundedRect: r(262, 612, 500, 150), xRadius: 10 * s, yRadius: 10 * s).fill()
    let attrs: [NSAttributedString.Key: Any] = [
        .font: NSFont.monospacedSystemFont(ofSize: 92 * s, weight: .bold),
        .foregroundColor: NSColor(calibratedRed: 0.10, green: 0.25, blue: 0.55, alpha: 1),
    ]
    let text = NSAttributedString(string: "TRS-80", attributes: attrs)
    let ts = text.size()
    text.draw(at: NSPoint(x: 512 * s - ts.width / 2, y: 687 * s - ts.height / 2))
    // hub hole and index hole
    NSColor(calibratedWhite: 0.55, alpha: 1).setFill()
    NSBezierPath(ovalIn: r(432, 352, 160, 160)).fill()
    NSColor(calibratedWhite: 0.10, alpha: 1).setFill()
    NSBezierPath(ovalIn: r(472, 392, 80, 80)).fill()
    NSColor(calibratedWhite: 0.55, alpha: 1).setFill()
    NSBezierPath(ovalIn: r(330, 440, 28, 28)).fill()
    // head slot
    NSBezierPath(roundedRect: r(482, 222, 60, 120), xRadius: 30 * s, yRadius: 30 * s).fill()
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

for size in [16, 32, 128, 256, 512] {
    try! draw(size).write(to: out.appendingPathComponent("icon_\(size)x\(size).png"))
    try! draw(size * 2).write(to: out.appendingPathComponent("icon_\(size)x\(size)@2x.png"))
}
