import AppKit
import Foundation

/// The apps on this Mac, by bundle id ("com.spotify.client").
public struct AppIndex {
    public private(set) var ids: Set<String> = []
    let askSystem: Bool

    /// - Parameter running: bundle paths of apps that are open now, wherever they are.
    public init(_ place: Place, running: Set<String> = []) {
        askSystem = place.real
        var roots = place.appFolders
        if place.real { roots += ["/System/Applications", "/System/Applications/Utilities", "/Applications/Utilities"] }
        var bundles = Array(running)
        for root in roots {
            for e in Files.list(root) where e.isDir {
                if e.name.hasSuffix(".app") { bundles.append(root + "/" + e.name); continue }
                for s in Files.list(root + "/" + e.name) where s.isDir && s.name.hasSuffix(".app") {
                    bundles.append(root + "/\(e.name)/" + s.name)
                }
            }
        }
        for b in bundles {
            if let id = NSDictionary(contentsOfFile: b + "/Contents/Info.plist")?["CFBundleIdentifier"] as? String {
                ids.insert(id.lowercased())
            }
        }
    }

    static func vendor(_ id: String) -> String { id.split(separator: ".").prefix(2).joined(separator: ".") }

    /// True when an app on this Mac could be using folders named after `id`. Helpers and
    /// extensions ("com.foo.app.helper"), shared folders ("com.foo") and other apps from the
    /// same maker all count, so a folder is only called a leftover when nothing comes close.
    public func owns(_ id: String) -> Bool {
        let id = id.lowercased(), v = Self.vendor(id)
        if ids.contains(where: { $0 == id || id.hasPrefix($0 + ".") || $0.hasPrefix(id + ".") || Self.vendor($0) == v }) { return true }
        // macOS also knows apps kept elsewhere: in Downloads, on another disk, or not opened yet.
        guard askSystem else { return false }
        let parts = id.split(separator: ".")
        let tries = Set([id] + (parts.count > 3 ? [parts.prefix(3).joined(separator: ".")] : []))
        return tries.contains { !NSWorkspace.shared.urlsForApplications(withBundleIdentifier: $0).isEmpty }
    }
}

/// Folders in Library that belong to apps which are no longer on this Mac.
public enum Orphans {
    /// Folders that are not named after their app's bundle id. Name → the app's bundle ids.
    static let known: [String: [String]] = [
        "Code": ["com.microsoft.VSCode"], "Code - Insiders": ["com.microsoft.VSCodeInsiders"],
        "Cursor": ["com.todesktop.230313mzl4w4u92"], "Windsurf": ["com.exafunction.windsurf"],
        "Slack": ["com.tinyspeck.slackmacgap"], "discord": ["com.hnc.Discord"], "Spotify": ["com.spotify.client"],
        "zoom.us": ["us.zoom.xos"], "Steam": ["com.valvesoftware.steam"], "Figma": ["com.figma.Desktop"],
        "Notion": ["notion.id"], "Postman": ["com.postmanlabs.mac"], "Docker Desktop": ["com.docker.docker"],
        "Signal": ["org.whispersystems.signal-desktop"], "WhatsApp": ["net.whatsapp.WhatsApp", "desktop.WhatsApp"],
        "Telegram Desktop": ["com.tdesktop.Telegram"], "obsidian": ["md.obsidian"], "BraveSoftware": ["com.brave.Browser"],
        "Firefox": ["org.mozilla.firefox"], "Arc": ["company.thebrowser.Browser"], "Microsoft Edge": ["com.microsoft.edgemac"],
        "Vivaldi": ["com.vivaldi.Vivaldi"], "GitHub Desktop": ["com.github.GitHubClient"], "MongoDB Compass": ["com.mongodb.compass"],
        "Insomnia": ["com.insomnia.app"], "Loom": ["com.loom.desktop"], "Claude": ["com.anthropic.claudefordesktop"],
        "ChatGPT": ["com.openai.chat"], "Raycast": ["com.raycast.macos"], "UnityHub": ["com.unity3d.unityhub"],
    ]

    /// Reverse-DNS names that belong to tools and frameworks rather than one app.
    static let shared = ["org.sparkle-project", "com.crashlytics", "io.fabric", "com.plausiblelabs", "io.sentry", "org.swift.swiftpm",
                         "com.microsoft.dotnet", "org.carthage", "io.flutter", "com.github.cli", "org.llvm", "org.rust-lang", "org.python",
                         "org.nodejs", "com.google.android", "com.android", "org.chromium.chromedriver", "com.unity3d"]

    /// The app's bundle id, when a folder's name is one. Apple's own folders never count.
    public static func bundleID(_ root: String, _ name: String) -> String? {
        var n = name
        if root == "Saved Application State" {
            guard n.hasSuffix(".savedState") else { return nil }
            n = String(n.dropLast(".savedState".count))
        }
        if root == "Group Containers" {
            if n.hasPrefix("group.") { n = String(n.dropFirst(6)) }
            if let r = n.range(of: #"^[A-Z0-9]{10}\."#, options: .regularExpression) { n = String(n[r.upperBound...]) }
        }
        let lower = n.lowercased()
        guard !lower.contains("apple"), !lower.hasPrefix("systemgroup"),
              n.range(of: root == "Group Containers" ? #"^[a-z]{2,8}(\.[A-Za-z0-9_-]+)+$"# : #"^[a-z]{2,8}(\.[A-Za-z0-9_-]+){2,}$"#,
                      options: [.regularExpression, .caseInsensitive]) != nil,
              !shared.contains(where: { lower == $0.lowercased() || lower.hasPrefix($0.lowercased() + ".") }) else { return nil }
        return n
    }

    /// A name a person would recognise: "Discord data", "com.example.tool cache".
    public static func title(_ path: String) -> String {
        let name = (path as NSString).lastPathComponent
        let root = ((path as NSString).deletingLastPathComponent as NSString).lastPathComponent
        var app = name
        if known[name] != nil {
            app = name == "discord" ? "Discord" : name
        } else if let id = bundleID(root, name) {
            let last = String(id.split(separator: ".").last ?? "")
            app = last.count >= 3 && last.allSatisfy(\.isLetter) ? last.prefix(1).uppercased() + last.dropFirst() : id
        }
        let what = ["Caches": "cache", "Logs": "logs", "Application Support": "data", "Containers": "app data",
                    "Group Containers": "shared data", "HTTPStorages": "cookies", "WebKit": "web data",
                    "Saved Application State": "saved windows"][root] ?? "data"
        return "\(app) \(what)"
    }
}

extension Scanner {
    /// Finds Library folders of apps that are gone. Runs before the cache scan, so a removed
    /// app's cache is listed once, as a leftover.
    func scanOrphans() {
        let apps = AppIndex(place, running: running)
        let lib = place.home + "/Library"
        for root in Guard.orphanRoots.sorted() {
            for e in Files.list(lib + "/" + root) where e.isDir {
                if stop() { return }
                let path = lib + "/\(root)/" + e.name
                let owners: [String]
                if let id = Orphans.bundleID(root, e.name) { owners = [id] }
                else if let ids = Orphans.known[e.name], root == "Application Support" { owners = ids }
                else { continue }
                if owners.contains(where: apps.owns) || isSkipped(path) { continue }
                let m = Files.measure(path, stop: stop)
                tick(m.files)
                let used = Date(timeIntervalSince1970: m.newest)
                // Something changed it lately, so something still uses it.
                guard m.bytes >= Int64(settings.cacheMinMB) * 1_000_000, idle(used) >= 30 else { continue }
                let throwaway = ["Caches", "Logs", "HTTPStorages", "WebKit", "Saved Application State"].contains(root)
                var safety: Safety = throwaway && idle(used) >= 90 ? .safe : .review
                var why = "No app on this Mac uses it, as far as SpaceKeeper can tell, and nothing has changed it for \(idle(used)) days."
                if root.hasSuffix("Containers"), Files.list(path + "/Data/Documents").contains(where: { $0.name != ".DS_Store" }) {
                    safety = .careful
                    why += " It holds documents, which may be things you made in that app."
                }
                orphanPaths.insert(path)
                add(path, .orphan, safety, bytes: m.bytes, lastUsed: used, why: why,
                    getBack: throwaway ? "If you install the app again, it makes this again."
                        : "If you install the app again, it starts fresh, without its old settings or anything saved inside it.")
            }
        }
    }
}
