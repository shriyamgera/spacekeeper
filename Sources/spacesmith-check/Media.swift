import AppKit
import AVFoundation
import CoreImage
import Foundation

/// Made-up videos, sound, pictures and text for the shrinking checks. Pictures come from macOS's own
/// samples in /Library/User Pictures; everything else is drawn or computed here.
enum Media {
    static let ctx = CIContext()

    /// A video like a phone's: a sample photo slowly panned, with light grain, at a high bit rate.
    static func video(_ path: String, seconds: Int = 8, hevc: Bool = false, width: Int = 1920, height: Int = 1080, bitrate: Int = 28_000_000) {
        try? FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try? FileManager.default.removeItem(atPath: path)
        let writer = try! AVAssetWriter(outputURL: URL(fileURLWithPath: path), fileType: path.hasSuffix(".mp4") ? .mp4 : .mov)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: hevc ? AVVideoCodecType.hevc : AVVideoCodecType.h264, AVVideoWidthKey: width, AVVideoHeightKey: height,
            AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: bitrate],
        ])
        input.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA, kCVPixelBufferWidthKey as String: width, kCVPixelBufferHeightKey as String: height,
        ])
        writer.add(input)
        writer.startWriting()
        writer.startSession(atSourceTime: .zero)
        let photo = Photos.sample("Animals/Parrot.heic")
        let cover = max(Double(width) * 1.3 / photo.extent.width, Double(height) * 1.3 / photo.extent.height)
        let big = photo.transformed(by: .init(scaleX: cover, y: cover))
        let frames = seconds * 30
        for i in 0..<frames {
            while !input.isReadyForMoreMediaData { usleep(2000) }
            var pb: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, adaptor.pixelBufferPool!, &pb)
            let t = Double(i) / Double(frames)
            let moved = big.transformed(by: .init(translationX: -t * (big.extent.width - Double(width)), y: -t * 0.5 * (big.extent.height - Double(height))))
            let grain = CIFilter(name: "CIRandomGenerator")!.outputImage!.transformed(by: .init(translationX: Double(i * 37), y: Double(i * 11)))
                .applyingFilter("CIColorMatrix", parameters: ["inputAVector": CIVector(x: 0, y: 0, z: 0, w: 0.03)])
            let frame = grain.composited(over: moved).cropped(to: CGRect(x: 0, y: 0, width: width, height: height))
            ctx.render(frame, to: pb!)
            adaptor.append(pb!, withPresentationTime: CMTime(value: Int64(i), timescale: 30))
        }
        input.markAsFinished()
        let done = DispatchSemaphore(value: 0)
        writer.finishWriting { done.signal() }
        done.wait()
    }

    /// Gives a video a sound track, AAC like a phone's: a steady chord.
    static func addSound(_ path: String, seconds: Int) async {
        let sound = path + ".sound.m4a", joined = path + ".joined." + (path as NSString).pathExtension
        do {
            let f = try! AVAudioFile(forWriting: URL(fileURLWithPath: sound), settings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 44_100.0, AVNumberOfChannelsKey: 2, AVEncoderBitRateKey: 128_000,
            ], commonFormat: .pcmFormatFloat32, interleaved: false)
            let buf = AVAudioPCMBuffer(pcmFormat: f.processingFormat, frameCapacity: 44_100)!
            for s in 0..<seconds {
                for i in 0..<44_100 {
                    let t = Double(s * 44_100 + i) / 44_100
                    let w = 2 * Double.pi * t
                    let chord: Double = sin(w * 261.6) + sin(w * 329.6) + sin(w * 392.0)
                    let v = Float(chord / 5)
                    buf.floatChannelData![0][i] = v
                    buf.floatChannelData![1][i] = v
                }
                buf.frameLength = 44_100
                try! f.write(from: buf)
            }
        }
        let comp = AVMutableComposition()
        let v = AVURLAsset(url: URL(fileURLWithPath: path)), a = AVURLAsset(url: URL(fileURLWithPath: sound))
        let vt = try! await v.loadTracks(withMediaType: .video).first!, at = try! await a.loadTracks(withMediaType: .audio).first!
        let length = try! await v.load(.duration)
        let range = CMTimeRange(start: .zero, duration: length)
        try! comp.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid)!.insertTimeRange(range, of: vt, at: .zero)
        try! comp.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)!.insertTimeRange(range, of: at, at: .zero)
        let s = AVAssetExportSession(asset: comp, presetName: AVAssetExportPresetPassthrough)!
        try! await s.export(to: URL(fileURLWithPath: joined), as: path.hasSuffix(".mp4") ? .mp4 : .mov)
        try? FileManager.default.removeItem(atPath: sound)
        try! FileManager.default.removeItem(atPath: path)
        try! FileManager.default.moveItem(atPath: joined, toPath: path)
    }

    /// A recording as a 16-bit stereo WAV: changing chords with a little hiss, like a room recording.
    static func wav(_ path: String, seconds: Int) {
        try? FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        let rate = 44_100.0
        let file = try! AVAudioFile(forWriting: URL(fileURLWithPath: path), settings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: rate, AVNumberOfChannelsKey: 2,
            AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false,
        ], commonFormat: .pcmFormatFloat32, interleaved: false)
        let chords: [[Double]] = [[261.6, 329.6, 392.0], [220.0, 261.6, 329.6], [174.6, 220.0, 261.6], [196.0, 246.9, 293.7]]
        var rng = SystemRandomNumberGenerator()
        let block = 44_100
        let buf = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(block))!
        for s in 0..<seconds {
            let notes = chords[(s / 2) % chords.count]
            for i in 0..<block {
                let t = Double(s * block + i) / rate
                let tone = notes.reduce(0) { $0 + sin(2 * .pi * $1 * t) } / 4 * (0.6 + 0.4 * sin(2 * .pi * 0.5 * t))
                let hiss = Double.random(in: -0.01...0.01, using: &rng)
                buf.floatChannelData![0][i] = Float(tone + hiss)
                buf.floatChannelData![1][i] = Float(tone * 0.9 + hiss)
            }
            buf.frameLength = AVAudioFrameCount(block)
            try! file.write(from: buf)
        }
    }

    /// A large screenshot-like PNG: a photo with captions.
    static func png(_ path: String) {
        let base = Photos.sample("Nature/Leaf.heic")
        let s = 2800 / base.extent.width
        let photo = base.transformed(by: .init(scaleX: s, y: s)).cropped(to: CGRect(x: 0, y: 0, width: 2800, height: 1800))
        let text = Photos.screenshot(["Field notes, page 12", "Leaf shape: oval, 6 cm"]).transformed(by: .init(scaleX: 1, y: 1))
        Photos.write(text.composited(over: photo), path)
    }

    /// A long log, as apps and tools write them.
    static func log(_ path: String, mb: Int) {
        try? FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: path, contents: nil)
        let h = FileHandle(forWritingAtPath: path)!
        var n = 0, written = 0
        let words = ["request", "served", "cache hit", "cache miss", "retry", "connected", "closed", "slow query", "user signed in", "job done"]
        while written < mb * 1_000_000 {
            var chunk = ""
            for _ in 0..<2000 {
                n += 1
                chunk += "2026-11-\(String(format: "%02d", n % 28 + 1)) 10:\(String(format: "%02d:%02d", n / 60 % 60, n % 60)).\(n % 1000) "
                    + "[worker-\(n % 8)] \(words[n * 7 % words.count]) id=\(n * 2654435761 % 1_000_003) took=\(n % 900)ms\n"
            }
            let d = Data(chunk.utf8)
            h.write(d)
            written += d.count
        }
        try? h.close()
    }

    /// Things worth shrinking, and look-alikes that must be left alone.
    static func fill(_ h: MadeUpHome) async {
        video(h.p("Movies/Holiday 2025.mov"))
        await addSound(h.p("Movies/Holiday 2025.mov"), seconds: 8)
        video(h.p("Movies/Screen recording 1440p.mov"), seconds: 5, width: 2560, height: 1440, bitrate: 45_000_000)
        video(h.p("Movies/Already small.mov"), hevc: true, bitrate: 24_000_000)
        wav(h.p("Music/Recordings/Interview.wav"), seconds: 70)
        png(h.p("Desktop/Field notes.png"))
        log(h.p("Documents/server-export.log"), mb: 24)
        // Inside a project, a Photos library and Library: never offered.
        try? FileManager.default.createDirectory(atPath: h.p("code/song-app"), withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: h.p("code/song-app/package.json"), contents: Data("{}".utf8))
        wav(h.p("code/song-app/assets/theme.wav"), seconds: 70)
        log(h.p("Library/Logs/SomeApp/huge.log"), mb: 22)
        log(h.p("Pictures/Photos Library.photoslibrary/resources/notes.log"), mb: 22)
    }
}
