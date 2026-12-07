import Foundation

/// Looks for things that take space. It only reads names, sizes and dates, except for possible
/// duplicates, which it has to compare byte by byte. It never changes anything.
public final class Scanner {
    public struct Progress: Sendable {
        public var stage = ""
        public var files = 0
        public var foundBytes: Int64 = 0
        public init() {}
    }

    struct Candidate {
        var path: String
        var st: stat
    }

    let place: Place
    let settings: Preferences
    let skip: [String]
    let running: Set<String>
    let trustAdded: Bool
    let now: Date
    let report: (Progress) -> Void
    let stop: () -> Bool
    let guardian: Guard

    private(set) var findings: [String: Finding] = [:]
    var candidates: [Candidate] = []
    /// Pictures that could have a near copy.
    var photos: [Candidate] = []
    /// Tool versions that projects ask for, such as "18" from an .nvmrc file.
    var pins: [String: Set<String>] = [:]
    /// Files that could be made smaller. Looked at closely after the scan.
    public private(set) var shrinkable: [ShrinkCandidate] = []
    /// Folders already listed as leftovers of a removed app.
    var orphanPaths: Set<String> = []
    /// What System Data is made of. Filled at the end of a scan.
    public private(set) var system: [SystemPart] = []
    private var progress = Progress()
    private var lastReport = Date.distantPast
    /// Gets the findings so far, twice a second while scanning. Called on the scanning thread.
    public var live: (([Finding]) -> Void)?
    private var lastLive = Date.distantPast
    private var runThread: Thread?

    /// - Parameters:
    ///   - kept: items you told SpaceSmith to always keep.
    ///   - running: bundle paths of apps that are open now.
    ///   - trustAdded: count the date a file arrived in its folder as use. Off only in the checks,
    ///     where every made-up file arrived a moment ago.
    public init(place: Place, settings: Preferences, kept: Set<String> = [], running: Set<String> = [],
                trustAdded: Bool = true, now: Date = Date(),
                report: @escaping (Progress) -> Void = { _ in }, stop: @escaping () -> Bool = { false }) {
        self.place = place
        self.settings = settings
        self.skip = settings.skip + Array(kept)
        self.running = running
        self.trustAdded = trustAdded
        self.now = now
        self.report = report
        self.stop = stop
        self.guardian = Guard(place)
    }

    public func run() -> [Finding] {
        runThread = Thread.current
        // The scan is one long job, so memory macOS frees in batches would wait for the end. Each step
        // empties it when done; the photo step also does it after every picture.
        stage("Looking for leftovers of removed apps")
        autoreleasepool { scanOrphans() }
        stage("Looking at caches and logs")
        autoreleasepool { scanCaches() }
        stage("Looking at your folders")
        autoreleasepool { walk(place.home, depth: 0, inProject: false) }
        stage("Comparing files that could be duplicates")
        autoreleasepool { Duplicates(scanner: self).find() }
        stage("Comparing photos")
        if !stop() { autoreleasepool { Similar(scanner: self).find() } }
        autoreleasepool { scanTools() }
        stage("Looking at apps")
        autoreleasepool { scanApps() }
        stage("Looking at large app folders")
        autoreleasepool { scanLookOnly(); scanMachines() }
        stage("Measuring System Data")
        if !stop() { system = autoreleasepool { SystemData.measure(place, stop: stop, tick: { self.tick($0) }) } }
        stage("Done")
        return findings.values.sorted { ($0.bytes, $1.path) > ($1.bytes, $0.path) }
    }

    // MARK: Helpers

    func stage(_ s: String) {
        progress.stage = s
        report(progress)
        share()
    }

    /// Sends the findings so far. Only from the scanning thread, because only it adds findings.
    private func share() {
        guard let live, Thread.current === runThread, Date().timeIntervalSince(lastLive) > 0.5 else { return }
        lastLive = Date()
        live(Array(findings.values))
    }

    func tick(_ n: Int = 1) {
        progress.files += n
        if progress.files % 512 < n, Date().timeIntervalSince(lastReport) > 0.1 {
            lastReport = Date()
            report(progress)
            share()
        }
    }

    func isSkipped(_ path: String) -> Bool {
        skip.contains { path == $0 || path.hasPrefix($0 + "/") }
    }

    /// A folder cannot be offered when something you chose to keep is inside it.
    private func holdsKept(_ path: String) -> Bool { skip.contains { $0.hasPrefix(path + "/") } }

    func idle(_ d: Date) -> Int { Int(now.timeIntervalSince(d) / 86400) }

    func lastUsed(_ path: String, _ st: stat) -> Date { Files.lastUsed(path, st, trustAdded: trustAdded) }

    /// Add a finding, but only when the guard would let it be moved.
    func add(_ path: String, _ kind: Kind, _ safety: Safety, bytes: Int64, lastUsed: Date?,
             why: String, getBack: String, inProject: Bool = false, keeper: String? = nil) {
        guard !isSkipped(path), !holdsKept(path), let st = Files.info(path) else { return }
        if kind != .lookOnly && guardian.refusal(path, kind: kind) != nil { return }
        var f = Finding(path: path, kind: kind, safety: safety, bytes: bytes, lastUsed: lastUsed,
                        why: why, getBack: getBack, stamp: Stamp(st))
        f.inProject = inProject
        f.keeper = keeper
        if [.installer, .duplicate, .similar, .bigUnused].contains(kind) && Files.inCloud(path) {
            f.inCloud = true
            f.safety = max(f.safety, .review)
        }
        if findings[path] == nil { progress.foundBytes += kind == .lookOnly ? 0 : bytes }
        findings[path] = f
    }

    private func mb(_ n: Int) -> Int64 { Int64(n) * 1_000_000 }

    // MARK: Caches

    private func scanCaches() {
        let lib = place.home + "/Library"
        for e in Files.list(lib + "/Caches") where e.isDir && !e.name.hasPrefix("com.apple.") {
            cache(lib + "/Caches/" + e.name, Rules.cacheNote(e.name))
        }
        for e in Files.list(lib + "/Logs") where e.isDir && !e.name.hasPrefix("com.apple.") {
            cache(lib + "/Logs/" + e.name, .init(why: "Log files from \(e.name)", getBack: "New logs are written as they are needed."))
        }
        for e in Files.list(place.home + "/.cache") where e.isDir {
            cache(place.home + "/.cache/" + e.name, Rules.cacheNote(e.name))
        }
        for root in Guard.hiddenRoots {
            if let note = Rules.hiddenNotes[root] { cache(place.home + "/" + root, note) }
        }
        cache(lib + "/pnpm/store", .init(why: "pnpm's shared package store", getBack: "pnpm downloads them again when needed.", safety: .review))
        cache(lib + "/Unity/cache", .init(why: "Packages Unity has already downloaded", getBack: "Unity downloads them again when a project needs them."))
        cache(lib + "/Unity/Asset Store-5.x", .init(why: "Asset Store packages you downloaded",
                                                    getBack: "Download them again from the Package Manager in Unity.", safety: .review))

        let dev = lib + "/Developer"
        for e in Files.list(dev + "/Xcode/DerivedData") where e.isDir {
            cache(dev + "/Xcode/DerivedData/" + e.name, .init(why: "Xcode build output", getBack: "Xcode builds it again.", anytime: true))
        }
        for kind in ["iOS DeviceSupport", "watchOS DeviceSupport"] {
            for e in Files.list(dev + "/Xcode/" + kind) where e.isDir {
                cache(dev + "/Xcode/\(kind)/" + e.name,
                      .init(why: "Files Xcode copied from a connected device", getBack: "Copied again when you connect a device with this version.", safety: .review))
            }
        }
        for day in Files.list(dev + "/Xcode/Archives") where day.isDir {
            for e in Files.list(dev + "/Xcode/Archives/" + day.name) where e.isDir {
                cache(dev + "/Xcode/Archives/\(day.name)/" + e.name,
                      .init(why: "A finished app build", getBack: "It cannot be made again exactly. You need it to read crash reports from that version.", safety: .careful))
            }
        }
        cache(dev + "/CoreSimulator/Caches", .init(why: "Simulator cache", getBack: "Made again when a simulator starts."))

        let apps = lib + "/Application Support"
        for app in Files.list(apps) where app.isDir && !app.name.hasPrefix("com.apple.") {
            if stop() { return }
            for e in Files.list(apps + "/" + app.name) where e.isDir && Guard.appCacheNames.contains(e.name) {
                cache(apps + "/\(app.name)/" + e.name, .init(why: "Cache kept by \(app.name)"))
            }
        }
        for e in Files.list(apps + "/MobileSync/Backup") where e.isDir {
            cache(apps + "/MobileSync/Backup/" + e.name,
                  .init(why: "A backup of an iPhone or iPad", getBack: "It cannot be made again if the device is gone. Check that you have a newer backup.", safety: .careful))
        }
    }

    private func cache(_ path: String, _ note: Rules.CacheNote) {
        guard !stop(), !isSkipped(path), !orphanPaths.contains(where: { path == $0 || path.hasPrefix($0 + "/") }), Files.info(path) != nil else { return }
        let m = Files.measure(path, stop: stop)
        tick(m.files)
        guard m.bytes >= mb(settings.cacheMinMB) else { return }
        let used = Date(timeIntervalSince1970: m.newest)
        var safety = note.safety, why = note.why
        if !note.anytime && safety == .safe && idle(used) < 3 {
            safety = .review
            why += ". Something used it in the last few days, so quit that app first"
        }
        add(path, .cache, safety, bytes: m.bytes, lastUsed: used, why: why + ".", getBack: note.getBack)
    }

    // MARK: Your folders

    private static let vmBundles: Set<String> = ["utm", "pvm", "vmwarevm", "vbox"]

    private func walk(_ dir: String, depth: Int, inProject: Bool) {
        if stop() { return }
        let entries = Files.list(dir)
        tick(entries.count)
        let names = Set(entries.map(\.name))
        // Dotfiles kept in the home folder, or a stray package.json in Downloads, do not make it a project.
        let plain = depth == 0 || (depth == 1 && Guard.standardFolders.contains((dir as NSString).lastPathComponent))
        let project = inProject || (!plain && !names.isDisjoint(with: Rules.projectMarkers))

        for e in entries {
            let path = dir + "/" + e.name
            if isSkipped(path) { continue }
            if e.isDir {
                if depth == 0 && (e.name == "Library" || e.name == "Applications" || e.name.hasPrefix(".")) { continue }
                if Guard.neverEnter.contains(e.name) { continue }
                if let rule = Rules.leftover(named: e.name, beside: names) {
                    leftover(path, project: dir, rule)
                    continue
                }
                if Rules.isPythonEnv(path) {
                    pythonEnv(path, project: dir, names)
                    continue
                }
                if e.name.hasPrefix(".") || e.name == "node_modules" { continue }
                let ext = (e.name as NSString).pathExtension.lowercased()
                if Self.vmBundles.contains(ext) {
                    lookOnly(path, "A virtual machine. Remove it from the app that made it.")
                    continue
                }
                if Guard.libraryBundles.contains(ext) || ext == "app" || ext == "xcodeproj" || ext == "framework" { continue }
                walk(path, depth: depth + 1, inProject: project)
            } else if e.isFile {
                if let tool = Tools.pinFiles[e.name] { notePin(path, tool: tool) }
                // Asking macOS about a file (last use, iCloud) leaves a little memory behind each time.
                autoreleasepool { file(path, e, siblings: entries, inProject: project) }
            }
        }
    }

    private func file(_ path: String, _ e: Entry, siblings: [Entry], inProject: Bool) {
        guard !e.isPlaceholder, !e.name.hasPrefix("."), !Guard.isSecret(e.name), e.st.st_uid == getuid() else { return }
        let ext = (e.name as NSString).pathExtension.lowercased()
        let inDownloads = path.hasPrefix(place.home + "/Downloads/") || path.hasPrefix(place.home + "/Desktop/")

        if !inProject && e.st.st_size >= mb(settings.duplicateMinMB) && e.st.st_size > 0 {
            candidates.append(Candidate(path: path, st: e.st))
        }
        if !inProject && e.st.st_size >= 20_000 && Similar.types.contains(ext) {
            photos.append(Candidate(path: path, st: e.st))
        }
        if !inProject, let k = Shrinker.kind(of: e.name, size: e.st.st_size, flags: e.st.st_flags) {
            shrinkable.append(ShrinkCandidate(path: path, st: e.st, kind: k))
        }
        guard e.bytesOnDisk >= 5_000_000 else { return }

        if Rules.installerTypes.contains(ext) && inDownloads {
            let used = lastUsed(path, e.st)
            if idle(used) >= 30 {
                add(path, .installer, .review, bytes: e.bytesOnDisk, lastUsed: used,
                    why: "An installer or disk image you have not opened for \(idle(used)) days.",
                    getBack: "Download it again from where you got it. Open it first if you are not sure what is inside.")
                return
            }
        }
        if Rules.archiveTypes.contains(ext) && !inProject {
            let stem = (e.name as NSString).deletingPathExtension
            if let folder = siblings.first(where: { $0.isDir && $0.name == stem }) {
                let used = lastUsed(path, e.st)
                let unpacked = Files.measure((path as NSString).deletingLastPathComponent + "/" + folder.name, stop: stop).bytes
                if idle(used) >= 7 && unpacked >= e.bytesOnDisk / 2 {
                    add(path, .installer, .review, bytes: e.bytesOnDisk, lastUsed: used,
                        why: "A folder with the same name is next to this archive, so it looks already unpacked.",
                        getBack: "The unpacked folder stays. Download the archive again if you need it.")
                    return
                }
            }
        }
        if e.bytesOnDisk >= mb(settings.bigMB) {
            let used = lastUsed(path, e.st)
            if idle(used) >= settings.unusedDays {
                add(path, .bigUnused, inProject ? .careful : .review, bytes: e.bytesOnDisk, lastUsed: used,
                    why: "No sign of use for \(idle(used)) days."
                        + (inProject ? " It is inside a coding project, which may need it." : ""),
                    getBack: "This may be the only copy. Copy it to another disk first if you might want it.", inProject: inProject)
            }
        }
    }

    // MARK: Project leftovers

    private func leftover(_ path: String, project: String, _ rule: Rules.Leftover) {
        let changed = newestWork(in: project)
        guard idle(changed) >= settings.leftoverDays else { return }
        let m = Files.measure(path, stop: stop)
        tick(m.files)
        guard m.bytes >= mb(settings.cacheMinMB) else { return }
        var safety = rule.atBest
        var why = "\(rule.what). The project has not changed for \(idle(changed)) days."
        if !rule.locks.isEmpty && !lockNearby(project, rule.locks) {
            safety = max(safety, .review)
            why += " It has no lock file, so a new install may bring different versions."
        }
        add(path, .leftover, safety, bytes: m.bytes, lastUsed: changed, why: why, getBack: rule.getBack, inProject: true)
    }

    private func pythonEnv(_ path: String, project: String, _ siblings: Set<String>) {
        let changed = newestWork(in: project)
        guard idle(changed) >= settings.leftoverDays else { return }
        let m = Files.measure(path, stop: stop)
        tick(m.files)
        guard m.bytes >= mb(settings.cacheMinMB) else { return }
        let list = Rules.pythonLocks.first(where: siblings.contains)
        add(path, .leftover, list == nil ? .careful : .review, bytes: m.bytes, lastUsed: changed,
            why: "Installed Python packages. The project has not changed for \(idle(changed)) days."
                + (list == nil ? " There is no list of its packages, so it cannot be rebuilt exactly." : ""),
            getBack: list.map { "Make a new environment and install from \($0)." } ?? "Work out by hand which packages the project needs.",
            inProject: true)
    }

    /// When the project's own files last changed, leaving out everything a tool made.
    private func newestWork(in project: String) -> Date {
        var newest = 0.0, seen = 0
        for f in ["/.git/index", "/.git/HEAD", "/.git/logs/HEAD"] {
            if let st = Files.info(project + f) { newest = max(newest, Files.seconds(st.st_mtimespec)) }
        }
        var todo = [project]
        while let dir = todo.popLast(), seen < 20_000 {
            if stop() { break }
            let entries = Files.list(dir)
            let names = Set(entries.map(\.name))
            for e in entries {
                seen += 1
                if e.isFile && e.name != ".DS_Store" { newest = max(newest, Files.seconds(e.st.st_mtimespec)) }
                let path = dir + "/" + e.name
                if e.isDir && !e.name.hasPrefix(".") && e.name != "node_modules"
                    && Rules.leftover(named: e.name, beside: names) == nil && !Rules.isPythonEnv(path) {
                    todo.append(path)
                }
            }
        }
        // Too big to read in full: treat it as in use.
        return seen >= 20_000 ? now : Date(timeIntervalSince1970: newest)
    }

    /// Workspaces keep one lock file a few folders up.
    private func lockNearby(_ project: String, _ locks: [String]) -> Bool {
        var dir = project
        for _ in 0..<4 where dir.hasPrefix(place.home + "/") {
            if locks.contains(where: { Files.info(dir + "/" + $0) != nil }) { return true }
            dir = (dir as NSString).deletingLastPathComponent
        }
        return false
    }

    // MARK: Apps and large folders

    private func scanApps() {
        for root in place.appFolders {
            for e in Files.list(root) where e.isDir {
                if e.name.hasSuffix(".app") {
                    app(root + "/" + e.name)
                } else {
                    for s in Files.list(root + "/" + e.name) where s.isDir && s.name.hasSuffix(".app") {
                        app(root + "/\(e.name)/" + s.name)
                    }
                }
            }
        }
    }

    private func app(_ path: String) {
        guard !stop(), !running.contains(path), !isSkipped(path), let st = Files.info(path) else { return }
        let plist = NSDictionary(contentsOfFile: path + "/Contents/Info.plist")
        let bundle = plist?["CFBundleIdentifier"] as? String ?? ""
        guard !bundle.isEmpty, !bundle.hasPrefix("com.apple."), bundle != "local.spacesmith" else { return }
        let opened = Files.spotlightLastUsed(path)
        var used = opened ?? Date(timeIntervalSince1970: Files.seconds(st.st_birthtimespec))
        if trustAdded, let d = Files.added(path) { used = max(used, d) }
        guard idle(used) >= settings.unusedDays else { return }
        let m = Files.measure(path, stop: stop)
        tick(m.files)
        guard m.bytes >= mb(settings.cacheMinMB) else { return }
        add(path, .app, .review, bytes: m.bytes, lastUsed: used,
            why: opened == nil
                ? "macOS has no record of you opening it. It was added \(idle(used)) days ago. Apps that start by themselves can look unused."
                : "You last opened it \(idle(used)) days ago.",
            getBack: "Install it again. Its settings and documents stay on this Mac. Make sure you still have any paid licence.")
    }

    private func scanLookOnly() {
        let apps = place.home + "/Library/Application Support"
        let leave: Set<String> = ["MobileSync", "AddressBook", "CallHistoryDB", "CallHistoryTransactions", "CloudDocs",
                                  "Knowledge", "FileProvider", "SpaceSmith", "SpaceKeeper"]
        for e in Files.list(apps) where e.isDir && !e.name.hasPrefix("com.apple.") && !leave.contains(e.name) && !orphanPaths.contains(apps + "/" + e.name) {
            lookOnly(apps + "/" + e.name, "Data kept by \(e.name). Look inside the app for a way to clear it.")
        }
        lookOnly(place.home + "/Library/Developer/CoreSimulator/Devices",
                 "iPhone and iPad simulators. Remove old ones in Xcode, or run: xcrun simctl delete unavailable")
        lookOnly(place.home + "/Library/Android/sdk", "The Android SDK. Remove old versions in Android Studio's SDK Manager.")
        lookOnly(place.home + "/.android/avd", "Android emulators. Remove old ones in Android Studio's Device Manager.")
    }

    func lookOnly(_ path: String, _ why: String, min: Int64 = 500_000_000) {
        guard !stop(), !isSkipped(path), Files.info(path) != nil else { return }
        let m = Files.measure(path, stop: stop)
        tick(m.files)
        guard m.bytes >= min else { return }
        add(path, .lookOnly, .lookOnly, bytes: m.bytes, lastUsed: Date(timeIntervalSince1970: m.newest), why: why, getBack: "")
    }

    /// A file that is both old and a duplicate is listed once, as a duplicate.
    func forget(_ path: String) { findings[path] = nil }
}
