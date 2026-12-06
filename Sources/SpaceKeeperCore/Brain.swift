import Foundation

/// The learner. A small logistic regression that starts with sensible opinions and shifts them each
/// time you clear, keep or put back something. It only orders things and unticks them;
/// it cannot make an item "safe" or reach past the guard.
public struct Brain: Codable, Sendable {
    public private(set) var learned: [String: Double] = [:]
    public private(set) var lessons = 0
    public init() {}

    static let start: [String: Double] = [
        "base": -0.6,
        "idle": 1.6, "size": 0.5, "can be made again": 1.2, "in a project": -0.6, "in iCloud": -0.5,
        "kind cache": 0.8, "kind leftover": 0.7, "kind installer": 0.9, "kind duplicate": 1.2, "kind bigUnused": -0.5, "kind app": -0.3,
        "kind tools": 0.5, "kind orphan": 0.9, "kind similar": 0.2,
        "in Downloads": 0.6, "in Desktop": 0.1, "in Documents": -0.4, "in Pictures": -0.9, "in Movies": -0.2, "in Music": -0.3,
        "type video": -0.1, "type photo": -0.8, "type document": -0.6, "type disk image": 0.6, "type archive": 0.3,
        "type AI model": 0.1, "type audio": -0.2,
        "named like a copy": 0.8, "named like a leftover": 0.5, "named like something important": -2.2,
    ]

    /// Words the app shows for each signal.
    static func words(_ f: String) -> String {
        switch f {
        case "idle": "how long it has been unused"
        case "size": "how big it is"
        case "kind cache": "it is a cache"
        case "kind leftover": "it is project leftovers"
        case "kind installer": "it is an installer or archive"
        case "kind duplicate": "another copy stays"
        case "kind bigUnused": "it may be the only copy"
        case "kind app": "it is an app"
        case "kind tools": "it is an older tool version"
        case "kind orphan": "its app is gone"
        case "kind similar": "a better copy stays"
        case let s where s.hasPrefix("in ") && s != "in a project" && s != "in iCloud": "it is " + s
        case let s where s.hasPrefix("type "): "it is " + (s.hasSuffix("AI model") ? "an " : "a ") + s.dropFirst(5) + " file"
        case let s where s.hasPrefix("from "): "your choices about " + s.dropFirst(5)
        case let s where s.hasPrefix("named"): "it is " + s
        case "can be made again": "it can be made or downloaded again"
        default: "it is " + f
        }
    }

    static let types: [String: Set<String>] = [
        "video": ["mp4", "mov", "mkv", "avi", "m4v", "webm", "wmv", "ts"],
        "photo": ["jpg", "jpeg", "png", "heic", "raw", "cr2", "nef", "arw", "dng", "tiff", "psd"],
        "audio": ["mp3", "wav", "m4a", "flac", "aiff", "aac"],
        "document": ["pdf", "doc", "docx", "xls", "xlsx", "ppt", "pptx", "key", "pages", "numbers", "txt", "md", "csv"],
        "disk image": ["dmg", "iso", "pkg", "mpkg", "xip", "img"],
        "archive": ["zip", "tar", "gz", "tgz", "xz", "bz2", "7z", "rar"],
        "AI model": ["gguf", "safetensors", "ckpt", "pt", "pth", "onnx", "mlmodel", "bin"],
    ]

    static let important = #"(passport|aadhaar|aadhar|\bpan\b|licen[cs]e|certificate|marksheet|degree|diploma|invoice|receipt|contract|agreement|\btax\b|\bitr\b|form.?16|payslip|salary|resume|\bcv\b|medical|insurance|\bwill\b|wedding|birthday|family|thesis|backup|portfolio)"#
    static let leftoverWords = #"(\btemp\b|\btmp\b|untitled|screen ?recording|\btest\b|\bold\b|setup|installer)"#

    /// Underscores and dashes count as spaces, so "tax_2024" reads as "tax 2024".
    static func plainWords(_ name: String) -> String {
        name.lowercased().replacingOccurrences(of: "[_\\-.]", with: " ", options: .regularExpression)
    }
    static func soundsImportant(_ name: String) -> Bool {
        plainWords(name).range(of: important, options: .regularExpression) != nil
    }

    static func signals(_ f: Finding, now: Date) -> [String: Double] {
        var x: [String: Double] = ["base": 1, "kind \(f.kind.rawValue)": 1]
        x["idle"] = min(Double(f.idleDays(now: now) ?? 0) / 365, 2) / 2
        x["size"] = min(max(log10(Double(max(f.bytes, 1)) / 1e7), 0), 3) / 3
        if [.cache, .leftover, .tools].contains(f.kind) { x["can be made again"] = f.safety == .safe ? 1 : f.safety == .review ? 0.5 : 0 }
        if f.inProject && f.kind != .leftover { x["in a project"] = 1 }
        if f.inCloud { x["in iCloud"] = 1 }
        if ![.cache, .leftover, .app, .lookOnly, .tools, .orphan].contains(f.kind) {
            for place in ["Downloads", "Desktop", "Documents", "Pictures", "Movies", "Music"] where f.path.contains("/\(place)/") {
                x["in \(place)"] = 1
                break
            }
            let ext = (f.name as NSString).pathExtension.lowercased()
            if let t = types.first(where: { $0.value.contains(ext) })?.key { x["type \(t)"] = 1 }
            if Rules.looksLikeCopy(f.name) { x["named like a copy"] = 1 }
            if soundsImportant(f.name) { x["named like something important"] = 1 }
            else if plainWords(f.name).range(of: leftoverWords, options: .regularExpression) != nil { x["named like a leftover"] = 1 }
        }
        // Where it comes from, so that "always keep Spotify's cache" can be learned on its own.
        switch f.kind {
        case .cache where f.path.contains("/Application Support/"): x["from \((f.folder as NSString).lastPathComponent)"] = 1
        case .cache, .leftover, .app, .orphan, .tools: x["from \(f.name)"] = 1
        default: break
        }
        return x
    }

    private func weight(_ s: String) -> Double { (Self.start[s] ?? 0) + (learned[s] ?? 0) }

    public func score(_ f: Finding, now: Date = Date()) -> Double {
        let z = Self.signals(f, now: now).reduce(0) { $0 + weight($1.key) * $1.value }
        return 1 / (1 + exp(-z))
    }

    /// The signals that moved the score most, in plain words. `up` means "more likely clutter".
    public func reasons(_ f: Finding, now: Date = Date()) -> [(up: Bool, text: String)] {
        Self.signals(f, now: now).filter { $0.key != "base" }
            .map { (effect: weight($0.key) * $0.value, key: $0.key) }
            .filter { abs($0.effect) > 0.15 }
            .sorted { (abs($0.effect), $0.key) > (abs($1.effect), $1.key) }
            .prefix(4).map { ($0.effect > 0, Self.words($0.key)) }
    }

    public enum Choice: Sendable { case cleared, kept, putBack }

    public mutating func learn(_ f: Finding, _ choice: Choice, now: Date = Date()) {
        let target = choice == .cleared ? 1.0 : 0.0
        let rate = choice == .putBack ? 1.0 : 0.5 // putting something back is a strong "you were wrong"
        let miss = target - score(f, now: now)
        for (s, v) in Self.signals(f, now: now) where s != "base" {
            let limit = 3.0
            learned[s] = min(limit, max(-limit, (learned[s] ?? 0) * 0.995 + rate * miss * v))
        }
        lessons += 1
    }
}

public enum Planner {
    /// What is ticked when a scan ends: safe by the rules, and the learner agrees.
    public static func ticked(_ all: [Finding]) -> Set<String> {
        Set(all.filter { $0.safety == .safe && $0.score >= 0.5 }.map(\.id))
    }

    /// The gentlest way to free a target amount: safe things first, then the likeliest clutter.
    /// Anything marked "be careful" is never picked.
    public static func pick(_ all: [Finding], target: Int64) -> (ids: Set<String>, bytes: Int64) {
        let order = all.filter { $0.safety <= .review && ($0.safety == .safe ? $0.score >= 0.5 : $0.score >= 0.35) }
            .sorted { a, b in
                a.safety != b.safety ? a.safety < b.safety
                    : a.safety == .safe ? (a.bytes, b.path) > (b.bytes, a.path) : (a.score, b.path) > (b.score, a.path)
            }
        var ids = Set<String>(), bytes: Int64 = 0
        for f in order where bytes < target {
            ids.insert(f.id)
            bytes += f.bytes
        }
        return (ids, bytes)
    }
}
