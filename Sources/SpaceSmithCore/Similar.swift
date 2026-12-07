import Foundation
import ImageIO
import Vision

/// Finds photos and screenshots that look almost the same, with Apple's on-device image AI.
/// Each picture gets a "feature print": numbers that describe what is in it. Two pictures whose
/// prints are very close are near copies: a burst, an edit, a re-saved or resized copy.
/// Screenshots must also show the same text, so two screenshots of different invoices never match.
public struct Similar {
    let scanner: Scanner

    static let types: Set<String> = ["jpg", "jpeg", "png", "heic", "heif", "tif", "tiff", "webp"]
    /// Measured on macOS's own sample photos: small edits and re-saves score 0.08 to 0.45, while
    /// the closest pair of different photos scored 0.59. This keeps well clear of that.
    static let near: Float = 0.35
    /// For screenshots whose text matches word for word and number for number.
    static let textNear: Float = 0.5
    static let most = 20_000

    final class Pic {
        let path: String
        let st: stat
        var date = 0.0, w = 0, h = 0, shot = false
        var print: VNFeaturePrintObservation?
        lazy var words: Set<String> = Similar.words(path)
        lazy var beauty: Float = Similar.beauty(path)
        init(_ c: Scanner.Candidate) { path = c.path; st = c.st }
        var aspect: Double { Double(w) / Double(max(h, 1)) }
    }

    func find() {
        let pics = scanner.photos
            .filter { scanner.findings[$0.path]?.kind != .duplicate }
            .sorted { $0.st.st_mtimespec.tv_sec > $1.st.st_mtimespec.tv_sec }
            .prefix(Self.most).map(Pic.init)
        guard pics.count > 1 else { return }
        let lock = NSLock()
        var done = 0
        DispatchQueue.concurrentPerform(iterations: pics.count) { i in
            if scanner.stop() { return }
            // Image work leaves memory for macOS to free later in batches. The scan is one long job, so
            // without this every decoded picture would stay in memory until the scan ends.
            autoreleasepool { Self.look(pics[i]) }
            lock.withLock {
                done += 1
                if done % 100 == 0 { scanner.stage("Comparing photos: \(done.formatted()) of \(pics.count.formatted())") }
            }
        }
        scanner.tick(pics.count)
        if scanner.stop() { return }

        let ok = pics.indices.filter { pics[$0].print != nil }
        var parent = Array(pics.indices)
        func root(_ i: Int) -> Int { var i = i; while parent[i] != i { parent[i] = parent[parent[i]]; i = parent[i] }; return i }
        func consider(_ a: Int, _ b: Int) {
            guard root(a) != root(b), alike(pics[a], pics[b]) else { return }
            parent[root(a)] = root(b)
        }
        // Near copies are taken close together, or kept in the same folder.
        let byDate = ok.sorted { pics[$0].date < pics[$1].date }
        for (n, i) in byDate.enumerated() {
            var m = n + 1
            while m < byDate.count && pics[byDate[m]].date - pics[i].date <= 7200 { consider(i, byDate[m]); m += 1 }
        }
        for (_, same) in Dictionary(grouping: ok, by: { (pics[$0].path as NSString).deletingLastPathComponent }) where same.count <= 1500 {
            for x in same.indices { for y in same.indices where y > x { consider(same[x], same[y]) } }
            if scanner.stop() { return }
        }

        for (_, members) in Dictionary(grouping: ok, by: root) where members.count > 1 {
            let set = members.map { pics[$0] }
            let keeper = set.max { better($1, than: $0) }!
            for p in set where p !== keeper && alike(p, keeper) { add(p, keeper: keeper) }
        }
    }

    private func distance(_ a: Pic, _ b: Pic) -> Float {
        var d: Float = 9
        guard let pa = a.print, let pb = b.print, (try? pa.computeDistance(&d, to: pb)) != nil else { return 9 }
        return d
    }

    private func alike(_ a: Pic, _ b: Pic) -> Bool {
        guard abs(a.aspect - b.aspect) / max(a.aspect, b.aspect) <= 0.2 else { return false }
        let d = distance(a, b)
        guard d < Self.textNear else { return false }
        if !(a.shot || b.shot) { return d < Self.near }
        // Screenshots of text look alike to the image AI even when they say different things. Matching
        // text is the stronger proof, so with real text on both a looser picture match is enough.
        guard Self.sameText(a.words, b.words) else { return false }
        return d < (a.words.count >= 3 ? Self.textNear : Self.near)
    }

    /// Bigger picture first, then the one the image AI finds better, then the bigger file, then the one filed away.
    private func better(_ a: Pic, than b: Pic) -> Bool {
        let pa = Double(a.w * a.h), pb = Double(b.w * b.h)
        if pa > pb * 1.15 || pb > pa * 1.15 { return pa > pb }
        if abs(a.beauty - b.beauty) > 0.1 { return a.beauty > b.beauty }
        if Double(a.st.st_size) > Double(b.st.st_size) * 1.1 || Double(b.st.st_size) > Double(a.st.st_size) * 1.1 { return a.st.st_size > b.st.st_size }
        let wa = Duplicates.worth(a.path, home: scanner.place.home), wb = Duplicates.worth(b.path, home: scanner.place.home)
        if wa != wb { return wa > wb }
        return (a.date, a.path) < (b.date, b.path)
    }

    private func reason(_ k: Pic, _ p: Pic) -> String {
        let pk = Double(k.w * k.h), pp = Double(p.w * p.h)
        if pk > pp * 1.15 { return " That one is larger: \(k.w) × \(k.h)." }
        if k.beauty - p.beauty > 0.1 { return " The on-device image AI rates that one better." }
        if Double(k.st.st_size) > Double(p.st.st_size) * 1.1 { return " That one is the bigger file, so it is likely the better copy." }
        return ""
    }

    private func add(_ p: Pic, keeper k: Pic) {
        let onDisk = Int64(p.st.st_blocks) * 512
        let bytes = Files.sharing(p.path).map { min($0.own, onDisk) } ?? onDisk
        scanner.forget(p.path)
        scanner.add(p.path, .similar, .review, bytes: bytes, lastUsed: scanner.lastUsed(p.path, p.st),
                    why: "Looks almost the same as \(scanner.place.short(k.path)), which stays." + reason(k, p),
                    getBack: "It is not an exact copy, so compare the two before you clear it.", keeper: k.path)
    }

    // MARK: Looking at one picture

    public static func source(_ path: String) -> CGImageSource? {
        guard let data = Files.quietData(path) else { return nil }
        return CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary)
    }

    public static func image(_ path: String, _ px: Int) -> CGImage? {
        guard let src = source(path) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(src, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: px,
                                                            kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceShouldCache: false] as CFDictionary)
    }

    static func look(_ p: Pic) {
        guard let src = source(p.path), let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
              let w = props[kCGImagePropertyPixelWidth] as? Int, let h = props[kCGImagePropertyPixelHeight] as? Int,
              min(w, h) >= 400, let thumb = image(p.path, 300) else { return }
        // Width and height as the picture is shown, after turning it the right way up.
        let turned = thumb.width < thumb.height
        (p.w, p.h) = turned == (w < h) ? (w, h) : (h, w)
        let exif = props[kCGImagePropertyExifDictionary] as? [CFString: Any]
        let tiff = props[kCGImagePropertyTIFFDictionary] as? [CFString: Any]
        let f = DateFormatter()
        f.dateFormat = "yyyy:MM:dd HH:mm:ss"
        p.date = (exif?[kCGImagePropertyExifDateTimeOriginal] as? String).flatMap(f.date)?.timeIntervalSince1970
            ?? Files.seconds(p.st.st_birthtimespec)
        let name = (p.path as NSString).lastPathComponent.lowercased()
        p.shot = name.range(of: #"screen ?shot|cleanshot|screen recording|simulator screen"#, options: .regularExpression) != nil
            || (name.hasSuffix(".png") && tiff?[kCGImagePropertyTIFFMake] == nil)
        let r = VNGenerateImageFeaturePrintRequest()
        try? VNImageRequestHandler(cgImage: thumb).perform([r])
        p.print = r.results?.first
    }

    /// The words in a picture, read on this Mac.
    static func words(_ path: String) -> Set<String> { autoreleasepool { readWords(path) } }

    private static func readWords(_ path: String) -> Set<String> {
        guard let img = image(path, 1600) else { return [] }
        let r = VNRecognizeTextRequest()
        r.recognitionLevel = .accurate
        r.usesLanguageCorrection = false
        try? VNImageRequestHandler(cgImage: img).perform([r])
        let text = (r.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: " ").lowercased()
        return Set(text.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init).filter { $0.count >= 2 })
    }

    /// Same text: every number the same, and nearly all the words.
    static func sameText(_ a: Set<String>, _ b: Set<String>) -> Bool {
        if a.isEmpty && b.isEmpty { return true }
        let numbers = { (s: Set<String>) in s.filter { $0.contains(where: \.isNumber) } }
        guard numbers(a) == numbers(b) else { return false }
        return Double(a.intersection(b).count) / Double(max(a.union(b).count, 1)) >= 0.9
    }

    static func beauty(_ path: String) -> Float { autoreleasepool { rate(path) } }

    private static func rate(_ path: String) -> Float {
        guard let img = image(path, 512) else { return 0 }
        let r = VNCalculateImageAestheticsScoresRequest()
        try? VNImageRequestHandler(cgImage: img).perform([r])
        return r.results?.first?.overallScore ?? 0
    }
}
