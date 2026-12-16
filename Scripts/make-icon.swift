// Draws Cabinet's app icon and writes an .iconset folder.
// Usage: swift Scripts/make-icon.swift <output.iconset>
import AppKit

let output = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "AppIcon.iconset"
try? FileManager.default.createDirectory(atPath: output, withIntermediateDirectories: true)

func draw(size: CGFloat) -> NSBitmapImageRep {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size), pixelsHigh: Int(size),
                               bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                               colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let s = size / 1024

    // Tile with a soft shadow.
    let tile = NSRect(x: 100 * s, y: 100 * s, width: 824 * s, height: 824 * s)
    let tilePath = NSBezierPath(roundedRect: tile, xRadius: 185 * s, yRadius: 185 * s)
    NSGraphicsContext.saveGraphicsState()
    let shadow = NSShadow()
    shadow.shadowColor = NSColor.black.withAlphaComponent(0.28)
    shadow.shadowBlurRadius = 24 * s
    shadow.shadowOffset = NSSize(width: 0, height: -10 * s)
    shadow.set()
    NSGradient(starting: NSColor(calibratedRed: 0.29, green: 0.56, blue: 1.0, alpha: 1),
               ending: NSColor(calibratedRed: 0.10, green: 0.33, blue: 0.86, alpha: 1))!
        .draw(in: tilePath, angle: -90)
    NSGraphicsContext.restoreGraphicsState()

    // Folder back with tab.
    let back = NSBezierPath()
    back.move(to: NSPoint(x: 230 * s, y: 300 * s))
    back.line(to: NSPoint(x: 230 * s, y: 690 * s))
    back.curve(to: NSPoint(x: 265 * s, y: 725 * s), controlPoint1: NSPoint(x: 230 * s, y: 710 * s), controlPoint2: NSPoint(x: 245 * s, y: 725 * s))
    back.line(to: NSPoint(x: 430 * s, y: 725 * s))
    back.line(to: NSPoint(x: 480 * s, y: 670 * s))
    back.line(to: NSPoint(x: 760 * s, y: 670 * s))
    back.curve(to: NSPoint(x: 794 * s, y: 636 * s), controlPoint1: NSPoint(x: 780 * s, y: 670 * s), controlPoint2: NSPoint(x: 794 * s, y: 656 * s))
    back.line(to: NSPoint(x: 794 * s, y: 300 * s))
    back.close()
    NSColor(calibratedRed: 0.91, green: 0.63, blue: 0.10, alpha: 1).setFill()
    back.fill()

    // A sheet of paper peeking out.
    let paper = NSBezierPath(roundedRect: NSRect(x: 290 * s, y: 420 * s, width: 444 * s, height: 250 * s), xRadius: 14 * s, yRadius: 14 * s)
    NSColor(calibratedWhite: 0.98, alpha: 1).setFill()
    paper.fill()

    // Folder front.
    let front = NSBezierPath(roundedRect: NSRect(x: 216 * s, y: 284 * s, width: 592 * s, height: 340 * s), xRadius: 34 * s, yRadius: 34 * s)
    NSGraphicsContext.saveGraphicsState()
    let frontShadow = NSShadow()
    frontShadow.shadowColor = NSColor.black.withAlphaComponent(0.18)
    frontShadow.shadowBlurRadius = 14 * s
    frontShadow.shadowOffset = NSSize(width: 0, height: 6 * s)
    frontShadow.set()
    NSGradient(starting: NSColor(calibratedRed: 1.0, green: 0.86, blue: 0.40, alpha: 1),
               ending: NSColor(calibratedRed: 0.98, green: 0.74, blue: 0.20, alpha: 1))!
        .draw(in: front, angle: -90)
    NSGraphicsContext.restoreGraphicsState()

    // Three "rows" on the folder: a list view.
    NSColor(calibratedRed: 0.80, green: 0.55, blue: 0.08, alpha: 0.55).setFill()
    for (i, w) in [300.0, 380.0, 240.0].enumerated() {
        let y = (520 - Double(i) * 72) * s
        NSBezierPath(roundedRect: NSRect(x: 290 * s, y: y, width: w * s, height: 30 * s), xRadius: 15 * s, yRadius: 15 * s).fill()
    }

    NSGraphicsContext.restoreGraphicsState()
    return rep
}

let sizes: [(String, CGFloat)] = [
    ("icon_16x16", 16), ("icon_16x16@2x", 32), ("icon_32x32", 32), ("icon_32x32@2x", 64),
    ("icon_128x128", 128), ("icon_128x128@2x", 256), ("icon_256x256", 256), ("icon_256x256@2x", 512),
    ("icon_512x512", 512), ("icon_512x512@2x", 1024),
]
for (name, px) in sizes {
    let data = draw(size: px).representation(using: .png, properties: [:])!
    try! data.write(to: URL(fileURLWithPath: "\(output)/\(name).png"))
}
print("Wrote \(output)")
