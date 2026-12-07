import AVFoundation
import Compression
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// What kind of file can be made smaller, and how.
public enum ShrinkKind: String, Codable, CaseIterable, Sendable {
    case video, audio, picture, file

    public var title: String {
        switch self {
        case .video: "Videos"
        case .audio: "Audio"
        case .picture: "Pictures"
        case .file: "Other files"
        }
    }
    public var symbol: String {
        switch self {
        case .video: "film"
        case .audio: "waveform"
        case .picture: "photo"
        case .file: "doc.zipper"
        }
    }
    /// What happens to it, in plain words.
    public var how: String {
        switch self {
        case .video: "Saved again in HEVC, Apple's newer video format, which needs about half the space for the same picture."
        case .audio: "Uncompressed audio saved as Apple Lossless (exactly the same sound) or AAC (much smaller)."
        case .picture: "Saved again as HEIC, the format iPhones use, at high quality."
        case .file: "Packed by macOS itself. The file stays exactly the same and opens as usual; macOS unpacks it as it is read."
        }
    }
}

/// How hard to shrink.
public enum ShrinkLevel: String, Codable, CaseIterable, Sendable {
    case best, smaller
}

/// A file found by the scan that might be made smaller.
public struct ShrinkCandidate: Sendable {
    public var path: String
    public var st: stat
    public var kind: ShrinkKind
    public init(path: String, st: stat, kind: ShrinkKind) {
        self.path = path
        self.st = st
        self.kind = kind
    }
}

/// A file that can be made smaller, after a closer look.
public struct ShrinkItem: Identifiable, Hashable, Sendable {
    public var id: String { path }
    public var path: String
    public var kind: ShrinkKind
    /// Space it takes now.
    public var bytes: Int64
    public var stamp: Stamp
    /// Format, size and length, such as "H.264 · 1920 × 1080 · 17 Mbit/s · 4 min".
    public var detail = ""
    /// A rough guess of its size afterwards, from its format. A preview measures it.
    public var guess: Int64 = 0
    /// The levels that make sense for this file.
    public var levels: [ShrinkLevel] = [.best]
    /// When it was last opened before SpaceKeeper looked, put back after every look.
    var accessed = 0.0
    var seconds = 0.0
    var height = 0

    public var name: String { (path as NSString).lastPathComponent }
    public var folder: String { (path as NSString).deletingLastPathComponent }

    public func levelTitle(_ l: ShrinkLevel) -> String {
        switch (kind, l) {
        case (.video, .best): height > 1080 ? "Same size, HEVC" : "Best quality"
        case (.video, .smaller): "1080p, HEVC"
        case (.audio, .best): "Apple Lossless"
        case (.audio, .smaller): "AAC 256 kbit/s"
        case (.picture, .best): "Best quality"
        case (.picture, .smaller): "Smaller"
        case (.file, _): "Pack with macOS"
        }
    }
}

/// What a preview found: a short sample made both ways, and what the whole file would come to.
public struct ShrinkPreview: Sendable {
    public var level: ShrinkLevel
    /// The original part the sample was made from, and the smaller sample.
    public var original: String?
    public var smaller: String?
    /// Where the sample starts in the original, in seconds.
    public var start = 0.0
    /// What the whole file would come to.
    public var estimate: Int64
    /// How close the picture stays: 1 is identical. Nil for sound and packed files.
    public var match: Double?
    /// Nothing at all is lost: the same samples or the same bytes.
    public var exact = false
    /// Frames to show side by side: the original's and the smaller one's.
    public var frames: (CGImage, CGImage)?
}

public struct ShrinkError: Error, LocalizedError {
    public let why: String
    init(_ why: String) { self.why = why }
    public var errorDescription: String? { why }
}

/// The result of shrinking one file.
public struct ShrinkDone: Sendable {
    public var moved: Moved
    public var newPath: String
    public var newBytes: Int64
    public var oldBytes: Int64
    public var saved: Int64 { oldBytes - newBytes }
}

/// Makes files smaller, on this Mac only, with what macOS has built in: AVFoundation for video and
/// sound, ImageIO for pictures, and the file system's own compression for other files.
/// Nothing is replaced until the smaller copy has been checked; the original goes to the Trash.
public enum Shrinker {
    static let videoTypes: Set<String> = ["mov", "mp4", "m4v"]
    static let audioTypes: Set<String> = ["wav", "wave", "aif", "aiff", "aifc", "caf"]
    static let pictureTypes: Set<String> = ["png", "tif", "tiff", "bmp", "jpg", "jpeg"]
    /// Formats that are mostly text or raw numbers, which pack well. Includes 3D-printing files.
    static let fileTypes: Set<String> = ["log", "txt", "csv", "tsv", "json", "jsonl", "ndjson", "xml", "sql", "md", "html", "htm",
                                         "svg", "yaml", "yml", "tar", "psd", "ipynb", "out", "stl", "obj", "ply", "gcode"]
    /// A smaller copy whose picture is less alike than this is thrown away.
    public static let minMatch = 0.95
    /// A smaller copy that saves less than this share is not worth it.
    static let minSaving = 0.1

    /// The kind of shrinking a file could get, from its name and size alone.
    public static func kind(of name: String, size: Int64, flags: UInt32) -> ShrinkKind? {
        guard flags & UInt32(UF_COMPRESSED) == 0 else { return nil }
        let ext = (name as NSString).pathExtension.lowercased()
        let mb = Int64(1_000_000)
        if videoTypes.contains(ext) && size >= 20 * mb { return .video }
        if audioTypes.contains(ext) && size >= 10 * mb { return .audio }
        if pictureTypes.contains(ext) && size >= (ext.hasPrefix("jp") ? 4 : 2) * mb { return .picture }
        if fileTypes.contains(ext) && size >= 20 * mb { return .file }
        return nil
    }

    /// Where previews are made. Emptied when the app starts.
    public static var scratch: String { NSTemporaryDirectory() + "SpaceKeeper previews" }
    public static func clearScratch() { try? FileManager.default.removeItem(atPath: scratch) }

    // MARK: A closer look

    /// Reads a candidate's format and decides whether shrinking it is worth offering.
    public static func inspect(_ c: ShrinkCandidate) async -> ShrinkItem? {
        defer { Files.restoreAccessTime(c.path, Files.seconds(c.st.st_atimespec)) }
        var item = ShrinkItem(path: c.path, kind: c.kind, bytes: Int64(c.st.st_blocks) * 512, stamp: Stamp(c.st))
        item.accessed = Files.seconds(c.st.st_atimespec)
        switch c.kind {
        case .video:
            let asset = AVURLAsset(url: URL(fileURLWithPath: c.path))
            guard let track = try? await asset.loadTracks(withMediaType: .video).first,
                  let (size, rate, descs) = try? await track.load(.naturalSize, .estimatedDataRate, .formatDescriptions),
                  let duration = try? await asset.load(.duration), duration.seconds > 1, let codec = descs.first.map(CMFormatDescriptionGetMediaSubType)
            else { return nil }
            item.seconds = duration.seconds
            item.height = Int(min(abs(size.width), abs(size.height)))
            let hevc = codec == kCMVideoCodecType_HEVC || codec == kCMVideoCodecType_HEVCWithAlpha
            // HEVC is already the newer format: only a smaller picture would save space.
            if hevc && item.height <= 1080 { return nil }
            item.levels = hevc ? [.smaller] : item.height > 1080 ? [.best, .smaller] : [.best]
            let ratio: Double = hevc ? 0.35 : [kCMVideoCodecType_H264, kCMVideoCodecType_MPEG4Video].contains(codec) ? 0.5 : 0.15
            item.guess = Int64(Double(item.bytes) * ratio)
            item.detail = "\(codecName(codec)) · \(Int(abs(size.width))) × \(Int(abs(size.height))) · \(Int(rate / 1_000_000)) Mbit/s · \(minutes(duration.seconds))"
        case .audio:
            guard let f = try? AVAudioFile(forReading: URL(fileURLWithPath: c.path)) else { return nil }
            let ff = f.fileFormat
            guard ff.streamDescription.pointee.mFormatID == kAudioFormatLinearPCM, f.length > 0 else { return nil }
            item.seconds = Double(f.length) / ff.sampleRate
            item.levels = ff.sampleRate <= 48_000 ? [.best, .smaller] : [.best]
            item.guess = Int64(Double(item.bytes) * 0.55)
            let bits = ff.settings[AVLinearPCMBitDepthKey] as? Int ?? 16
            item.detail = "\(((c.path as NSString).pathExtension).uppercased()) · \(String(format: "%g", ff.sampleRate / 1000)) kHz · \(bits)-bit · "
                + "\(ff.channelCount == 1 ? "mono" : ff.channelCount == 2 ? "stereo" : "\(ff.channelCount) channels") · \(minutes(item.seconds))"
        case .picture:
            guard let src = Similar.source(c.path), CGImageSourceGetCount(src) == 1,
                  let p = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
                  let w = p[kCGImagePropertyPixelWidth] as? Int, let h = p[kCGImagePropertyPixelHeight] as? Int else { return nil }
            item.levels = [.best, .smaller]
            let ext = (c.path as NSString).pathExtension.lowercased()
            item.guess = Int64(Double(item.bytes) * (ext.hasPrefix("jp") ? 0.55 : ext == "png" ? 0.3 : 0.15))
            item.detail = "\(ext.uppercased()) · \(w) × \(h)"
        case .file:
            guard let ratio = packRatio(c.path), ratio <= 1 - minSaving * 2 else { return nil }
            item.guess = Int64(Double(item.bytes) * ratio)
            item.detail = "\(((c.path as NSString).pathExtension).uppercased()) · packs to about \(Int((ratio * 100).rounded()))%"
        }
        return item
    }

    static func codecName(_ c: FourCharCode) -> String {
        switch c {
        case kCMVideoCodecType_H264: "H.264"
        case kCMVideoCodecType_HEVC, kCMVideoCodecType_HEVCWithAlpha: "HEVC"
        case kCMVideoCodecType_MPEG4Video: "MPEG-4"
        case kCMVideoCodecType_JPEG, kCMVideoCodecType_JPEG_OpenDML: "Motion JPEG"
        case kCMVideoCodecType_AppleProRes422, kCMVideoCodecType_AppleProRes422HQ, kCMVideoCodecType_AppleProRes422LT,
             kCMVideoCodecType_AppleProRes422Proxy, kCMVideoCodecType_AppleProRes4444, kCMVideoCodecType_AppleProRes4444XQ: "ProRes"
        default: "Video"
        }
    }

    static func minutes(_ s: Double) -> String { s < 90 ? "\(Int(s.rounded())) s" : "\(Int((s / 60).rounded())) min" }

    /// How small a file packs, from three samples, packed in 64 KB pieces as the file system does.
    static func packRatio(_ path: String) -> Double? {
        let fd = open(path, O_RDONLY | O_NOFOLLOW)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var st = stat()
        guard fstat(fd, &st) == 0, st.st_size > 0 else { return nil }
        let piece = 65_536, sample = 2 * 1_048_576
        var input = [UInt8](repeating: 0, count: piece), output = [UInt8](repeating: 0, count: piece + 4096)
        var read = 0, packed = 0
        for start in [Int64(0), st.st_size / 2, max(0, st.st_size - Int64(sample))] {
            var at = start
            while at < min(start + Int64(sample), st.st_size) {
                let n = pread(fd, &input, piece, off_t(at))
                guard n > 0 else { break }
                let m = compression_encode_buffer(&output, output.count, input, n, nil, COMPRESSION_LZFSE)
                read += n
                packed += m == 0 || m >= n ? n : m
                at += Int64(n)
            }
        }
        return read > 0 ? Double(packed) / Double(read) : nil
    }

    // MARK: Previews

    /// Makes a short sample both ways and measures it. The original is not changed.
    public static func preview(_ item: ShrinkItem, level: ShrinkLevel) async throws -> ShrinkPreview {
        try FileManager.default.createDirectory(atPath: scratch, withIntermediateDirectories: true)
        let tag = scratch + "/" + UUID().uuidString.prefix(8)
        defer { Files.restoreAccessTime(item.path, item.accessed) }
        switch item.kind {
        case .video:
            let start = max(0, item.seconds / 2 - 3), length = min(6, item.seconds)
            let range = CMTimeRange(start: CMTime(seconds: start, preferredTimescale: 600), duration: CMTime(seconds: length, preferredTimescale: 600))
            let out = tag + "." + (item.path as NSString).pathExtension.lowercased()
            try await exportVideo(item.path, to: out, level: level, range: range)
            let clip = Files.measure(out).bytes
            let estimate = Int64(Double(clip) / length * item.seconds)
            let frames = try await sameFrame(item.path, at: start + length / 2, clip: out, clipAt: length / 2)
            return ShrinkPreview(level: level, original: item.path, smaller: out, start: start, estimate: estimate,
                                 match: frames.map { quality($0.0, $0.1, video: true) }, frames: frames)
        case .audio:
            let start = item.seconds * 0.3, length = min(15, item.seconds)
            let from = max(0, min(start, item.seconds - length))
            let orig = tag + "-original.caf", out = tag + ".m4a"
            try encodeAudio(item.path, to: orig, level: nil, range: (from, length))
            try encodeAudio(item.path, to: out, level: level, range: (from, length))
            let clip = Files.measure(out).bytes
            let exact = level == .best && sameSound(orig, out)
            return ShrinkPreview(level: level, original: orig, smaller: out, start: from,
                                 estimate: Int64(Double(clip) / length * item.seconds), exact: exact)
        case .picture:
            let out = tag + ".heic"
            try encodePicture(item.path, to: out, level: level)
            guard let a = Similar.image(item.path, 100_000), let b = Similar.image(out, 100_000) else { throw ShrinkError("The picture could not be read back.") }
            return ShrinkPreview(level: level, original: item.path, smaller: out, estimate: Files.measure(out).bytes,
                                 match: quality(a, b, video: false), frames: (a, b))
        case .file:
            let ratio = packRatio(item.path) ?? 1
            return ShrinkPreview(level: level, estimate: Int64(Double(item.bytes) * ratio), exact: true)
        }
    }

    // MARK: Making the smaller copy

    static func fileType(_ path: String) -> AVFileType {
        switch (path as NSString).pathExtension.lowercased() {
        case "mp4": .mp4
        case "m4v": .m4v
        default: .mov
        }
    }

    public static func exportVideo(_ src: String, to dst: String, level: ShrinkLevel, range: CMTimeRange? = nil) async throws {
        let asset = AVURLAsset(url: URL(fileURLWithPath: src))
        let preset = level == .best ? AVAssetExportPresetHEVCHighestQuality : AVAssetExportPresetHEVC1920x1080
        guard let s = AVAssetExportSession(asset: asset, presetName: preset) else { throw ShrinkError("This video cannot be saved again on this Mac.") }
        if let range { s.timeRange = range }
        s.metadata = (try? await asset.load(.metadata)) ?? []
        try? FileManager.default.removeItem(atPath: dst)
        try await s.export(to: URL(fileURLWithPath: dst), as: fileType(dst))
    }

    /// Writes the sound again: Apple Lossless for `.best`, AAC for `.smaller`, or the same PCM for `nil` (a preview's original part).
    static func encodeAudio(_ src: String, to dst: String, level: ShrinkLevel?, range: (start: Double, length: Double)? = nil) throws {
        let input = try AVAudioFile(forReading: URL(fileURLWithPath: src))
        let ff = input.fileFormat
        let bits = ff.settings[AVLinearPCMBitDepthKey] as? Int ?? 16
        let settings: [String: Any]
        switch level {
        case .best?: settings = [AVFormatIDKey: kAudioFormatAppleLossless, AVSampleRateKey: ff.sampleRate,
                                 AVNumberOfChannelsKey: ff.channelCount, AVEncoderBitDepthHintKey: min(bits, 32)]
        case .smaller?: settings = [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: ff.sampleRate, AVNumberOfChannelsKey: ff.channelCount,
                                    AVEncoderBitRateKey: ff.channelCount >= 2 ? 256_000 : 128_000]
        case nil: settings = ff.settings
        }
        try? FileManager.default.removeItem(atPath: dst)
        let pf = input.processingFormat
        var left = AVAudioFramePosition.max
        if let range {
            input.framePosition = AVAudioFramePosition(range.start * ff.sampleRate)
            left = AVAudioFramePosition(range.length * ff.sampleRate)
        }
        try autoreleasepool {
            let output = try AVAudioFile(forWriting: URL(fileURLWithPath: dst), settings: settings, commonFormat: pf.commonFormat, interleaved: pf.isInterleaved)
            guard let buf = AVAudioPCMBuffer(pcmFormat: pf, frameCapacity: 65_536) else { throw ShrinkError("Not enough memory to read the sound.") }
            while left > 0 && input.framePosition < input.length {
                try input.read(into: buf, frameCount: AVAudioFrameCount(min(65_536, left)))
                if buf.frameLength == 0 { break }
                try output.write(from: buf)
                left -= AVAudioFramePosition(buf.frameLength)
            }
        }
    }

    static func encodePicture(_ src: String, to dst: String, level: ShrinkLevel) throws {
        guard let source = Similar.source(src) else { throw ShrinkError("The picture could not be read.") }
        try? FileManager.default.removeItem(atPath: dst)
        guard let out = CGImageDestinationCreateWithURL(URL(fileURLWithPath: dst) as CFURL, UTType.heic.identifier as CFString, 1, nil) else {
            throw ShrinkError("This Mac cannot write HEIC pictures.")
        }
        // Copies the picture with its details: date, place, camera and which way up it goes.
        CGImageDestinationAddImageFromSource(out, source, 0, [kCGImageDestinationLossyCompressionQuality: level == .best ? 0.9 : 0.75] as CFDictionary)
        guard CGImageDestinationFinalize(out) else { throw ShrinkError("The HEIC picture could not be written.") }
    }

    static func pack(_ src: String, to dst: String) throws {
        try? FileManager.default.removeItem(atPath: dst)
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        p.arguments = ["--hfsCompression", src, dst]
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        try p.run()
        p.waitUntilExit()
        guard p.terminationStatus == 0 else { throw ShrinkError("macOS could not pack the file.") }
    }

    // MARK: Checking the smaller copy

    /// The same moment from the original and from the smaller copy. A sample can start a frame early or
    /// late, so the closest of three neighbouring frames is used.
    static func sameFrame(_ original: String, at t: Double, clip: String, clipAt c: Double) async throws -> (CGImage, CGImage)? {
        func grab(_ path: String, _ s: Double) async -> CGImage? {
            let g = AVAssetImageGenerator(asset: AVURLAsset(url: URL(fileURLWithPath: path)))
            g.appliesPreferredTrackTransform = true
            g.requestedTimeToleranceBefore = .zero
            g.requestedTimeToleranceAfter = .zero
            return try? await g.image(at: CMTime(seconds: max(0, s), preferredTimescale: 600)).image
        }
        guard let b = await grab(clip, c) else { return nil }
        var best: (CGImage, Double)?
        for d in [0.0, -1 / 30.0, 1 / 30.0] {
            guard let a = await grab(original, t + d) else { continue }
            let q = quality(a, b, video: false)
            if best == nil || q > best!.1 { best = (a, q) }
        }
        return best.map { ($0.0, b) }
    }

    /// How close a smaller copy looks to the original, from 0 to 1 (SSIM, structural similarity, over the
    /// parts of the picture that hold detail). Pictures get zoomed into, so they are compared close to full
    /// size (up to 2048 pixels); video frames at screen size (960 pixels).
    /// Measured: an HEVC copy of a grainy test video and a HEIC copy of a PNG pass; a very blocky JPEG and
    /// a copy shrunk to 15% and blown up again fail, as pictures and as video frames (see the checks).
    public static func quality(_ a: CGImage, _ b: CGImage, video: Bool) -> Double {
        ssim(a, b, fit: video ? 960 : 2048)
    }

    public static func gray(_ img: CGImage, _ w: Int, _ h: Int) -> [UInt8] {
        var px = [UInt8](repeating: 0, count: w * h)
        px.withUnsafeMutableBytes { b in
            guard let ctx = CGContext(data: b.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                                      space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return }
            ctx.interpolationQuality = .high
            ctx.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
        }
        return px
    }

    /// Mean structural similarity over 8 × 8 windows that hold detail.
    public static func ssim(_ a: CGImage, _ b: CGImage, fit: Int) -> Double {
        let scale = min(1, Double(fit) / Double(max(a.width, a.height)))
        let w = max(8, Int(Double(a.width) * scale)), h = max(8, Int(Double(a.height) * scale))
        let x = gray(a, w, h), y = gray(b, w, h)
        let c1 = 6.5025, c2 = 58.5225, s = 8, m = 64.0
        // Only windows with detail in the original count: flat areas look the same in any copy and would
        // pull the score up, and in video they hold mostly grain an encoder may smooth away unseen.
        var total = 0.0, n = 0, flatTotal = 0.0, flatN = 0
        for by in stride(from: 0, through: h - s, by: 4) {
            for bx in stride(from: 0, through: w - s, by: 4) {
                var sx = 0.0, sy = 0.0, sxx = 0.0, syy = 0.0, sxy = 0.0
                for j in 0..<s {
                    let row = (by + j) * w + bx
                    for i in 0..<s {
                        let p = Double(x[row + i]), q = Double(y[row + i])
                        sx += p; sy += q; sxx += p * p; syy += q * q; sxy += p * q
                    }
                }
                let mx = sx / m, my = sy / m
                let vx = sxx / m - mx * mx, vy = syy / m - my * my, cov = sxy / m - mx * my
                let v = ((2 * mx * my + c1) * (2 * cov + c2)) / ((mx * mx + my * my + c1) * (vx + vy + c2))
                if vx >= 20 { total += v; n += 1 } else { flatTotal += v; flatN += 1 }
            }
        }
        if n * 20 >= n + flatN { return total / Double(n) }
        // Almost no detail anywhere: every window counts.
        return n + flatN > 0 ? (total + flatTotal) / Double(n + flatN) : 0
    }

    /// True when two sound files hold exactly the same samples.
    public static func sameSound(_ a: String, _ b: String) -> Bool {
        guard let fa = try? AVAudioFile(forReading: URL(fileURLWithPath: a)), let fb = try? AVAudioFile(forReading: URL(fileURLWithPath: b)),
              fa.length == fb.length, fa.processingFormat == fb.processingFormat,
              let ba = AVAudioPCMBuffer(pcmFormat: fa.processingFormat, frameCapacity: 65_536),
              let bb = AVAudioPCMBuffer(pcmFormat: fb.processingFormat, frameCapacity: 65_536) else { return false }
        while fa.framePosition < fa.length {
            guard (try? fa.read(into: ba)) != nil, (try? fb.read(into: bb)) != nil, ba.frameLength == bb.frameLength, ba.frameLength > 0 else { return false }
            for ch in 0..<Int(fa.processingFormat.channelCount) {
                guard let pa = ba.floatChannelData?[ch], let pb = bb.floatChannelData?[ch] else { return false }
                if memcmp(pa, pb, Int(ba.frameLength) * MemoryLayout<Float>.size) != 0 { return false }
            }
        }
        return true
    }

    /// Checks a finished smaller copy against the original. Nil when it is good; otherwise why not.
    static func check(_ item: ShrinkItem, _ out: String, level: ShrinkLevel) async -> String? {
        guard let st = Files.info(out), st.st_size > 0 else { return "the smaller copy was not made" }
        let newBytes = Int64(st.st_blocks) * 512
        if Double(newBytes) > Double(item.bytes) * (1 - minSaving) { return "it would save less than \(Int(minSaving * 100))%" }
        switch item.kind {
        case .video:
            guard let d = try? await AVURLAsset(url: URL(fileURLWithPath: out)).load(.duration), abs(d.seconds - item.seconds) < 0.5 else {
                return "the smaller copy is not as long as the original"
            }
            for t in [0.25, 0.5, 0.75] {
                let at = item.seconds * t
                guard let pair = try? await sameFrame(item.path, at: at, clip: out, clipAt: at) else { return "the smaller copy could not be played" }
                let q = quality(pair.0, pair.1, video: true)
                if q < minMatch { return "its picture did not stay close enough to the original (match \(String(format: "%.2f", q)) at \(Int(t * 100))% of the way)" }
            }
        case .audio:
            guard let a = try? AVAudioFile(forReading: URL(fileURLWithPath: item.path)), let b = try? AVAudioFile(forReading: URL(fileURLWithPath: out)),
                  abs(Double(a.length) / a.fileFormat.sampleRate - Double(b.length) / b.fileFormat.sampleRate) < 0.1 else {
                return "the smaller copy is not as long as the original"
            }
            if level == .best && a.length != b.length { return "the lossless copy does not match sample for sample" }
        case .picture:
            guard let a = Similar.image(item.path, 100_000), let b = Similar.image(out, 100_000), a.width == b.width, a.height == b.height else {
                return "the smaller picture is not the same size"
            }
            let q = quality(a, b, video: false)
            if q < minMatch { return "the smaller picture did not stay close enough to the original (match \(String(format: "%.2f", q)))" }
        case .file:
            guard st.st_flags & UInt32(UF_COMPRESSED) != 0 else { return "macOS did not pack it" }
            guard let a = Files.fullHash(item.path), let b = Files.fullHash(out), a == b else { return "the packed file does not read back the same" }
        }
        return nil
    }

    // MARK: Swapping

    /// Where the smaller copy ends up: the same name for video and packed files; a new extension for
    /// sound and pictures, with a number if that name is taken.
    static func finalPath(_ item: ShrinkItem) -> String {
        switch item.kind {
        case .video, .file: return item.path
        case .audio, .picture:
            let ext = item.kind == .audio ? "m4a" : "heic"
            let stem = (item.path as NSString).deletingPathExtension
            var p = stem + "." + ext, n = 2
            while Files.info(p) != nil { p = "\(stem) \(n).\(ext)"; n += 1 }
            return p
        }
    }

    /// Makes the smaller copy, checks it, sends the original to the Trash and puts the copy in its place.
    /// Nothing changes unless every step works.
    public static func shrink(_ item: ShrinkItem, level: ShrinkLevel, place: Place, kept: Set<String> = []) async throws -> ShrinkDone {
        let guardian = Guard(place)
        if let why = guardian.refusal(item.path, kind: .shrunk) { throw ShrinkError("Left alone: \(why).") }
        guard let before = Files.info(item.path), Stamp(before) == item.stamp else { throw ShrinkError("Left alone: it changed after the scan.") }
        let ext = item.kind == .audio ? "m4a" : item.kind == .picture ? "heic" : (item.path as NSString).pathExtension
        let temp = item.folder + "/.spacekeeper-\(UUID().uuidString.prefix(8))." + ext
        var keepTemp = false
        defer {
            if !keepTemp { try? FileManager.default.removeItem(atPath: temp) }
            Files.restoreAccessTime(item.path, item.accessed)
        }
        switch item.kind {
        case .video: try await exportVideo(item.path, to: temp, level: level)
        case .audio: try encodeAudio(item.path, to: temp, level: level)
        case .picture: try encodePicture(item.path, to: temp, level: level)
        case .file: try pack(item.path, to: temp)
        }
        if let why = await check(item, temp, level: level) { throw ShrinkError("Kept the original: \(why).") }
        guard let now = Files.info(item.path), Stamp(now) == item.stamp else { throw ShrinkError("Kept the original: it changed while it was being shrunk.") }
        Files.copyDetails(from: item.path, to: temp, xattrs: item.kind != .file)

        let target = finalPath(item)
        guard let made = Files.info(temp) else { throw ShrinkError("The smaller copy went missing.") }
        let newBytes = Int64(made.st_blocks) * 512
        var f = Finding(path: item.path, kind: .shrunk, safety: .safe, bytes: item.bytes, lastUsed: nil,
                        why: "The original of \((target as NSString).lastPathComponent), kept until you are sure about the smaller copy.",
                        getBack: "Putting it back replaces the smaller copy with this original.", stamp: item.stamp)
        f.keeper = target
        f.made = Stamp(made)
        let out = Trash(place).move([f], kept: kept)
        guard let moved = out.moved.first else { throw ShrinkError("Kept the original: \(out.refused.first?.why ?? "it could not be moved to the Trash").") }
        do {
            try FileManager.default.moveItem(atPath: temp, toPath: target)
            keepTemp = true
        } catch {
            _ = Trash(place).putBack(moved)
            throw ShrinkError("Kept the original: the smaller copy could not be put in place (\(error.localizedDescription)).")
        }
        return ShrinkDone(moved: moved, newPath: target, newBytes: newBytes, oldBytes: item.bytes)
    }

    /// Puts an original back and removes the smaller copy made from it. Nil when it worked.
    public static func undo(_ m: Moved, place: Place) -> String? {
        let t = Trash(place)
        guard t.stillThere(m) else { return "The original is no longer in the Trash." }
        if let copy = m.item.keeper, let st = Files.info(copy) {
            guard let made = m.item.made, Stamp(st) == made else {
                return "The smaller copy changed after it was made. Move it away first, then put the original back."
            }
            do { try FileManager.default.removeItem(atPath: copy) } catch { return error.localizedDescription }
        }
        return t.putBack(m)
    }
}
