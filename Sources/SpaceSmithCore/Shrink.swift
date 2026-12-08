import AVFoundation
import Compression
import Foundation
import ImageIO
import UniformTypeIdentifiers
import VideoToolbox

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
        case .picture: "Saved again as HEIC, the format iPhones use, keeping the date, place and camera details."
        case .file: "Packed by macOS itself. The file stays exactly the same and opens as usual; macOS unpacks it as it is read."
        }
    }
}

/// How hard to shrink one file: where its slider sits.
public struct ShrinkSetting: Hashable, Codable, Sendable {
    /// 0 is the smallest file, 1 the best quality.
    public var quality: Double
    /// Videos taller than 1080 lines only: make the picture 1080p as well.
    public var to1080: Bool
    public init(quality: Double, to1080: Bool = false) {
        self.quality = min(1, max(0, quality))
        self.to1080 = to1080
    }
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
    /// Where the slider starts.
    public var standard = ShrinkSetting(quality: 1)
    /// When it was last opened before SpaceSmith looked, put back after every look.
    var accessed = 0.0
    var seconds = 0.0
    /// The short side of a video's picture, and its stored size.
    var height = 0
    var pixelW = 0, pixelH = 0
    var fps = 30.0
    /// Bits per second of the original's picture, and of its sound tracks (kept as they are).
    var rate = 0.0, audioRate = 0.0
    var hevc = false
    var channels = 2
    /// Whether AAC is offered for sound: up to 48 kHz and two channels.
    var aac = true

    public var name: String { (path as NSString).lastPathComponent }
    public var folder: String { (path as NSString).deletingLastPathComponent }

    /// Packing has one way only; so does sound that AAC cannot take.
    public var hasSlider: Bool { kind == .video || kind == .picture || (kind == .audio && aac) }
    /// Videos taller than 1080 lines can also be made 1080p. HEVC ones are offered only that way.
    public var can1080: Bool { kind == .video && height > 1080 && !hevc }
    public var must1080: Bool { kind == .video && hevc }

    /// The picture size a setting gives: the same, or 1080 lines on the short side.
    public func videoSize(_ s: ShrinkSetting) -> (width: Int, height: Int) {
        guard (s.to1080 && can1080) || must1080, height > 1080 else { return (pixelW, pixelH) }
        let k = 1080.0 / Double(height)
        func even(_ v: Int) -> Int { Int((Double(v) * k / 2).rounded()) * 2 }
        return (even(pixelW), even(pixelH))
    }

    /// The range the video slider covers, in bits per second: about 0.02 to 0.3 bits per pixel per frame,
    /// and never more than the original spends on the same picture size.
    func videoRange(_ s: ShrinkSetting) -> (low: Double, top: Double) {
        let (w, h) = videoSize(s)
        let pixels = Double(w * h) * max(fps, 1)
        let share = Double(w * h) / Double(max(1, pixelW * pixelH))
        var top = min(0.3 * pixels, rate > 0 ? rate * 0.8 * share : 0.3 * pixels)
        let low = min(0.02 * pixels, top / 4)
        top = max(top, low * 2)
        return (low, top)
    }

    /// Bits per second for the picture at this setting. The slider runs on a log scale, so each step
    /// changes the size by the same share.
    public func videoBitrate(_ s: ShrinkSetting) -> Double {
        let r = videoRange(s)
        return r.low * pow(r.top / r.low, s.quality)
    }

    func videoQuality(forBitrate b: Double, to1080: Bool = false) -> Double {
        let r = videoRange(ShrinkSetting(quality: 0, to1080: to1080))
        return log(min(max(b, r.low), r.top) / r.low) / log(r.top / r.low)
    }

    /// AAC bits per second at this setting, or nil for Apple Lossless (the top of the slider).
    public func aacBitrate(_ s: ShrinkSetting) -> Int? {
        guard kind == .audio, aac else { return nil }
        let step = Int((s.quality * 4).rounded())
        guard step < 4 else { return nil }
        let stereo = [128_000, 192_000, 256_000, 320_000][step]
        return channels >= 2 ? stereo : stereo / 2
    }

    /// HEIC quality for pictures, from 0.30 to 0.95.
    public func heicQuality(_ s: ShrinkSetting) -> Double { 0.30 + 0.65 * s.quality }

    /// What the setting means, in a few words.
    public func settingTitle(_ s: ShrinkSetting) -> String {
        switch kind {
        case .video:
            let (w, h) = videoSize(s)
            let size = (w, h) == (pixelW, pixelH) ? "" : " · \(min(w, h))p"
            return "HEVC · " + String(format: "%.1f", videoBitrate(s) / 1_000_000) + " Mbit/s" + size
        case .audio: return aacBitrate(s).map { "AAC · \($0 / 1000) kbit/s" } ?? "Apple Lossless"
        case .picture: return "HEIC · quality \(Int((heicQuality(s) * 100).rounded()))%"
        case .file: return "Packed by macOS"
        }
    }

    /// The size at this setting worked out without making anything, when the format allows it:
    /// video and AAC from their bit rates. Pictures and lossless sound need a preview.
    /// Near a setting with a `measured` preview, the sums are corrected by how far off they were there: encoders
    /// differ between Macs, and at low bit rates a grainy video cannot get as small as asked. Further away the
    /// correction fades out, because how far off the sums are changes along the slider.
    public func quickEstimate(_ s: ShrinkSetting, measured p: ShrinkPreview? = nil) -> Int64? {
        guard let raw = rawEstimate(s) else { return nil }
        guard let p, let at = rawEstimate(p.setting), at > 0, p.estimate > 0, aacBitrate(p.setting) != nil || kind == .video else { return raw }
        let distance = abs(s.quality - p.setting.quality) + (s.to1080 == p.setting.to1080 ? 0 : 1)
        let weight = max(0, 1 - distance / 0.25)
        // Only the picture follows the bit rate; a video's sound is copied as it is.
        let fixed = kind == .video ? Int64(audioRate * seconds / 8) : 0
        let k = 1 + (Double(max(1, p.estimate - fixed)) / Double(max(1, at - fixed)) - 1) * weight
        return fixed + Int64(Double(raw - fixed) * k)
    }

    func rawEstimate(_ s: ShrinkSetting) -> Int64? {
        switch kind {
        case .video: return Int64((videoBitrate(s) + audioRate) * seconds / 8 * 1.01)
        case .audio: return aacBitrate(s).map { Int64(Double($0) * seconds / 8 * 1.02) }
        case .picture, .file: return nil
        }
    }
}

/// What a preview found: a short sample made both ways, and what the whole file would come to.
public struct ShrinkPreview: Sendable {
    public var setting: ShrinkSetting
    /// The original part the sample was made from, and the smaller sample.
    public var original: String?
    public var smaller: String?
    /// Where the sample starts in the original, and how long it is, in seconds.
    public var start = 0.0
    public var length = 0.0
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
    public static var scratch: String { NSTemporaryDirectory() + "SpaceSmith previews" }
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
                  let (size, rate, descs, fps) = try? await track.load(.naturalSize, .estimatedDataRate, .formatDescriptions, .nominalFrameRate),
                  let duration = try? await asset.load(.duration), duration.seconds > 1, let desc = descs.first
            else { return nil }
            let codec = CMFormatDescriptionGetMediaSubType(desc)
            // HDR would lose its brightness range in an 8-bit copy, so it is not offered.
            if let tf = CMFormatDescriptionGetExtension(desc, extensionKey: kCMFormatDescriptionExtension_TransferFunction) as? String,
               tf == (kCMFormatDescriptionTransferFunction_ITU_R_2100_HLG as String) || tf == (kCMFormatDescriptionTransferFunction_SMPTE_ST_2084_PQ as String) {
                return nil
            }
            item.seconds = duration.seconds
            item.pixelW = Int(abs(size.width))
            item.pixelH = Int(abs(size.height))
            item.height = min(item.pixelW, item.pixelH)
            item.fps = fps > 0 ? Double(fps) : 30
            item.rate = Double(rate)
            item.hevc = codec == kCMVideoCodecType_HEVC || codec == kCMVideoCodecType_HEVCWithAlpha
            // HEVC is already the newer format: only a smaller picture would save space.
            if item.hevc && item.height <= 1080 { return nil }
            for a in (try? await asset.loadTracks(withMediaType: .audio)) ?? [] { item.audioRate += Double((try? await a.load(.estimatedDataRate)) ?? 0) }
            // Starts at about 0.12 bits per pixel per frame, and below what the old format needed.
            let pixels = Double(item.videoSize(ShrinkSetting(quality: 0)).width * item.videoSize(ShrinkSetting(quality: 0)).height) * item.fps
            let share = item.hevc ? 0.6 * Double(1080 * 1080) / Double(item.height * item.height)
                : [kCMVideoCodecType_H264, kCMVideoCodecType_MPEG4Video].contains(codec) ? 0.5 : 0.15
            item.standard = ShrinkSetting(quality: item.videoQuality(forBitrate: min(0.12 * pixels, item.rate * share)))
            item.guess = item.quickEstimate(item.standard) ?? item.bytes / 2
            item.detail = "\(codecName(codec)) · \(item.pixelW) × \(item.pixelH) · \(Int(rate / 1_000_000)) Mbit/s · \(minutes(duration.seconds))"
        case .audio:
            guard let f = try? AVAudioFile(forReading: URL(fileURLWithPath: c.path)) else { return nil }
            let ff = f.fileFormat
            guard ff.streamDescription.pointee.mFormatID == kAudioFormatLinearPCM, f.length > 0 else { return nil }
            item.seconds = Double(f.length) / ff.sampleRate
            item.channels = Int(ff.channelCount)
            item.aac = ff.sampleRate <= 48_000 && ff.channelCount <= 2
            item.standard = ShrinkSetting(quality: 1)
            item.guess = Int64(Double(item.bytes) * 0.55)
            let bits = ff.settings[AVLinearPCMBitDepthKey] as? Int ?? 16
            item.detail = "\(((c.path as NSString).pathExtension).uppercased()) · \(String(format: "%g", ff.sampleRate / 1000)) kHz · \(bits)-bit · "
                + "\(ff.channelCount == 1 ? "mono" : ff.channelCount == 2 ? "stereo" : "\(ff.channelCount) channels") · \(minutes(item.seconds))"
        case .picture:
            guard let src = Similar.source(c.path), CGImageSourceGetCount(src) == 1,
                  let p = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
                  let w = p[kCGImagePropertyPixelWidth] as? Int, let h = p[kCGImagePropertyPixelHeight] as? Int else { return nil }
            item.standard = ShrinkSetting(quality: (0.85 - 0.30) / 0.65)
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
    public static func preview(_ item: ShrinkItem, setting: ShrinkSetting) async throws -> ShrinkPreview {
        try FileManager.default.createDirectory(atPath: scratch, withIntermediateDirectories: true)
        let tag = scratch + "/" + UUID().uuidString.prefix(8)
        defer { Files.restoreAccessTime(item.path, item.accessed) }
        switch item.kind {
        case .video:
            let length = min(6, item.seconds), start = max(0, min(item.seconds / 2 - 3, item.seconds - length))
            let range = CMTimeRange(start: CMTime(seconds: start, preferredTimescale: 600), duration: CMTime(seconds: length, preferredTimescale: 600))
            let out = tag + "." + (item.path as NSString).pathExtension.lowercased()
            try await encodeVideo(item, to: out, setting: setting, range: range)
            let clip = Files.measure(out).bytes
            let estimate = Int64(Double(clip) / length * item.seconds)
            let frames = try await sameFrame(item.path, at: start + length / 2, clip: out, clipAt: length / 2)
            return ShrinkPreview(setting: setting, original: item.path, smaller: out, start: start, length: length, estimate: estimate,
                                 match: frames.map { quality($0.0, $0.1, video: true) }, frames: frames)
        case .audio:
            let start = item.seconds * 0.3, length = min(15, item.seconds)
            let from = max(0, min(start, item.seconds - length))
            let orig = tag + "-original.caf", out = tag + ".m4a"
            try encodeAudio(item.path, to: orig, aac: nil, lossless: false, range: (from, length))
            try encodeAudio(item.path, to: out, aac: item.aacBitrate(setting), lossless: true, range: (from, length))
            let clip = Files.measure(out).bytes
            let exact = item.aacBitrate(setting) == nil && sameSound(orig, out)
            return ShrinkPreview(setting: setting, original: orig, smaller: out, start: from, length: length,
                                 estimate: Int64(Double(clip) / length * item.seconds), exact: exact)
        case .picture:
            let out = tag + ".heic"
            try encodePicture(item.path, to: out, quality: item.heicQuality(setting))
            guard let a = Similar.image(item.path, 100_000), let b = Similar.image(out, 100_000) else { throw ShrinkError("The picture could not be read back.") }
            return ShrinkPreview(setting: setting, original: item.path, smaller: out, estimate: Files.measure(out).bytes,
                                 match: quality(a, b, video: false), frames: (a, b))
        case .file:
            let ratio = packRatio(item.path) ?? 1
            return ShrinkPreview(setting: setting, estimate: Int64(Double(item.bytes) * ratio), exact: true)
        }
    }

    /// The same moment from a video preview's original part and from its smaller sample, `at` seconds into
    /// the sample, at full size. For looking closely while the side-by-side playback is paused.
    public static func framePair(_ p: ShrinkPreview, at t: Double) async -> (CGImage, CGImage)? {
        guard let o = p.original, let s = p.smaller else { return nil }
        return try? await sameFrame(o, at: p.start + t, clip: s, clipAt: t)
    }

    // MARK: Making the smaller copy

    static func fileType(_ path: String) -> AVFileType {
        switch (path as NSString).pathExtension.lowercased() {
        case "mp4": .mp4
        case "m4v": .m4v
        default: .mov
        }
    }

    /// Saves a video again in HEVC at the setting's bit rate, keeping its sound, which way up it goes and its
    /// details (date, place). The picture is read and written by macOS's own decoder and encoder.
    public static func encodeVideo(_ item: ShrinkItem, to dst: String, setting: ShrinkSetting, range: CMTimeRange? = nil) async throws {
        let asset = AVURLAsset(url: URL(fileURLWithPath: item.path))
        guard let track = try await asset.loadTracks(withMediaType: .video).first else { throw ShrinkError("The video has no picture.") }
        let (transform, descs) = try await track.load(.preferredTransform, .formatDescriptions)
        try? FileManager.default.removeItem(atPath: dst)
        let reader = try AVAssetReader(asset: asset)
        if let range { reader.timeRange = range }
        let writer = try AVAssetWriter(outputURL: URL(fileURLWithPath: dst), fileType: fileType(dst))
        let vout = AVAssetReaderTrackOutput(track: track, outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange])
        vout.alwaysCopiesSampleData = false
        reader.add(vout)
        let (w, h) = item.videoSize(setting)
        var props: [String: Any] = [AVVideoAverageBitRateKey: Int(item.videoBitrate(setting)), AVVideoExpectedSourceFrameRateKey: Int(item.fps.rounded()),
                                    AVVideoProfileLevelKey: kVTProfileLevel_HEVC_Main_AutoLevel as String]
        props[AVVideoMaxKeyFrameIntervalDurationKey] = 2
        var vset: [String: Any] = [AVVideoCodecKey: AVVideoCodecType.hevc, AVVideoWidthKey: w, AVVideoHeightKey: h, AVVideoCompressionPropertiesKey: props]
        if (w, h) != (item.pixelW, item.pixelH) { vset[AVVideoScalingModeKey] = AVVideoScalingModeResize }
        // Keeps the original's colours when it names them and they are ones the encoder knows; otherwise
        // macOS chooses. (An unknown value would stop the writer.)
        let primaries: Set<String> = [AVVideoColorPrimaries_ITU_R_709_2, AVVideoColorPrimaries_SMPTE_C, AVVideoColorPrimaries_P3_D65, AVVideoColorPrimaries_ITU_R_2020]
        let transfers: Set<String> = [AVVideoTransferFunction_ITU_R_709_2]
        let matrices: Set<String> = [AVVideoYCbCrMatrix_ITU_R_709_2, AVVideoYCbCrMatrix_ITU_R_601_4, AVVideoYCbCrMatrix_ITU_R_2020]
        if let d = descs.first,
           let p = CMFormatDescriptionGetExtension(d, extensionKey: kCMFormatDescriptionExtension_ColorPrimaries) as? String, primaries.contains(p),
           let t = CMFormatDescriptionGetExtension(d, extensionKey: kCMFormatDescriptionExtension_TransferFunction) as? String, transfers.contains(t),
           let m = CMFormatDescriptionGetExtension(d, extensionKey: kCMFormatDescriptionExtension_YCbCrMatrix) as? String, matrices.contains(m) {
            vset[AVVideoColorPropertiesKey] = [AVVideoColorPrimariesKey: p, AVVideoTransferFunctionKey: t, AVVideoYCbCrMatrixKey: m]
        }
        let vin = AVAssetWriterInput(mediaType: .video, outputSettings: vset)
        vin.transform = transform
        vin.expectsMediaDataInRealTime = false
        guard writer.canAdd(vin) else { throw ShrinkError("This Mac cannot write HEVC video.") }
        writer.add(vin)
        var pairs: [(AVAssetReaderOutput, AVAssetWriterInput)] = [(vout, vin)]
        // Sound is copied as it is. Where the file type cannot hold it (plain PCM in an MP4), it becomes AAC.
        for a in try await asset.loadTracks(withMediaType: .audio) {
            let hint = try await a.load(.formatDescriptions).first
            let copy = AVAssetWriterInput(mediaType: .audio, outputSettings: nil, sourceFormatHint: hint)
            if writer.canAdd(copy) {
                let out = AVAssetReaderTrackOutput(track: a, outputSettings: nil)
                guard reader.canAdd(out) else { continue }
                reader.add(out)
                writer.add(copy)
                pairs.append((out, copy))
            } else if let asbd = hint.flatMap({ CMAudioFormatDescriptionGetStreamBasicDescription($0)?.pointee }) {
                let ch = Int(min(max(asbd.mChannelsPerFrame, 1), 2)), sr = min(max(asbd.mSampleRate, 8_000), 48_000)
                let out = AVAssetReaderTrackOutput(track: a, outputSettings: [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: sr, AVNumberOfChannelsKey: ch])
                let aac = AVAssetWriterInput(mediaType: .audio, outputSettings: [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: sr,
                                                                                 AVNumberOfChannelsKey: ch, AVEncoderBitRateKey: ch == 2 ? 256_000 : 128_000])
                guard reader.canAdd(out), writer.canAdd(aac) else { continue }
                reader.add(out)
                writer.add(aac)
                pairs.append((out, aac))
            }
        }
        writer.metadata = (try? await asset.load(.metadata)) ?? []
        guard reader.startReading() else { throw ShrinkError("The video could not be read: \(reader.error?.localizedDescription ?? "unknown error").") }
        guard writer.startWriting() else { throw ShrinkError("The smaller video could not be started: \(writer.error?.localizedDescription ?? "unknown error").") }
        writer.startSession(atSourceTime: range?.start ?? .zero)
        await pump(pairs)
        if reader.status == .failed {
            writer.cancelWriting()
            throw ShrinkError("The video could not be read to the end: \(reader.error?.localizedDescription ?? "unknown error").")
        }
        await writer.finishWriting()
        guard writer.status == .completed else { throw ShrinkError("The smaller video could not be written: \(writer.error?.localizedDescription ?? "unknown error").") }
    }

    /// Copies samples from each reader output to its writer input, each pair on its own queue, until all are done.
    static func pump(_ pairs: [(AVAssetReaderOutput, AVAssetWriterInput)]) async {
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            let group = DispatchGroup()
            for (n, (out, input)) in pairs.enumerated() {
                group.enter()
                var finished = false
                input.requestMediaDataWhenReady(on: DispatchQueue(label: "spacesmith.shrink.\(n)")) {
                    while !finished && input.isReadyForMoreMediaData {
                        if let s = out.copyNextSampleBuffer(), input.append(s) { continue }
                        input.markAsFinished()
                        finished = true
                        group.leave()
                    }
                }
            }
            group.notify(queue: .global()) { done.resume() }
        }
    }

    /// Writes the sound again: AAC at `aac` bits per second, else Apple Lossless when `lossless`, else the same
    /// PCM (a preview's original part).
    static func encodeAudio(_ src: String, to dst: String, aac: Int?, lossless: Bool, range: (start: Double, length: Double)? = nil) throws {
        let input = try AVAudioFile(forReading: URL(fileURLWithPath: src))
        let ff = input.fileFormat
        let bits = ff.settings[AVLinearPCMBitDepthKey] as? Int ?? 16
        let settings: [String: Any]
        if let aac {
            settings = [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: ff.sampleRate, AVNumberOfChannelsKey: ff.channelCount, AVEncoderBitRateKey: aac]
        } else if lossless {
            settings = [AVFormatIDKey: kAudioFormatAppleLossless, AVSampleRateKey: ff.sampleRate,
                        AVNumberOfChannelsKey: ff.channelCount, AVEncoderBitDepthHintKey: min(bits, 32)]
        } else { settings = ff.settings }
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

    static func encodePicture(_ src: String, to dst: String, quality: Double) throws {
        guard let source = Similar.source(src) else { throw ShrinkError("The picture could not be read.") }
        try? FileManager.default.removeItem(atPath: dst)
        guard let out = CGImageDestinationCreateWithURL(URL(fileURLWithPath: dst) as CFURL, UTType.heic.identifier as CFString, 1, nil) else {
            throw ShrinkError("This Mac cannot write HEIC pictures.")
        }
        // Copies the picture with its details: date, place, camera and which way up it goes.
        CGImageDestinationAddImageFromSource(out, source, 0, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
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
    static func check(_ item: ShrinkItem, _ out: String, setting: ShrinkSetting) async -> String? {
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
            if item.aacBitrate(setting) == nil && a.length != b.length { return "the lossless copy does not match sample for sample" }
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
    public static func shrink(_ item: ShrinkItem, setting: ShrinkSetting, place: Place, kept: Set<String> = []) async throws -> ShrinkDone {
        let guardian = Guard(place)
        if let why = guardian.refusal(item.path, kind: .shrunk) { throw ShrinkError("Left alone: \(why).") }
        guard let before = Files.info(item.path), Stamp(before) == item.stamp else { throw ShrinkError("Left alone: it changed after the scan.") }
        let ext = item.kind == .audio ? "m4a" : item.kind == .picture ? "heic" : (item.path as NSString).pathExtension
        let temp = item.folder + "/.spacesmith-\(UUID().uuidString.prefix(8))." + ext
        var keepTemp = false
        defer {
            if !keepTemp { try? FileManager.default.removeItem(atPath: temp) }
            Files.restoreAccessTime(item.path, item.accessed)
        }
        switch item.kind {
        case .video: try await encodeVideo(item, to: temp, setting: setting)
        case .audio: try encodeAudio(item.path, to: temp, aac: item.aacBitrate(setting), lossless: true)
        case .picture: try encodePicture(item.path, to: temp, quality: item.heicQuality(setting))
        case .file: try pack(item.path, to: temp)
        }
        if let why = await check(item, temp, setting: setting) { throw ShrinkError("Kept the original: \(why).") }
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
