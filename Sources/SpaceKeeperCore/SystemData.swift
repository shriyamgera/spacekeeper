import Foundation

/// One part of what macOS's Storage settings call "System Data".
public struct SystemPart: Identifiable, Hashable, Sendable {
    public enum Handling: String, Sendable { case clearHere, insideApp, macOS }
    public var id: String
    public var title: String
    public var explain: String
    public var symbol: String
    public var bytes: Int64
    public var handling: Handling
    /// Pages in SpaceKeeper that list what can be cleared from this part.
    public var kinds: [Kind] = []
    public var path: String?
    /// The folders it covers, and folders inside them that belong to another part.
    public var roots: [String] = []
    public var notUnder: [String] = []
    /// The biggest folders inside it.
    public var children: [SystemPart] = []
    /// macOS did not let SpaceKeeper look inside some of it, so the real size may be bigger.
    public var partly = false
}

/// Measures the usual parts of System Data. It only reads sizes, never contents.
public enum SystemData {
    public static func measure(_ place: Place, stop: @escaping () -> Bool = { false }, tick: (Int) -> Void = { _ in }) -> [SystemPart] {
        let h = place.home, lib = h + "/Library"
        var parts: [SystemPart] = []

        if place.real {
            if let b = Volumes.used("/") {
                parts.append(.init(id: "macos", title: "macOS itself", explain: "The system files of macOS. They are sealed and locked, so nothing can make them smaller.",
                                   symbol: "apple.logo", bytes: b, handling: .macOS))
            }
            if let b = Volumes.used("/System/Volumes/VM") {
                parts.append(.init(id: "vm", title: "Memory swap and sleep file",
                                   explain: "When memory runs short, macOS moves some of it to the disk, and it keeps a copy of memory for sleep. It shrinks after a restart.",
                                   symbol: "memorychip", bytes: b, handling: .macOS))
            }
            let extra = ["/System/Volumes/Preboot", "/System/Volumes/Update", "/System/Volumes/xarts", "/System/Volumes/iSCPreboot", "/System/Volumes/Hardware"]
                .compactMap(Volumes.used).reduce(0, +)
            if extra > 0 {
                parts.append(.init(id: "update", title: "Start-up and update files",
                                   explain: "Files macOS needs to start up, and downloaded updates waiting to install. Installing a waiting update makes this smaller.",
                                   symbol: "arrow.triangle.2.circlepath.circle", bytes: extra, handling: .macOS))
            }
            if let p = Volumes.purgeable(h), p > 0 {
                parts.append(.init(id: "purgeable", title: "Space macOS frees by itself",
                                   explain: "Time Machine copies kept on this Mac, iCloud files it can download again, and similar. macOS removes them when it needs the space.",
                                   symbol: "clock.arrow.circlepath", bytes: p, handling: .macOS))
            }
        }

        var measured: Set<String> = []
        func folder(_ id: String, _ title: String, _ explain: String, _ symbol: String, _ paths: [String], _ handling: SystemPart.Handling,
                    _ kinds: [Kind], leaveOut: Set<String> = [], nameChildren: Bool = true) {
            var part = SystemPart(id: id, title: title, explain: explain, symbol: symbol, bytes: 0, handling: handling, kinds: kinds, path: paths.first)
            part.roots = paths
            part.notUnder = paths.flatMap { p in leaveOut.map { p + "/" + $0 } }
            for p in paths {
                measured.insert(p)
                guard Files.info(p) != nil else { continue }
                if !Files.mayLook(p) { part.partly = true; continue }
                for e in Files.list(p) where !leaveOut.contains(e.name) {
                    if stop() { return }
                    let child = p + "/" + e.name
                    if Guard.neverEnter.contains(e.name) { continue }
                    if e.isDir && !Files.mayLook(child) { part.partly = true }
                    let m = Files.measure(child, stop: stop)
                    tick(m.files)
                    part.bytes += m.bytes
                    if nameChildren && m.bytes > 0 {
                        part.children.append(.init(id: child, title: e.name, explain: "", symbol: "folder", bytes: m.bytes, handling: handling, path: child))
                    }
                }
            }
            part.children = Array(part.children.sorted { $0.bytes > $1.bytes }.prefix(8))
            if part.bytes > 0 || part.partly { parts.append(part) }
        }

        folder("caches", "App caches", "Files apps keep to save time. They are made again when needed.", "arrow.triangle.2.circlepath",
               [lib + "/Caches"], .clearHere, [.cache, .orphan])
        folder("logs", "Logs", "Records apps and macOS write about what they did.", "doc.text", [lib + "/Logs"], .clearHere, [.cache])
        folder("backups", "iPhone and iPad backups", "Full backups of your devices, made by Finder.", "iphone",
               [lib + "/Application Support/MobileSync/Backup"], .clearHere, [.cache])
        folder("appdata", "App data", "Settings, databases and downloads kept by your apps. Most can only be cleared inside the app.", "square.stack.3d.up",
               [lib + "/Application Support"], .insideApp, [.orphan, .cache, .lookOnly], leaveOut: ["MobileSync"])
        folder("containers", "App data kept in boxes", "Data of apps that macOS keeps in a box of their own, such as App Store apps and Docker.",
               "shippingbox", [lib + "/Containers", lib + "/Group Containers"], .insideApp, [.orphan, .lookOnly])
        folder("developer", "Developer files", "Xcode builds, simulators and Android tools.", "hammer",
               [lib + "/Developer", lib + "/Android"], .clearHere, [.cache, .tools, .lookOnly])

        // Tool folders in the home folder: .npm, .gradle, .nvm, conda and others.
        var tools = SystemPart(id: "tools", title: "Developer tools in your home folder",
                               explain: "Hidden folders where tools such as npm, Gradle, nvm and conda keep downloads and versions.",
                               symbol: "wrench.and.screwdriver", bytes: 0, handling: .clearHere, kinds: [.cache, .tools, .lookOnly], path: h)
        for e in Files.list(h) where e.isDir && (e.name.hasPrefix(".") || Guard.condaRoots.contains(e.name)) && e.name != ".Trash" {
            if stop() { break }
            guard !Guard.neverEnter.contains(e.name) else { continue }
            let m = Files.measure(h + "/" + e.name, stop: stop)
            tick(m.files)
            tools.bytes += m.bytes
            tools.roots.append(h + "/" + e.name)
            if m.bytes > 0 { tools.children.append(.init(id: h + "/" + e.name, title: e.name, explain: "", symbol: "folder", bytes: m.bytes, handling: .clearHere, path: h + "/" + e.name)) }
        }
        tools.children = Array(tools.children.sorted { $0.bytes > $1.bytes }.prefix(8))
        if tools.bytes > 0 { parts.append(tools) }

        // The rest of Library. Mail, Messages and iCloud Drive have their own place in Storage settings.
        let own: Set<String> = ["Caches", "Logs", "Application Support", "Containers", "Group Containers", "Developer", "Android",
                                "Mail", "Messages", "Mobile Documents", "CloudStorage", "Photos"]
        folder("library", "Other Library folders", "Everything else in your Library folder: settings, search indexes and data macOS keeps for you.",
               "books.vertical", [lib], .macOS, [], leaveOut: own)
        return parts.filter { $0.bytes > 0 || $0.partly }.sorted { $0.bytes > $1.bytes }
    }
}

enum Volumes {
    /// Space used by one volume of the disk, from macOS's own count.
    static func used(_ mount: String) -> Int64? {
        var want = attrlist()
        want.bitmapcount = u_short(ATTR_BIT_MAP_COUNT)
        want.volattr = attrgroup_t(ATTR_VOL_INFO) | attrgroup_t(0x00800000) // ATTR_VOL_SPACEUSED
        var reply = [UInt8](repeating: 0, count: 32)
        guard getattrlist(mount, &want, &reply, reply.count, 0) == 0 else { return nil }
        let b = reply.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 4, as: Int64.self) }
        return b > 0 ? b : nil
    }

    /// What macOS can free by itself: the space it would make for an important download, minus what is free now.
    static func purgeable(_ path: String) -> Int64? {
        let v = try? URL(fileURLWithPath: path).resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey])
        guard let important = v?.volumeAvailableCapacityForImportantUsage, let now = v?.volumeAvailableCapacity else { return nil }
        return important - Int64(now)
    }
}
