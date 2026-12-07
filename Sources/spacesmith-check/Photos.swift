import AppKit
import CoreImage
import Foundation

/// Made-up photos for the similar-photo checks. They are built from macOS's own sample pictures
/// in /Library/User Pictures, never from anyone's files.
enum Photos {
    static let samples = "/Library/User Pictures"
    static var available: Bool { FileManager.default.fileExists(atPath: samples + "/Animals/Eagle.heic") }

    static let ctx = CIContext()

    static func write(_ img: CIImage, _ path: String, quality: Double = 0.92) {
        try? FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        let cs = CGColorSpace(name: CGColorSpace.sRGB)!
        if path.hasSuffix(".png") {
            try! ctx.writePNGRepresentation(of: img, to: URL(fileURLWithPath: path), format: .RGBA8, colorSpace: cs)
        } else {
            try! ctx.writeJPEGRepresentation(of: img, to: URL(fileURLWithPath: path), colorSpace: cs,
                                             options: [kCGImageDestinationLossyCompressionQuality as CIImageRepresentationOption: quality])
        }
    }

    static func sample(_ rel: String) -> CIImage { CIImage(contentsOf: URL(fileURLWithPath: samples + "/" + rel))! }

    /// A plain window with some lines of text, like a screenshot of an invoice.
    static func screenshot(_ lines: [String], shift: CGFloat = 0) -> CIImage {
        let w = 1200, h = 800
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: w, pixelsHigh: h, bitsPerSample: 8, samplesPerPixel: 4,
                                   hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        NSColor.white.setFill()
        NSRect(x: 0, y: 0, width: w, height: h).fill()
        NSColor(white: 0.93, alpha: 1).setFill()
        NSRect(x: 0, y: h - 70, width: w, height: 70).fill()
        let font = NSFont.systemFont(ofSize: 44)
        for (i, line) in lines.enumerated() {
            (line as NSString).draw(at: NSPoint(x: 80 + shift, y: CGFloat(h) - 180 - CGFloat(i) * 90 - shift),
                                    withAttributes: [.font: font, .foregroundColor: NSColor.black])
        }
        NSGraphicsContext.restoreGraphicsState()
        return CIImage(bitmapImageRep: rep)!
    }

    /// Many different photos and screenshots, for measuring memory. Photos are crops of macOS's samples;
    /// screenshots are invoices with different text, which look alike to the image AI so their text gets read.
    static func many(_ root: String, photos: Int, shots: Int) {
        let all = (try? FileManager.default.subpathsOfDirectory(atPath: samples))?.filter { $0.hasSuffix(".heic") }.sorted() ?? []
        let pics = all.map(sample)
        for i in 0..<photos where !pics.isEmpty {
            let src = pics[i % pics.count]
            let e = src.extent
            // A different crop and exposure each time, scaled to a phone-sized picture.
            let f = 0.6 + Double(i / pics.count % 4) * 0.1
            let crop = CGRect(x: e.minX + e.width * (1 - f) * 0.5, y: e.minY + e.height * (1 - f) * Double(i % 3) * 0.25, width: e.width * f, height: e.height * f)
            let scale = 2000 / crop.width
            let img = src.cropped(to: crop).transformed(by: .init(translationX: -crop.minX, y: -crop.minY))
                .applyingFilter("CIExposureAdjust", parameters: ["inputEV": Double(i % 5) * 0.3 - 0.6])
                .transformed(by: .init(scaleX: scale, y: scale))
            write(img, root + "/Pictures/Bench/IMG_\(1000 + i).jpg", quality: 0.7)
        }
        for i in 0..<shots {
            write(screenshot(["Invoice \(2000 + i)", "Customer: Shop \(i % 17)", "Total: \(1000 + i * 37)", "Status: \(i % 2 == 0 ? "Paid" : "Due")"]),
                  root + "/Desktop/Screenshot 2026-11-02 at 10.\(String(format: "%02d.%02d", i / 60, i % 60)).png")
        }
    }

    static func fill(_ h: MadeUpHome) {
        guard available else { return }
        let eagle = sample("Animals/Eagle.heic"), owl = sample("Animals/Owl.heic"), parrot = sample("Animals/Parrot.heic")
        // An edit of the same photo
        write(eagle, h.p("Pictures/Trip/IMG_0001.jpg"))
        write(eagle.applyingFilter("CIExposureAdjust", parameters: ["inputEV": 0.2]), h.p("Pictures/Trip/IMG_0001 edited.jpg"))
        // A bigger copy and a smaller one: the bigger one should stay
        write(parrot.transformed(by: .init(scaleX: 1.5, y: 1.5)), h.p("Pictures/Trip/IMG_0003.jpg"))
        write(parrot, h.p("Downloads/IMG_0003 small.jpg"))
        // A photo on its own
        write(owl, h.p("Pictures/Trip/IMG_0002.jpg"))
        // Different photos of the same sort of thing must not match
        for f in ["Flower", "Yellow Daisy", "Red Rose", "Whiterose"] { write(sample("Flowers/\(f).heic"), h.p("Pictures/Flowers/\(f).jpg")) }
        // Screenshots: the same invoice twice, and a different invoice that looks just like it
        let paid = ["Invoice 1042", "Customer: Rao Bakery", "Total: 5,400", "Status: Paid"]
        write(screenshot(paid), h.p("Desktop/Screenshot 2026-11-01 at 10.00.00.png"))
        write(screenshot(paid, shift: 3), h.p("Desktop/Screenshot 2026-11-01 at 10.00.05.png"))
        write(screenshot(["Invoice 1043", "Customer: Rao Bakery", "Total: 7,900", "Status: Due"]), h.p("Desktop/Screenshot 2026-11-01 at 10.01.00.png"))
        // Too small to judge
        write(eagle.transformed(by: .init(scaleX: 0.5, y: 0.5)), h.p("Pictures/Trip/eagle-icon.jpg"))
    }
}
