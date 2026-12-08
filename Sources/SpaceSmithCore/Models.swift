import Foundation

public enum Kind: String, Codable, CaseIterable, Sendable {
    case cache, leftover, tools, orphan, installer, duplicate, similar, bigUnused, app, lookOnly
    /// The original of a file SpaceSmith made smaller. It only ever appears in Trash history.
    case shrunk

    /// The kinds that have a page of their own.
    public static var pages: [Kind] { allCases.filter { $0 != .shrunk } }

    public var title: String {
        switch self {
        case .cache: "Caches and logs"
        case .leftover: "Project leftovers"
        case .tools: "Old tool versions"
        case .orphan: "Leftovers of removed apps"
        case .installer: "Installers and archives"
        case .duplicate: "Duplicate files"
        case .similar: "Similar photos"
        case .bigUnused: "Big files not used"
        case .app: "Apps not opened"
        case .lookOnly: "Worth a look"
        case .shrunk: "Originals of shrunk files"
        }
    }
    public var blurb: String {
        switch self {
        case .cache: "Files that apps and tools keep to save time. They are made or downloaded again when needed."
        case .leftover: "Packages and build output in projects you have not changed for a while."
        case .tools: "Older versions of developer tools, such as Node, Python and Android emulator images. Your default and newest versions stay."
        case .orphan: "Data that apps left behind after they were removed. No app on this Mac uses it."
        case .installer: "Disk images and installers you have finished with, and zips you have already opened."
        case .duplicate: "Files that match another file byte for byte. One copy always stays."
        case .similar: "Photos and screenshots that look almost the same as another one. The best one of each set stays."
        case .bigUnused: "Large files you have not opened for a long time."
        case .app: "Apps you have not opened for a long time."
        case .lookOnly: "Large app folders. SpaceSmith never removes these; clear them inside the app they belong to."
        case .shrunk: "Originals of files SpaceSmith made smaller, kept in the Trash until you are sure."
        }
    }
    public var symbol: String {
        switch self {
        case .cache: "arrow.triangle.2.circlepath"
        case .leftover: "hammer"
        case .tools: "wrench.and.screwdriver"
        case .orphan: "puzzlepiece.extension"
        case .installer: "shippingbox"
        case .duplicate: "square.on.square"
        case .similar: "photo.on.rectangle.angled"
        case .bigUnused: "clock.arrow.circlepath"
        case .app: "app.dashed"
        case .lookOnly: "eye"
        case .shrunk: "arrow.down.right.and.arrow.up.left"
        }
    }
}

/// How much care an item needs. The fixed rules set this; nothing the app learns can loosen it.
public enum Safety: Int, Codable, Comparable, Sendable {
    case safe, review, careful, lookOnly
    public static func < (a: Safety, b: Safety) -> Bool { a.rawValue < b.rawValue }
    public var title: String {
        switch self {
        case .safe: "Likely safe"
        case .review: "Check first"
        case .careful: "Be careful"
        case .lookOnly: "Look only"
        }
    }
}

/// Which exact file this was when it was scanned.
public struct Stamp: Codable, Hashable, Sendable {
    public var dev: Int32
    public var inode: UInt64
    public var size: Int64
    public var mtime: Double
    public init(_ st: stat) {
        dev = st.st_dev
        inode = st.st_ino
        size = st.st_size
        mtime = Double(st.st_mtimespec.tv_sec) + Double(st.st_mtimespec.tv_nsec) / 1e9
    }
}

public struct Finding: Identifiable, Codable, Hashable, Sendable {
    public var id: String { path }
    public var path: String
    public var kind: Kind
    public var safety: Safety
    /// Bytes that come back once the item is deleted for good.
    public var bytes: Int64
    public var lastUsed: Date?
    public var why: String
    public var getBack: String
    public var stamp: Stamp
    public var inCloud = false
    public var inProject = false
    /// For a duplicate: the copy that stays. For a shrunk original: the smaller copy.
    public var keeper: String?
    /// For a shrunk original: the smaller copy as it was made, so it is only removed if unchanged.
    public var made: Stamp?
    /// 0 to 1: how likely you are to want this gone, from the learner.
    public var score = 0.5

    public init(path: String, kind: Kind, safety: Safety, bytes: Int64, lastUsed: Date?, why: String, getBack: String, stamp: Stamp) {
        self.path = path
        self.kind = kind
        self.safety = safety
        self.bytes = bytes
        self.lastUsed = lastUsed
        self.why = why
        self.getBack = getBack
        self.stamp = stamp
    }

    public var name: String { (path as NSString).lastPathComponent }
    public var folder: String { (path as NSString).deletingLastPathComponent }
    /// A name a person would recognise: "Slack cache" instead of "Cache".
    public var title: String {
        let parent = (folder as NSString).lastPathComponent
        switch kind {
        case .app: return (name as NSString).deletingPathExtension
        case .orphan: return Orphans.title(path)
        case .tools: return Tools.title(path)
        case .leftover: return "\(parent): \(name)"
        case .cache where path.contains("/Application Support/MobileSync/"): return "iPhone or iPad backup"
        case .cache where path.contains("/Application Support/"):
            return name == "Cache" ? "\(parent) cache" : "\(parent): \(name)"
        case .cache where path.contains("/Library/Logs/"): return "\(name) logs"
        case .cache:
            let known = ["/.npm/_cacache": "npm downloads", "/.npm/_npx": "npx tools", "/.gradle/caches": "Gradle downloads",
                         "/.gradle/wrapper/dists": "Gradle versions", "/.m2/repository": "Maven packages",
                         "/.cargo/registry/cache": "Cargo downloads", "/.cargo/registry/src": "Cargo unpacked packages",
                         "/.bun/install/cache": "Bun downloads", "/.nuget/packages": "NuGet packages", "/.pub-cache": "Dart packages",
                         "/.pnpm-store": "pnpm store", "/pnpm/store": "pnpm store", "/.yarn/cache": "Yarn downloads",
                         "/.yarn/berry/cache": "Yarn downloads", "/.ollama/models": "Ollama models", "/.lmstudio/models": "LM Studio models",
                         "/Caches/ms-playwright": "Playwright browsers", "/.cache/huggingface": "Hugging Face models",
                         "/CoreSimulator/Caches": "Simulator cache"]
            return known.first { path.hasSuffix($0.key) }?.value ?? name
        default: return name
        }
    }
    public func idleDays(now: Date = Date()) -> Int? {
        lastUsed.map { max(0, Int(now.timeIntervalSince($0) / 86400)) }
    }
}

public struct Preferences: Codable, Equatable, Sendable {
    public var bigMB = 100
    public var unusedDays = 180
    public var leftoverDays = 60
    public var duplicateMinMB = 1
    public var cacheMinMB = 20
    /// Folders to leave alone completely.
    public var skip: [String] = []
    public var dailyCheck = false
    public var autoClean = false
    public var lowSpaceGB = 15
    /// Free space and one-click clearing in the menu bar.
    public var menuBar = true
    /// Start in the menu bar when you log in.
    public var openAtLogin = false
    public init() {}

    // Settings saved by an older version keep working when a field is added.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = Preferences()
        bigMB = try c.decodeIfPresent(Int.self, forKey: .bigMB) ?? d.bigMB
        unusedDays = try c.decodeIfPresent(Int.self, forKey: .unusedDays) ?? d.unusedDays
        leftoverDays = try c.decodeIfPresent(Int.self, forKey: .leftoverDays) ?? d.leftoverDays
        duplicateMinMB = try c.decodeIfPresent(Int.self, forKey: .duplicateMinMB) ?? d.duplicateMinMB
        cacheMinMB = try c.decodeIfPresent(Int.self, forKey: .cacheMinMB) ?? d.cacheMinMB
        skip = try c.decodeIfPresent([String].self, forKey: .skip) ?? d.skip
        dailyCheck = try c.decodeIfPresent(Bool.self, forKey: .dailyCheck) ?? d.dailyCheck
        autoClean = try c.decodeIfPresent(Bool.self, forKey: .autoClean) ?? d.autoClean
        lowSpaceGB = try c.decodeIfPresent(Int.self, forKey: .lowSpaceGB) ?? d.lowSpaceGB
        menuBar = try c.decodeIfPresent(Bool.self, forKey: .menuBar) ?? d.menuBar
        openAtLogin = try c.decodeIfPresent(Bool.self, forKey: .openAtLogin) ?? d.openAtLogin
    }
}

/// Where everything lives. Tests and the demo point this at a made-up home folder.
public struct Place: Sendable {
    public var home: String
    public var appFolders: [String]
    public var real: Bool
    public init(home: String = NSHomeDirectory(), real: Bool = true) {
        self.home = home
        self.real = real
        self.appFolders = real ? ["/Applications", home + "/Applications"] : [home + "/Applications"]
    }
    public var support: String { home + "/Library/Application Support/SpaceSmith" }
    /// Where it was kept when the app was called SpaceKeeper. Moved to `support` on first start.
    public var oldSupport: String { home + "/Library/Application Support/SpaceKeeper" }
    public func short(_ path: String) -> String {
        path == home ? "~" : path.hasPrefix(home + "/") ? "~" + path.dropFirst(home.count) : path
    }
}

public func sizeText(_ bytes: Int64) -> String {
    let f = ByteCountFormatter()
    f.countStyle = .file
    return f.string(fromByteCount: bytes)
}

public func idleText(_ days: Int?) -> String {
    guard let d = days else { return "unknown" }
    switch d {
    case 0: return "today"
    case 1: return "yesterday"
    case 2..<60: return "\(d) days ago"
    case 60..<730: return "\(d / 30) months ago"
    default: return "\(d / 365) years ago"
    }
}
