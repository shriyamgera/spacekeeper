import AppKit
import AVFoundation
import CoreImage
import SwiftUI
import SpaceSmithCore

/// True while the demo is being filmed: the real pointer must not show hover pop-ups in it.
let filming = value("--demo") != nil

/// A photo of one of this app's own windows, exactly as macOS draws it. macOS allows that without
/// screen-recording permission, and nothing else on the screen can be in it.
func windowPhoto(_ id: CGWindowID) -> CGImage? {
    typealias Make = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
    guard let f = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImage") else { return nil }
    let onlyThisWindow: UInt32 = 1 << 3, withoutShadow: UInt32 = 1
    return unsafeBitCast(f, to: Make.self)(.null, onlyThisWindow, id, withoutShadow)?.takeRetainedValue()
}

/// Films the app's own window into a silent 1080p video, with a caption under it.
/// The window is scaled and placed on the GPU, so filming keeps up while the app is busy.
final class Film: @unchecked Sendable {
    static let width = 1920, height = 1080, fps: Int32 = 30
    private static let all = CGRect(x: 0, y: 0, width: width, height: height)
    private static let srgb = CGColorSpace(name: CGColorSpace.sRGB)!
    private let writer: AVAssetWriter
    private let input: AVAssetWriterInput
    private let adaptor: AVAssetWriterInputPixelBufferAdaptor
    private let window: CGWindowID
    private let gpu = CIContext(options: [.cacheIntermediates: false])
    private let queue = DispatchQueue(label: "film", qos: .userInteractive)
    private let lock = NSLock()
    private var timer: DispatchSourceTimer?
    private var start = 0.0
    private var next: Int64 = 0
    private var last: CGImage?
    private var base: (key: String, image: CIImage)?
    private var words = ""
    private var cardLines: [String]?

    /// The line shown under the window.
    var caption: String {
        get { lock.withLock { words } }
        set { lock.withLock { words = newValue; cardLines = nil } }
    }
    /// Big centred lines instead of the window, for the first and last few seconds.
    var card: [String]? {
        get { lock.withLock { cardLines } }
        set { lock.withLock { cardLines = newValue } }
    }

    init(_ url: URL, window: CGWindowID) throws {
        try? FileManager.default.removeItem(at: url)
        writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: Self.width, AVVideoHeightKey: Self.height,
            AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: 14_000_000,
                                              AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel]])
        input.expectsMediaDataInRealTime = true
        adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: Self.width, kCVPixelBufferHeightKey as String: Self.height,
            kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any](),
            kCVPixelBufferMetalCompatibilityKey as String: true])
        self.window = window
        writer.add(input)
        guard writer.startWriting() else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
        writer.startSession(atSourceTime: .zero)
        start = CACurrentMediaTime()
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now(), repeating: 1 / Double(Self.fps), leeway: .milliseconds(2))
        t.setEventHandler { [weak self] in self?.frame() }
        t.resume()
        timer = t
    }

    private func frame() {
        let index = Int64((CACurrentMediaTime() - start) * Double(Self.fps))
        guard index >= next, input.isReadyForMoreMediaData, let pool = adaptor.pixelBufferPool, let picture = picture() else { return }
        var made: CVPixelBuffer?
        guard CVPixelBufferPoolCreatePixelBuffer(nil, pool, &made) == kCVReturnSuccess, let buffer = made else { return }
        gpu.render(picture, to: buffer, bounds: Self.all, colorSpace: Self.srgb)
        if adaptor.append(buffer, withPresentationTime: CMTime(value: index, timescale: Self.fps)) { next = index + 1 }
    }

    /// The whole frame: a still background with the caption, and the live window on top.
    private func picture() -> CIImage? {
        let (caption, card) = lock.withLock { (words, cardLines) }
        if let card {
            return background("card " + card.joined(separator: "\n")) { c in
                var y = CGFloat(Self.height) / 2 + CGFloat(card.count - 1) * 40
                for (n, line) in card.enumerated() {
                    Self.write(line, size: n == 0 ? (card.count == 1 ? 110 : 96) : 44, weight: n == 0 ? .bold : .regular,
                               ink: CGColor(gray: 0.11, alpha: n == 0 ? 1 : 0.7), centreY: y, in: c)
                    y -= n == 0 ? 110 : 64
                }
            }
        }
        if let photo = windowPhoto(window) { last = photo }
        guard let photo = last else { return nil }
        let band: CGFloat = 150
        let area = CGRect(x: 60, y: band, width: CGFloat(Self.width) - 120, height: CGFloat(Self.height) - band - 40)
        let s = min(area.width / CGFloat(photo.width), area.height / CGFloat(photo.height))
        let size = CGSize(width: CGFloat(photo.width) * s, height: CGFloat(photo.height) * s)
        let spot = CGRect(x: (area.midX - size.width / 2).rounded(), y: (area.maxY - size.height).rounded(), width: size.width, height: size.height)
        // The window's outline never changes during the demo, so its shadow is drawn once, with the caption.
        let back = background("caption " + caption) { c in
            c.saveGState()
            c.setShadow(offset: CGSize(width: 0, height: -14), blur: 44, color: CGColor(gray: 0, alpha: 0.22))
            c.draw(photo, in: spot)
            c.restoreGState()
            Self.write(caption, size: 46, weight: .semibold, ink: CGColor(gray: 0.11, alpha: 1), centreY: band / 2, in: c)
        }
        let live = CIImage(cgImage: photo)
            .applyingFilter("CILanczosScaleTransform", parameters: [kCIInputScaleKey: s, kCIInputAspectRatioKey: 1.0])
            .transformed(by: CGAffineTransform(translationX: spot.minX, y: spot.minY))
        return live.composited(over: back)
    }

    /// A light background, like the app's own windows.
    private func background(_ key: String, _ paint: (CGContext) -> Void) -> CIImage {
        if let base, base.key == key { return base.image }
        let c = CGContext(data: nil, width: Self.width, height: Self.height, bitsPerComponent: 8, bytesPerRow: 0, space: Self.srgb,
                          bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!
        let colors = [CGColor(srgbRed: 0.97, green: 0.97, blue: 0.98, alpha: 1), CGColor(srgbRed: 0.89, green: 0.90, blue: 0.93, alpha: 1)]
        let g = CGGradient(colorsSpace: Self.srgb, colors: colors as CFArray, locations: [0, 1])!
        c.drawLinearGradient(g, start: .zero, end: CGPoint(x: Self.width, y: Self.height), options: [])
        c.interpolationQuality = .high
        paint(c)
        let image = CIImage(cgImage: c.makeImage()!)
        base = (key, image)
        return image
    }

    private static func write(_ s: String, size: CGFloat, weight: NSFont.Weight, ink: CGColor, centreY: CGFloat, in c: CGContext) {
        let a = NSAttributedString(string: s, attributes: [
            .font: NSFont.systemFont(ofSize: size, weight: weight),
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): ink])
        let line = CTLineCreateWithAttributedString(a)
        var ascent: CGFloat = 0, descent: CGFloat = 0
        let lineWidth = CGFloat(CTLineGetTypographicBounds(line, &ascent, &descent, nil))
        c.textPosition = CGPoint(x: (CGFloat(width) - lineWidth) / 2, y: centreY - (ascent - descent) / 2)
        CTLineDraw(line, c)
    }

    /// One frame as it looks right now, saved as a picture.
    func still(_ url: URL) {
        queue.sync {
            guard let p = picture(), let i = gpu.createCGImage(p, from: Self.all, format: .RGBA8, colorSpace: Self.srgb),
                  let png = NSBitmapImageRep(cgImage: i).representation(using: .png, properties: [:]) else { return }
            try? png.write(to: url)
        }
    }

    func finish() async {
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            queue.async {
                self.timer?.cancel()
                self.input.markAsFinished()
                self.writer.endSession(atSourceTime: CMTime(value: self.next, timescale: Self.fps))
                self.writer.finishWriting { done.resume() }
            }
        }
    }
}

/// A short silent demo, on a made-up home only: `--home <made-up> --demo <dir>`.
/// Saves demo-raw.mp4 and a few stills in that folder.
@MainActor
enum Demo {
    static func record(_ model: AppModel, to dir: String) async {
        guard !model.place.real else { print("The demo needs --home with a made-up home."); exit(1) }
        NSApp.appearance = NSAppearance(named: .aqua)
        func wait(_ s: Double) async { try? await Task.sleep(for: .seconds(s)) }
        await wait(1)
        guard let main = NSApp.windows.first(where: { $0.identifier?.rawValue.contains("main") == true }) else { exit(1) }
        main.setContentSize(.init(width: 1200, height: 700))
        main.center()
        NSApp.activate()
        main.makeKeyAndOrderFront(nil)
        // Clicks must not change what the video shows.
        main.ignoresMouseEvents = true
        var settings = model.settings
        settings.bigMB = 10
        model.saveSettings(settings)
        await wait(1)
        // Keep macOS from slowing the app's timers while it films (App Nap).
        let busy = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .latencyCritical], reason: "Filming the demo")
        defer { ProcessInfo.processInfo.endActivity(busy) }
        let film: Film
        do { film = try Film(URL(fileURLWithPath: dir + "/demo-raw.mp4"), window: CGWindowID(main.windowNumber)) } catch {
            print("Could not start the video:", error); exit(1)
        }
        func say(_ s: String) { film.caption = s }
        func still(_ name: String) { film.still(URL(fileURLWithPath: dir + "/\(name).png")) }
        func measured(_ i: ShrinkItem) async {
            await wait(0.4)
            var left = 300
            while model.measuring.contains(i.path) || (model.current(i) == nil && model.previewErrors[i.path] == nil), left > 0 {
                await wait(0.1); left -= 1
            }
        }

        // The Overview page shows this Mac's real free space, so the demo starts on the map.
        model.page = .map
        film.card = ["SpaceSmith"]
        await wait(2)

        say("The space map fills in as it scans")
        model.scan()
        while model.scanning { await wait(0.1) }
        await wait(1.5)
        still("1-space-map")

        say("It all runs on your Mac: no internet, no account")
        await wait(2.5)

        say("Colour it by what's safe to clear, file type or age")
        model.mapColors = .type
        await wait(1.8)
        model.mapColors = .age
        await wait(1.8)
        model.mapColors = .verdict
        await wait(1)

        if let docs = model.map?.children.first(where: { $0.name == "Documents" }) ?? model.map?.children.first(where: \.canOpen) {
            say("Open a folder, and Apple's on-device AI sums up what's in it")
            model.zoom(docs)
            NSApp.activate()
            model.summarize(docs)
            var left = 100
            while model.summaries[docs.id]?.done != true, left > 0 { await wait(0.1); left -= 1 }
            await wait(2.5)
            still("2-map-ai-summary")
            model.zoom(model.map)
            await wait(0.5)
        }

        say("Or just ask for what you're looking for")
        for ch in "old videos over 10 MB" { model.mapQuestion.append(ch); await wait(0.07) }
        await wait(0.4)
        NSApp.activate()
        model.askMap(model.mapQuestion)
        var waited = 100
        while model.asking, waited > 0 { await wait(0.1); waited -= 1 }
        await wait(2.5)
        still("3-ask")
        model.mapQuestion = ""
        model.clearQuery()

        say("It finds old caches, duplicates, app leftovers and more")
        model.page = .kind(.cache)
        model.focused = nil
        let shownFrom = Date()
        // While that page shows, quietly find a well-known tool the on-device AI gives a full answer for.
        var pick: Finding?
        for end in ["Library/Caches/Homebrew", ".npm/_cacache", ".pyenv/versions/3.9.18", ".nvm/versions/node/v16.20.2", ".gradle/daemon"] {
            guard let f = model.findings.first(where: { $0.path.hasSuffix(end) }) else { continue }
            NSApp.activate()
            guard let o = try? await Adviser.ask(about: f, place: model.place),
                  (try? await Adviser.impact(of: f, place: model.place, about: o)) != nil else { continue }
            pick = f
            break
        }
        await wait(max(0, 2.8 - Date().timeIntervalSince(shownFrom)))

        if let f = pick ?? model.items(.cache).first {
            say("The AI says what deleting something would affect. You decide")
            model.page = .kind(f.kind)
            model.focused = f.id
            // macOS slows the on-device model for apps in the background, so stay in front and try again if it gave up.
            for _ in 0..<3 {
                NSApp.activate()
                model.opinions[f.id] = nil
                model.impacts[f.id] = nil
                model.ask(f)
                var left = 200
                while model.opinions.values.contains(.thinking) || model.impacts.values.contains(.thinking), left > 0 { await wait(0.1); left -= 1 }
                if case .said = model.opinions[f.id], case .note = model.impacts[f.id] { break }
            }
            await wait(3)
            still("4-ai-impact")
        }

        while model.shrinkLooking { await wait(0.1) }
        say("It can also make big videos and photos smaller")
        model.page = .shrink
        if let v = model.shrinkItems.first(where: { $0.name == "Holiday 2025.mov" }) ?? model.shrinkItems.first {
            model.shrinkFocus = v.id
            await measured(v)
            await wait(1.5)

            say("Full-screen side-by-side preview")
            model.comparing = v.id
            await wait(3)
            still("5-compare")

            say("Move the slider: size and quality update live")
            // Dragged over 2.5 seconds by the clock, however busy the Mac is.
            let from = model.setting(v).quality, to = 0.08, began = Date()
            while true {
                let done = min(1, Date().timeIntervalSince(began) / 2.5)
                model.setSetting(ShrinkSetting(quality: from + (to - from) * done, to1080: model.setting(v).to1080), for: v)
                if done >= 1 { break }
                await wait(1 / 30)
            }
            await measured(v)
            await wait(3)
            still("6-slider")
            model.comparing = nil
        }

        film.card = ["Open source", "github.com/shriyamgera/spacesmith"]
        await wait(3.5)
        await film.finish()
        print("Demo saved in", dir)
        exit(0)
    }
}
