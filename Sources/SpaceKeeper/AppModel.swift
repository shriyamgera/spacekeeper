import AppKit
import ImageIO
import SwiftUI
import SpaceKeeperCore

enum Page: Hashable {
    case overview, map, system, kind(Kind), history
}

/// A stop switch that the scanning thread can read.
final class StopFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var on = false
    func set() { lock.withLock { on = true } }
    var isSet: Bool { lock.withLock { on } }
}

@MainActor
final class AppModel: ObservableObject {
    enum Opinion: Equatable { case thinking, said(Adviser.Opinion), note(String), failed(String) }

    let place: Place
    let store: Store
    @Published var page: Page? = .overview
    @Published var findings: [Finding] = [] {
        didSet {
            byKind = Dictionary(grouping: findings, by: \.kind)
            byPath = Dictionary(findings.map { ($0.path, $0) }, uniquingKeysWith: { a, _ in a })
            countClearable()
        }
    }
    private var byKind: [Kind: [Finding]] = [:]
    private(set) var byPath: [String: Finding] = [:]

    // MARK: Space map state
    @Published var map: MapNode?
    @Published var mapRoot: MapNode?
    @Published var mapPick: MapNode?
    @Published var mapQuery = MapQuery()
    @Published var mapColors = MapColors.verdict
    @Published var mapMatches: [MapNode] = []
    @Published var asking = false
    @Published var askNote: String?
    /// Folder summaries: SpaceKeeper's numbers, and the on-device AI's guess at what the folder is for.
    @Published var summaries: [ObjectIdentifier: (text: String, guess: String?, done: Bool)] = [:]
    private var nodeByPath: [String: MapNode] = [:]
    /// What SpaceKeeper could clear inside each box, by how safe it is.
    private(set) var clearable: [ObjectIdentifier: [Safety: Int64]] = [:]
    @Published var ticked: Set<String> = []
    @Published var focused: String?
    @Published var scanned = false
    @Published var scanning = false
    @Published var progress = Scanner.Progress()
    @Published var working: String?
    @Published var opinions: [String: Opinion] = [:]
    @Published var history: [Moved] = []
    @Published var kept: [String] = []
    @Published var settings: Preferences
    @Published var space: (total: Int64, free: Int64)
    /// What System Data is made of, from the last scan.
    @Published var system: [SystemPart] = []
    @Published var notice: String? { didSet { offerTrash = false } }
    /// The message is about things that were just moved, so it comes with a way to Trash history.
    @Published var offerTrash = false
    private var stopFlag = StopFlag()

    init(_ place: Place) {
        self.place = place
        store = Store(place)
        settings = store.settings
        space = Disk.space(place.home)
        kept = store.kept.sorted()
        store.refreshHistory()
        history = store.history
        // The app may have been moved since the daily check was switched on.
        if settings.dailyCheck { notice = Daily.sync(on: true, place: place) }
    }

    // MARK: Numbers

    func items(_ k: Kind) -> [Finding] { byKind[k] ?? [] }
    func bytes(_ k: Kind) -> Int64 { items(k).reduce(0) { $0 + $1.bytes } }
    var canClear: Int64 { findings.filter { $0.kind != .lookOnly }.reduce(0) { $0 + $1.bytes } }
    var safeBytes: Int64 { findings.filter { $0.safety == .safe }.reduce(0) { $0 + $1.bytes } }
    var tickedItems: [Finding] { findings.filter { ticked.contains($0.id) } }
    var tickedBytes: Int64 { tickedItems.reduce(0) { $0 + $1.bytes } }
    var inTrash: [Moved] { history.filter { $0.state == .inTrash } }
    var inTrashBytes: Int64 { inTrash.reduce(0) { $0 + $1.item.bytes } }
    var focus: Finding? { findings.first { $0.id == focused } }

    // MARK: Space map

    /// Adds every finding's size to the box it sits in and to every box around it.
    private func countClearable() {
        var out: [ObjectIdentifier: [Safety: Int64]] = [:]
        for f in findings where f.kind != .lookOnly {
            var p = f.path, node: MapNode?
            while node == nil {
                node = nodeByPath[p]
                let up = (p as NSString).deletingLastPathComponent
                if up == p || up.count <= 1 { break }
                p = up
            }
            var n = node
            while let x = n { out[x.id, default: [:]][f.safety, default: 0] += f.bytes; n = x.parent }
        }
        clearable = out
    }

    func clearableBytes(_ n: MapNode) -> Int64 { clearable[n.id]?.values.reduce(0, +) ?? 0 }

    /// The finding a box is, or sits inside.
    func finding(for n: MapNode) -> Finding? {
        var x: MapNode? = n
        while let y = x {
            if let p = y.path, let f = byPath[p], f.kind != .lookOnly { return f }
            x = y.parent
        }
        return nil
    }

    enum Verdict { case safe, review, careful, none, system }
    func verdict(_ n: MapNode) -> Verdict {
        if n.kind == .system || n.kind == .free { return .system }
        if let f = finding(for: n) { return f.safety == .safe ? .safe : f.safety == .review ? .review : .careful }
        guard let c = clearable[n.id], c.values.reduce(0, +) * 2 >= n.bytes, let top = c.max(by: { $0.value < $1.value })?.key else { return .none }
        return top == .safe ? .safe : top == .review ? .review : .careful
    }

    func findingsInside(_ n: MapNode) -> [Finding] {
        guard let p = n.path else { return [] }
        return findings.filter { $0.kind != .lookOnly && ($0.path == p || $0.path.hasPrefix(p + "/")) }.sorted { $0.bytes > $1.bytes }
    }

    func zoom(_ n: MapNode?) {
        guard let n else { return }
        mapRoot = n.canOpen ? n : n.parent ?? n
        mapPick = n.canOpen ? nil : n
    }

    func askMap(_ text: String) {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty, !asking else { return }
        asking = true
        askNote = nil
        Task {
            if Adviser.problem == nil, let q = try? await Adviser.query(t) {
                mapQuery = q
            } else {
                mapQuery = MapQuery()
                askNote = Adviser.problem ?? "The on-device AI did not understand that. Try naming a kind of file, a size or an age, such as \"videos over 1 GB\"."
            }
            asking = false
            findMatches()
        }
    }

    func clearQuery() {
        mapQuery = MapQuery()
        askNote = nil
        findMatches()
    }

    private func findMatches() {
        guard !mapQuery.isEmpty, let map else { mapMatches = []; return }
        var out: [MapNode] = []
        let now = Date()
        map.walk { if mapQuery.matches($0, now: now) { out.append($0) } }
        mapMatches = out.sorted { $0.bytes > $1.bytes }
    }

    func summarize(_ n: MapNode) {
        let facts = FolderFacts.of(n, clearable: clearable[n.id] ?? [:])
        summaries[n.id] = (facts.plain, nil, Adviser.problem != nil)
        guard Adviser.problem == nil else { return }
        Task {
            let guess = try? await Adviser.purpose(of: facts.lines)
            summaries[n.id] = (facts.plain, guess, true)
        }
    }

    /// "What is this?" for any box on the map.
    func explain(_ n: MapNode) {
        guard let path = n.path, opinions[path] != .thinking else { return }
        if n.isDir { describe(path: path); return }
        guard let st = Files.info(path) else { return }
        ask(Finding(path: path, kind: .lookOnly, safety: .lookOnly, bytes: n.bytes, lastUsed: nil, why: "", getBack: "", stamp: Stamp(st)))
    }

    // MARK: Names and icons

    private var apps: [String: URL?] = [:]
    private let icons = NSCache<NSString, NSImage>()

    /// The installed app a cache folder such as "com.spotify.client" belongs to.
    private func owner(_ f: Finding) -> URL? {
        guard f.kind == .cache, f.title == f.name, f.name.contains(".") else { return nil }
        if let known = apps[f.name] { return known }
        let id = f.name.hasSuffix(".ShipIt") ? String(f.name.dropLast(7)) : f.name
        let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id)
        apps[f.name] = .some(url)
        return url
    }

    func title(_ f: Finding) -> String {
        guard let app = owner(f) else { return f.title }
        return app.deletingPathExtension().lastPathComponent + (f.name.hasSuffix(".ShipIt") ? " update files" : " cache")
    }

    /// Where it is: the folder it sits in, or the full path when the title is not the real name.
    func whereabouts(_ f: Finding) -> String { place.short(title(f) == f.name ? f.folder : f.path) }

    /// A small picture of a photo, made on this Mac.
    func thumb(_ path: String, _ px: Int = 64) -> NSImage? {
        let key = "\(px) \(path)" as NSString
        if let i = thumbs.object(forKey: key) { return i }
        guard let cg = Similar.image(path, px) else { return nil }
        let i = NSImage(cgImage: cg, size: .init(width: cg.width, height: cg.height))
        thumbs.setObject(i, forKey: key)
        return i
    }
    private let thumbs = NSCache<NSString, NSImage>()

    func isPicture(_ path: String) -> Bool { ["jpg", "jpeg", "png", "heic", "heif", "tif", "tiff", "webp", "gif"].contains((path as NSString).pathExtension.lowercased()) }

    /// For a folder named after an app ("com.spotify.client"), the app's name, when it is on this Mac.
    func appName(_ folder: String) -> String? {
        let name = (folder as NSString).lastPathComponent
        var id = name
        if let r = id.range(of: #"^[A-Z0-9]{10}\."#, options: .regularExpression) { id = String(id[r.upperBound...]) }
        guard id.split(separator: ".").count >= 3 else { return nil }
        if let known = appNames[id] { return known }
        let found = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id).map { $0.deletingPathExtension().lastPathComponent }
        appNames[id] = .some(found)
        return found
    }
    private var appNames: [String: String?] = [:]

    /// What one page lists from inside one part of System Data.
    func share(_ k: Kind, in part: SystemPart) -> Int64 {
        func under(_ p: String, _ r: String) -> Bool { p == r || p.hasPrefix(r + "/") }
        return items(k).filter { f in part.roots.contains { under(f.path, $0) } && !part.notUnder.contains { under(f.path, $0) } }
            .reduce(0) { $0 + $1.bytes }
    }

    func describe(_ part: SystemPart) { if let p = part.path { describe(path: p) } }

    func describe(path: String) {
        guard opinions[path] != .thinking else { return }
        opinions[path] = .thinking
        Task {
            do { opinions[path] = .note(try await Adviser.describe(folder: path, app: appName(path), place: place)) }
            catch { opinions[path] = .failed(error.localizedDescription) }
        }
    }

    func icon(_ f: Finding) -> NSImage {
        if isPicture(f.path), let t = thumb(f.path) { return t }
        let path = owner(f)?.path ?? f.path
        if let i = icons.object(forKey: path as NSString) { return i }
        let i = NSWorkspace.shared.icon(forFile: path)
        icons.setObject(i, forKey: path as NSString)
        return i
    }

    // MARK: Scan

    func scan() {
        guard !scanning else { return }
        scanning = true
        notice = nil
        let flag = StopFlag()
        stopFlag = flag
        // On a made-up home nothing about the real Mac is used, not even which apps are open.
        let open = place.real ? Set(NSWorkspace.shared.runningApplications.compactMap { $0.bundleURL?.path }) : []
        let (place, settings, kept) = (place, settings, store.kept)
        Task.detached(priority: .userInitiated) {
            let scanner = Scanner(place: place, settings: settings, kept: kept, running: open, trustAdded: place.real,
                                  report: { p in Task { @MainActor in self.progress = p } },
                                  stop: { flag.isSet })
            // The space map is drawn at the same time, on its own thread.
            let drawing = Task.detached(priority: .userInitiated) { MapBuilder(place: place, stop: { flag.isSet }).build() }
            let found = scanner.run()
            let system = scanner.system
            await MainActor.run { self.progress.stage = "Drawing the space map" }
            let map = await drawing.value
            await MainActor.run { self.finish(found, system, map, stopped: flag.isSet) }
        }
    }

    func stop() { stopFlag.set() }

    private func finish(_ found: [Finding], _ system: [SystemPart], _ map: MapNode?, stopped: Bool) {
        scanning = false
        progress = .init()
        // A stopped scan may have measured only part of a folder, so its numbers cannot be trusted.
        if stopped {
            notice = "Scan stopped."
            return
        }
        self.map = map
        mapRoot = map
        mapPick = nil
        summaries = [:]
        nodeByPath = [:]
        map?.walk { n in if let p = n.path { nodeByPath[p] = n } }
        findings = store.scored(found)
        self.system = system
        findMatches()
        ticked = Planner.ticked(findings)
        scanned = true
        store.lastCheck = Date()
        space = Disk.space(place.home)
        if !findings.contains(where: { $0.id == focused }) { focused = nil }
        let blocked = ["Desktop", "Documents", "Downloads", "Movies", "Music", "Pictures"].filter { !Files.mayLook(place.home + "/" + $0) }
        if !blocked.isEmpty {
            notice = "macOS did not let SpaceKeeper look in \(blocked.formatted()). To allow it, open System Settings, "
                + "then Privacy & Security, then Files & Folders."
        }
    }

    // MARK: Choices

    func tick(_ items: [Finding], _ on: Bool) {
        let ids = items.filter { $0.safety != .lookOnly }.map(\.id)
        if on { ticked.formUnion(ids) } else { ticked.subtract(ids) }
    }

    func pick(gigabytes: Int) {
        let target = Int64(gigabytes) * 1_000_000_000
        let p = Planner.pick(findings, target: target)
        ticked = p.ids
        notice = p.bytes >= target ? nil
            : "The safest choices come to \(sizeText(p.bytes)). Look through Big files not used for the rest."
    }

    func keep(_ f: Finding) {
        store.kept.insert(f.path)
        kept = store.kept.sorted()
        store.brain.learn(f, .kept)
        findings.removeAll { $0.id == f.id }
        ticked.remove(f.id)
        if focused == f.id { focused = nil }
        findings = store.scored(findings)
    }

    func unkeep(_ path: String) {
        store.kept.remove(path)
        kept = store.kept.sorted()
    }

    func moveTicked() {
        let items = tickedItems
        guard !items.isEmpty, working == nil else { return }
        working = "Moving \(items.count) to the Trash"
        let (place, kept) = (place, store.kept)
        Task.detached(priority: .userInitiated) {
            let out = Trash(place).move(items, kept: kept)
            await MainActor.run { self.moved(out) }
        }
    }

    private func moved(_ out: MoveResult) {
        working = nil
        for m in out.moved { store.brain.learn(m.item, .cleared) }
        store.history += out.moved
        history = store.history
        let gone = Set(out.moved.map(\.item.id))
        findings = store.scored(findings.filter { !gone.contains($0.id) })
        ticked.subtract(gone)
        if let f = focused, gone.contains(f) { focused = nil }
        if out.refused.isEmpty {
            notice = "\(sizeText(out.bytes)) is in the Trash. The space comes back when you delete it for good in Trash history."
            offerTrash = true
        } else {
            let first = out.refused[0]
            notice = "Moved \(out.moved.count). Left \(out.refused.count) alone. "
                + "\((first.path as NSString).lastPathComponent): \(first.why)."
        }
    }

    func putBack(_ m: Moved) {
        if let why = Trash(place).putBack(m) {
            notice = why
            store.refreshHistory()
        } else {
            setState(m, .putBack)
            store.brain.learn(m.item, .putBack)
            findings = store.scored(findings)
            notice = "\(title(m.item)) is back where it was."
        }
        history = store.history
    }

    func deleteForGood(_ items: [Moved]) {
        guard working == nil else { return }
        working = "Deleting \(items.count) for good"
        let place = place
        Task.detached(priority: .userInitiated) {
            let t = Trash(place)
            let results = items.map { ($0, t.deleteForGood($0)) }
            await MainActor.run {
                self.working = nil
                let done = results.filter { $0.1 == nil }.map(\.0)
                done.forEach { self.setState($0, .deleted) }
                self.store.refreshHistory()
                self.history = self.store.history
                self.space = Disk.space(place.home)
                let failed = results.compactMap(\.1)
                self.notice = failed.first.map { "Deleted \(done.count). \(failed.count) could not be deleted: \($0)" }
                    ?? "\(sizeText(done.reduce(0) { $0 + $1.item.bytes })) deleted for good."
            }
        }
    }

    private func setState(_ m: Moved, _ s: Moved.State) {
        if let i = store.history.firstIndex(where: { $0.id == m.id }) { store.history[i].state = s }
    }

    func refreshHistory() {
        store.refreshHistory()
        history = store.history
        space = Disk.space(place.home)
    }

    // MARK: AI, settings, Finder

    func ask(_ f: Finding) {
        guard opinions[f.id] != .thinking else { return }
        opinions[f.id] = .thinking
        Task {
            do { opinions[f.id] = .said(try await Adviser.ask(about: f, place: place)) }
            catch { opinions[f.id] = .failed(error.localizedDescription) }
        }
    }

    func saveSettings(_ new: Preferences) {
        let dailyChanged = new.dailyCheck != settings.dailyCheck
        settings = new
        store.settings = new
        if dailyChanged {
            if let why = Daily.sync(on: new.dailyCheck, place: place) {
                notice = why
                settings.dailyCheck = false
                store.settings.dailyCheck = false
            }
        }
    }

    func forgetLearning() {
        store.brain = Brain()
        findings = store.scored(findings)
        objectWillChange.send()
    }

    func show(_ path: String) { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)]) }
}
