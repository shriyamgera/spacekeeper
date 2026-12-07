import Foundation

/// The last word on what may be moved. It knows nothing about scores or the AI, and it runs
/// again on every item at the moment of moving, whatever the scan said earlier.
public struct Guard {
    public let place: Place
    /// The apps on this Mac, read the first time an app's folder is checked.
    let apps: Later<AppIndex>
    public init(_ place: Place) {
        self.place = place
        apps = Later { AppIndex(place) }
    }

    /// Folders SpaceSmith never looks inside.
    static let neverEnter: Set<String> = [
        ".git", ".svn", ".hg", ".ssh", ".gnupg", ".aws", ".kube", ".docker", ".config", ".password-store",
        ".Trash", "Keychains", "Mobile Documents", "CloudStorage",
    ]
    /// Bundles that hold a library of your own things.
    static let libraryBundles: Set<String> = [
        "photoslibrary", "musiclibrary", "tvlibrary", "imovielibrary", "fcpbundle", "theater", "photolibrary",
        "migratedphotolibrary", "aplibrary", "logicx", "band", "sparsebundle", "backupbundle", "backupdb",
    ]
    /// Keys, wallets and password stores.
    static let secretTypes: Set<String> = [
        "pem", "key", "p12", "pfx", "kdbx", "kdb", "keychain", "keychain-db", "ppk", "asc", "gpg", "wallet", "jks",
        "keystore", "mobileprovision", "1pux", "agilekeychain", "opvault",
    ]
    static let secretNames: Set<String> = [".env", "wallet.dat", "id_rsa", "id_ed25519", "credentials.json"]

    static let standardFolders: Set<String> = [
        "Desktop", "Documents", "Downloads", "Movies", "Music", "Pictures", "Public", "Library", "Applications", "Sites",
    ]

    /// Cache folder names that Electron and Chromium apps use inside Application Support.
    static let appCacheNames: Set<String> = [
        "Cache", "Code Cache", "GPUCache", "CachedData", "CachedExtensionVSIXs", "DawnCache", "DawnGraphiteCache",
        "DawnWebGPUCache", "ShaderCache", "GrShaderCache",
    ]

    /// Hidden folders in the home folder that hold only things a tool can download again.
    static let hiddenRoots: [String] = [
        ".npm/_cacache", ".npm/_npx", ".gradle/caches", ".gradle/wrapper/dists", ".m2/repository",
        ".cargo/registry/cache", ".cargo/registry/src", ".bun/install/cache", ".nuget/packages", ".pub-cache",
        ".pnpm-store", ".yarn/cache", ".yarn/berry/cache", ".ollama/models", ".lmstudio/models",
        ".gradle/daemon", ".cargo/git/checkouts", ".cargo/git/db", ".cocoapods/repos", ".android/cache",
    ]

    /// Where conda keeps its downloads and environments.
    static let condaRoots = ["miniconda3", "anaconda3", "miniforge3", "mambaforge", "opt/miniconda3", "opt/anaconda3", ".conda"]

    /// Folders whose direct children are one version of a tool each.
    static let toolRoots: [String] = [
        ".nvm/versions/node", ".volta/tools/image/node", ".local/share/fnm/node-versions", "Library/Application Support/fnm/node-versions",
        ".pyenv/versions", ".rbenv/versions", ".rustup/toolchains", "Library/Android/sdk/system-images",
    ] + condaRoots.map { $0 + "/envs" }

    /// Library folders whose direct children are named after the app they belong to.
    static let orphanRoots: Set<String> = [
        "Caches", "Logs", "Application Support", "Containers", "Group Containers", "HTTPStorages", "WebKit", "Saved Application State",
    ]

    static func isSecret(_ name: String) -> Bool {
        secretNames.contains(name.lowercased()) || name.lowercased().hasPrefix(".env.")
            || secretTypes.contains((name as NSString).pathExtension.lowercased())
    }

    /// nil when the path may be moved; otherwise the reason it may not.
    public func refusal(_ path: String, kind: Kind) -> String? {
        if kind == .lookOnly { return "SpaceSmith only shows this one" }
        guard path.hasPrefix("/"), !path.hasSuffix("/"), !path.contains("//"),
              !path.split(separator: "/").contains(where: { $0 == ".." || $0 == "." }) else { return "odd path" }
        guard let st = Files.info(path) else { return "it is no longer there" }
        if st.st_mode & S_IFMT == S_IFLNK { return "it is a link, not a real file" }

        // A link in a parent folder could point the move somewhere else.
        let parent = (path as NSString).deletingLastPathComponent
        guard let real = realpath(parent, nil) else { return "its folder cannot be read" }
        defer { free(real) }
        guard String(cString: real) == parent else { return "its folder is a link" }

        if st.st_flags & UInt32(SF_RESTRICTED | SF_IMMUTABLE | UF_IMMUTABLE) != 0 { return "it is locked" }

        let parts = path.split(separator: "/").map(String.init)
        let name = parts.last!

        if kind == .app {
            guard name.hasSuffix(".app"), place.appFolders.contains(where: { path.hasPrefix($0 + "/") }) else {
                return "it is not an app in an Applications folder"
            }
            return nil
        }

        guard path.hasPrefix(place.home + "/") else { return "it is outside your home folder" }
        guard st.st_uid == getuid() else { return "it belongs to another user" }
        guard let homeStat = Files.info(place.home), homeStat.st_dev == st.st_dev else { return "it is on another disk" }
        let inside = path.dropFirst(place.home.count + 1).split(separator: "/").map(String.init)

        if inside.count == 1 && Self.standardFolders.contains(inside[0]) { return "it is one of your main folders" }
        if let bad = inside.first(where: { Self.neverEnter.contains($0) }) { return "\(bad) is off limits" }
        if inside.contains(where: { Self.libraryBundles.contains(($0 as NSString).pathExtension.lowercased()) }) {
            return "it is a library of your own things"
        }
        for own in [place.support, place.oldSupport] where path == own || path.hasPrefix(own + "/") || own.hasPrefix(path + "/") {
            return "it belongs to SpaceSmith"
        }
        if Bundle.main.bundlePath == path || Bundle.main.bundlePath.hasPrefix(path + "/") { return "SpaceSmith runs from here" }

        let rel = inside.joined(separator: "/")
        if kind == .tools {
            guard st.st_mode & S_IFMT == S_IFDIR, Self.toolRoots.contains(where: { (rel as NSString).deletingLastPathComponent == $0 }) else {
                return "it is not one version of a tool"
            }
            return nil
        }
        if kind == .orphan {
            guard inside.count == 3, inside[0] == "Library", Self.orphanRoots.contains(inside[1]), st.st_mode & S_IFMT == S_IFDIR else {
                return "it is not an app's own folder"
            }
            let owners = Orphans.bundleID(inside[1], inside[2]).map { [$0] } ?? (inside[1] == "Application Support" ? Orphans.known[inside[2]] : nil)
            guard let owners else { return "it is not an app's own folder" }
            return owners.contains(where: apps.value.owns) ? "its app is on this Mac" : nil
        }
        if inside[0] == "Library" { return kind == .cache ? libraryRefusal(inside) : "this part of Library is off limits" }
        if kind == .cache && Self.condaRoots.contains(where: { rel == $0 + "/pkgs" }) { return nil }
        if inside[0].hasPrefix(".") {
            if inside[0] == ".cache" && inside.count == 2 && kind == .cache { return nil }
            return kind == .cache && Self.hiddenRoots.contains(rel) ? nil : "hidden settings folders are off limits"
        }
        if kind == .cache { return "it is not in a cache folder" }
        if Self.isSecret(name) { return "it looks like a key or a password file" }
        if st.st_mode & S_IFMT == S_IFDIR && kind != .leftover { return "only single files can be moved from here" }
        if kind == .leftover && !Rules.isLeftover(path) { return "it no longer looks like project leftovers" }
        return nil
    }

    private func libraryRefusal(_ p: [String]) -> String? {
        let no = "this part of Library is off limits"
        guard p.count >= 3 else { return no }
        switch p[1] {
        case "Caches", "Logs":
            return p.count == 3 && !p[2].hasPrefix("com.apple.") ? nil : no
        case "Developer":
            let rel = p.dropFirst(2).joined(separator: "/")
            let ok = ["Xcode/DerivedData/", "Xcode/iOS DeviceSupport/", "Xcode/watchOS DeviceSupport/", "Xcode/Archives/"]
            return (p.count == 5 && ok.contains { rel.hasPrefix($0) }) || rel == "CoreSimulator/Caches" ? nil : no
        case "Application Support":
            if p.count == 5 && p[2] == "MobileSync" && p[3] == "Backup" { return nil }
            return p.count == 4 && !p[2].hasPrefix("com.apple.") && Self.appCacheNames.contains(p[3]) ? nil : no
        case "pnpm":
            return p.count == 3 && p[2] == "store" ? nil : no
        case "Unity":
            return p.count == 3 && (p[2] == "cache" || p[2] == "Asset Store-5.x") ? nil : no
        default:
            return no
        }
    }
}

/// A value made the first time it is needed.
final class Later<T> {
    private var made: T?
    private let make: () -> T
    init(_ make: @escaping () -> T) { self.make = make }
    var value: T {
        if let made { return made }
        let v = make()
        made = v
        return v
    }
}
