// Draws the app icon at every size macOS wants. Usage: swift icon.swift <folder>.iconset
import AppKit
let out = CommandLine.arguments[1]
try! FileManager.default.createDirectory(atPath: out, withIntermediateDirectories: true)
for (pt, scale) in [(16, 1), (16, 2), (32, 1), (32, 2), (128, 1), (128, 2), (256, 1), (256, 2), (512, 1), (512, 2)] {
    let px = pt * scale
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8, samplesPerPixel: 4,
                               hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let t = NSAffineTransform(); t.scale(by: CGFloat(px) / 1024); t.concat()
    func box(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ r: CGFloat, _ c: NSColor) {
        c.setFill(); NSBezierPath(roundedRect: .init(x: x, y: y, width: w, height: h), xRadius: r, yRadius: r).fill()
    }
    box(100, 100, 824, 824, 185, NSColor(red: 0.09, green: 0.20, blue: 0.24, alpha: 1))
    // Three shelves, emptier towards the top.
    let shelf = NSColor(white: 1, alpha: 0.14), full = NSColor(red: 0.93, green: 0.95, blue: 0.92, alpha: 1)
    let clear = NSColor(red: 0.98, green: 0.72, blue: 0.25, alpha: 1)
    for (y, w, c) in [(252, 600, full), (444, 380, full), (636, 170, clear)] as [(CGFloat, CGFloat, NSColor)] {
        box(212, y, 600, 136, 34, shelf)
        box(212, y, w, 136, 34, c)
    }
    NSGraphicsContext.restoreGraphicsState()
    try! rep.representation(using: .png, properties: [:])!
        .write(to: URL(fileURLWithPath: "\(out)/icon_\(pt)x\(pt)\(scale == 2 ? "@2x" : "").png"))
}
