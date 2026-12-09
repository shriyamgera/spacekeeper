import AppKit
import ImageIO
import SwiftUI
import SpaceSmithCore

enum Page: Hashable {
    case overview, map, system, shrink, kind(Kind), history
}

/// Hands a copy of the map from the drawing thread to the screen. The copy is new and the drawing
/// thread never touches it again, so passing it across is safe.
struct Sent: @unchecked Sendable { let node: MapNode }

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
    @Published var mapQuestion = ""
    @Published var mapColors = MapColors.verdict
    @Published var mapMatches: [MapNode] = []
    @Published var asking = false
    @Published var askNote: String?
    /// Folder summaries: SpaceSmith's numbers, and the on-device AI's guess at what the folder is for.
    @Published var summaries: [ObjectIdentifier: (text: String, guess: String?, done: Bool)] = [:]
    private var nodeByPath: [String: MapNode] = [:]
    /// What SpaceSmith could clear inside each box, by how safe it is.
    private(set) var clearable: [ObjectIdentifier: [Safety: Int64]] = [:]
    @Published var ticked: Set<String> = []
    @Published var focused: String?
    @Published var scanned = false
    @Published var scanning = false
    @Published var progress = Scanner.Progress()
    @Published var working: String?
    @Published var opinions: [String: Opinion] = [:]
    /// The on-device AI's guess at what deleting each item would affect.
    @Published var impacts: [String: Opinion] = [:]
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
    /// Which scan the live copies belong to, so a late copy from an older scan is ignored.
    private var scanID = 0
    /// What was on screen before a scan, put back if the scan is stopped.
    private var beforeScan: (map: MapNode?, root: String?, findings: [Finding])?
    /// Boxes taken off the map for things moved to the Trash, so a put-back can return them.
    /// `bytes` is what the Trash box grew by.
    private var takenOff: [String: (node: MapNode?, shrunk: MapNode?, bytes: Int64)] = [:]

    // MARK: Shrinking state
    @Published var shrinkItems: [ShrinkItem] = []
    @Published var shrinkLooking = false
    @Published var shrinkTicked: Set<String> = []
    @Published var shrinkFocus: String?
    /// Where each file's quality slider sits, once it was moved.
    @Published var shrinkSettings: [String: ShrinkSetting] = [:]
    /// The latest preview of each file, the files being measured now, and why a preview failed.
    @Published var previews: [String: ShrinkPreview] = [:]
    @Published var measuring: Set<String> = []
    @Published var previewErrors: [String: String] = [:]
    /// The file open in the big side-by-side view.
    @Published var comparing: String?
    @Published var shrinking: (done: Int, total: Int, name: String)?
    var shrinkStop = StopFlag()
    /// Map boxes changed by shrinking, by history item, so a put-back can undo the change.
    var shrunkBoxes: [UUID: (old: MapNode?, new: MapNode?, holder: MapNode?, delta: Int64)] = [:]

    // MARK: Menu bar state
    /// What the menu bar just moved to the Trash, so it can offer to free it.
    @Published var menuCleared: [Moved] = []
    /// The menu bar shows the full list to look through before anything moves, and asks again before deleting for good.
    @Published var menuReview = false
    @Published var menuConfirmFree = false
    private var lowWarned: Date?
    weak static var shared: AppModel?

    init(_ place: Place) {
        self.place = place
        store = Store(place)
        settings = store.settings
        space = Disk.space(place.home)
        kept = store.kept.sorted()
        store.refreshHistory()
        history = store.history
        // The app may have been moved or renamed since the daily check was switched on.
        Daily.removeOld(place: place)
        if settings.dailyCheck { notice = Daily.sync(on: true, place: place) }
        if settings.openAtLogin { _ = Daily.syncLogin(on: true, place: place) }
        Self.shared = self
        // Free space for the menu bar, once a minute.
        Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.checkSpace() }
        }
    }

    /// Reads free space again, and warns once a day in the menu bar's name when it runs low.
    func checkSpace() {
        space = Disk.space(place.home)
        guard place.real, settings.menuBar, low, lowWarned.map({ Date().timeIntervalSince($0) > 86400 }) ?? true else { return }
        lowWarned = Date()
        let safe = menuSafe.reduce(0) { $0 + $1.bytes }
        Daily.notify("Only \(sizeText(space.free)) free." + (safe > 0 ? " \(sizeText(safe)) can be cleared safely from the menu bar." : ""))
    }

    var low: Bool { space.free < Int64(settings.lowSpaceGB) * 1_000_000_000 }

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

    /// The box for a path, or the closest box around it.
    private func closest(_ path: String) -> MapNode? {
        var p = path
        while true {
            if let n = nodeByPath[p] { return n }
            let up = (p as NSString).deletingLastPathComponent
            if up == p || up.count <= 1 { return nil }
            p = up
        }
    }

    /// Adds every finding's size to the box it sits in and to every box around it.
    private func countClearable() {
        var out: [ObjectIdentifier: [Safety: Int64]] = [:]
        for f in findings where f.kind != .lookOnly {
            var n = closest(f.path)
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
        // A made-up home has no apps of its own, so nothing about this Mac's apps may show in it.
        guard place.real, f.kind == .cache, f.title == f.name, f.name.contains(".") else { return nil }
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
        guard place.real, id.split(separator: ".").count >= 3 else { return nil }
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
        scanID += 1
        let id = scanID
        beforeScan = (map, mapRoot?.path, findings)
        let flag = StopFlag()
        stopFlag = flag
        // On a made-up home nothing about the real Mac is used, not even which apps are open.
        let open = place.real ? Set(NSWorkspace.shared.runningApplications.compactMap { $0.bundleURL?.path }) : []
        let (place, settings, kept) = (place, settings, store.kept)
        let trash = (bytes: inTrashBytes, files: inTrash.count)
        Task.detached(priority: .userInitiated) {
            let scanner = Scanner(place: place, settings: settings, kept: kept, running: open, trustAdded: place.real,
                                  report: { p in Task { @MainActor in self.progress = p } },
                                  stop: { flag.isSet })
            // Findings and the map show up while the scan runs, not only at the end.
            scanner.live = { found in Task { @MainActor in self.showLive(id, found: found) } }
            // The space map is drawn at the same time, on its own thread.
            let drawing = Task.detached(priority: .userInitiated) {
                let builder = MapBuilder(place: place, stop: { flag.isSet })
                builder.trash = trash
                builder.live = { copy in
                    let sent = Sent(node: copy)
                    Task { @MainActor in self.showLive(id, map: sent.node) }
                }
                let done = builder.build()
                // The scanner may still be busy. The finished map can show now: nothing changes it any more.
                let sent = Sent(node: done)
                Task { @MainActor in self.showLive(id, map: sent.node) }
                return done
            }
            let found = scanner.run()
            let system = scanner.system
            let shrinkable = scanner.shrinkable
            await MainActor.run { self.progress.stage = "Drawing the space map" }
            let map = await drawing.value
            await MainActor.run { self.finish(found, system, map, shrinkable, stopped: flag.isSet) }
        }
    }

    func stop() { stopFlag.set() }

    /// A copy of the map or the findings so far, while a scan runs.
    private func showLive(_ id: Int, map copy: MapNode? = nil, found: [Finding]? = nil) {
        guard scanning, id == scanID else { return }
        if let copy { setMap(copy, follow: true) }
        if let found { findings = store.scored(found) }
    }

    /// Shows a map. With `follow`, stays in the folder you have open when the new map has it too.
    private func setMap(_ m: MapNode?, follow: Bool) {
        let root = mapRoot?.path, pick = mapPick?.path
        map = m
        nodeByPath = [:]
        m?.walk { n in if let p = n.path { nodeByPath[p] = n } }
        let open = follow ? root.flatMap { nodeByPath[$0] } : nil
        mapRoot = open?.canOpen == true ? open : m
        mapPick = follow ? pick.flatMap { nodeByPath[$0] } : nil
        summaries = [:]
        countClearable()
        findMatches()
    }

    private func finish(_ found: [Finding], _ system: [SystemPart], _ map: MapNode?, _ shrinkable: [ShrinkCandidate], stopped: Bool) {
        scanning = false
        progress = .init()
        let before = beforeScan
        beforeScan = nil
        // A stopped scan may have measured only part of a folder, so its numbers cannot be trusted.
        // What was on screen before the scan comes back.
        if stopped {
            if let before {
                setMap(before.map, follow: false)
                mapRoot = before.root.flatMap { nodeByPath[$0] } ?? before.map
                findings = before.findings
            }
            notice = scanned ? "Scan stopped. This is the last full scan again." : "Scan stopped."
            return
        }
        takenOff = [:]
        shrunkBoxes = [:]
        setMap(map, follow: true)
        findings = store.scored(found)
        store.lastFindings = findings
        lookAtShrinkable(shrinkable)
        self.system = system
        findMatches()
        ticked = Planner.ticked(findings)
        scanned = true
        store.lastCheck = Date()
        space = Disk.space(place.home)
        if !findings.contains(where: { $0.id == focused }) { focused = nil }
        let blocked = ["Desktop", "Documents", "Downloads", "Movies", "Music", "Pictures"].filter { !Files.mayLook(place.home + "/" + $0) }
        if !blocked.isEmpty {
            notice = "macOS did not let SpaceSmith look in \(blocked.formatted()). To allow it, open System Settings, "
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
        mapMoved(out.moved.map(\.item))
        let gone = Set(out.moved.map(\.item.id))
        findings = store.scored(findings.filter { !gone.contains($0.id) })
        store.lastFindings = store.lastFindings.filter { !gone.contains($0.id) }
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
        if m.item.kind == .shrunk {
            if let why = Shrinker.undo(m, place: place) {
                notice = why
            } else {
                setState(m, .putBack)
                mapUnshrunk(m)
                notice = "The original of \((m.item.keeper as NSString?)?.lastPathComponent ?? m.item.name) is back, and the smaller copy is gone."
            }
            store.refreshHistory()
            history = store.history
            return
        }
        if let why = Trash(place).putBack(m) {
            notice = why
            store.refreshHistory()
        } else {
            setState(m, .putBack)
            mapPutBack(m.item)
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
                self.mapDeleted(done.map(\.item))
                self.store.refreshHistory()
                self.history = self.store.history
                self.space = Disk.space(place.home)
                let failed = results.compactMap(\.1)
                self.notice = failed.first.map { "Deleted \(done.count). \(failed.count) could not be deleted: \($0)" }
                    ?? "\(sizeText(done.reduce(0) { $0 + $1.item.bytes })) deleted for good."
            }
        }
    }

    // MARK: Keeping the map up to date

    /// The box for what SpaceSmith has in the Trash, in the home folder.
    private func trashBox(make: Bool) -> MapNode? {
        guard let you = nodeByPath[place.home] else { return nil }
        if let t = you.children.first(where: \.isTrash) { return t }
        guard make else { return nil }
        let t = MapNode.trash(0, files: 0)
        you.insert(t)
        return t
    }

    /// Where a thing that is not a box of its own sits: the box of small things in its folder, or the box it is part of.
    private func holder(_ path: String) -> MapNode? {
        guard let up = closest(path) else { return nil }
        return up.children.isEmpty ? up : up.children.first(where: \.grouped) ?? up
    }

    private func forgetBoxes(under n: MapNode) { n.walk { x in if let p = x.path { nodeByPath[p] = nil } } }

    /// Takes moved things off the map at once and adds their space to the Trash box.
    private func mapMoved(_ items: [Finding]) {
        guard map != nil else { return }
        var added: Int64 = 0
        for f in items {
            if let n = nodeByPath[f.path], n.parent != nil {
                n.takeOff()
                forgetBoxes(under: n)
                takenOff[f.path] = (n, nil, n.bytes)
                added += n.bytes
                if let r = mapRoot, r.trail.contains(where: { $0 === n }) { mapRoot = n.parent }
                if let p = mapPick, p.trail.contains(where: { $0 === n }) { mapPick = nil }
            } else if let h = holder(f.path) {
                let b = min(f.bytes, h.bytes)
                h.grow(by: -b, files: -1)
                h.reorder()
                takenOff[f.path] = (nil, h, b)
                added += b
            }
        }
        if added > 0, let t = trashBox(make: true) {
            t.grow(by: added, files: items.count)
            t.reorder()
        }
        mapChanged()
    }

    /// Returns a thing that came back from the Trash to the map.
    private func mapPutBack(_ f: Finding) {
        guard map != nil else { return }
        var back = f.bytes
        if let t = takenOff.removeValue(forKey: f.path) {
            back = t.bytes
            if let n = t.node {
                n.putBack()
                n.walk { x in if let p = x.path { nodeByPath[p] = x } }
            } else if let h = t.shrunk {
                h.grow(by: t.bytes, files: 1)
                h.reorder()
            }
        } else if let up = closest(f.path) {
            // It went to the Trash before this map was drawn.
            var dir: ObjCBool = false
            FileManager.default.fileExists(atPath: f.path, isDirectory: &dir)
            if !up.children.isEmpty, (f.path as NSString).deletingLastPathComponent == up.path {
                let n = MapNode.box(f.name, dir: dir.boolValue, bytes: f.bytes, files: 1)
                up.insert(n)
                if let p = n.path { nodeByPath[p] = n }
            } else {
                up.grow(by: f.bytes, files: 1)
                up.reorder()
            }
        }
        if let t = trashBox(make: false) { shrinkTrash(t, by: back, files: 1) }
        mapChanged()
    }

    /// Deleting for good empties the Trash box and gives the space back as free space.
    private func mapDeleted(_ items: [Finding]) {
        guard map != nil, let t = trashBox(make: false) else { return }
        let gone = items.reduce(Int64(0)) { $0 + (takenOff.removeValue(forKey: $1.path)?.bytes ?? $1.bytes) }
        let freed = min(gone, t.bytes)
        shrinkTrash(t, by: gone, files: items.count)
        if let free = map?.children.first(where: { $0.kind == .free }) {
            free.grow(by: freed)
            free.reorder()
        }
        mapChanged()
    }

    private func shrinkTrash(_ t: MapNode, by bytes: Int64, files: Int) {
        t.grow(by: -min(bytes, t.bytes), files: -files)
        if t.bytes <= 0 { t.takeOff() } else { t.reorder() }
    }

    /// A file was made smaller: its box shrinks, or makes way for one with the new name, and the
    /// original's space moves to the Trash box until it is deleted for good.
    func mapShrunk(_ d: ShrinkDone, from item: ShrinkItem) {
        guard map != nil else { return }
        var r: (old: MapNode?, new: MapNode?, holder: MapNode?, delta: Int64) = (nil, nil, nil, 0)
        if let n = nodeByPath[item.path], let parent = n.parent {
            if d.newPath == item.path {
                r.holder = n
                r.delta = d.newBytes - n.bytes
            } else {
                n.takeOff()
                forgetBoxes(under: n)
                let b = MapNode.box((d.newPath as NSString).lastPathComponent, dir: false, bytes: d.newBytes, files: 1)
                parent.insert(b)
                nodeByPath[d.newPath] = b
                if mapPick === n { mapPick = b }
                r.old = n
                r.new = b
            }
        } else if let h = holder(item.path) {
            r.holder = h
            r.delta = d.newBytes - d.oldBytes
        }
        if let h = r.holder {
            h.grow(by: r.delta)
            h.reorder()
        }
        shrunkBoxes[d.moved.id] = r
        if let t = trashBox(make: true) {
            t.grow(by: d.oldBytes, files: 1)
            t.reorder()
        }
        mapChanged()
    }

    /// An original came back: the map goes back to how it was before the file was shrunk.
    func mapUnshrunk(_ m: Moved) {
        guard map != nil, let r = shrunkBoxes.removeValue(forKey: m.id) else { return }
        if let new = r.new, let old = r.old {
            new.takeOff()
            forgetBoxes(under: new)
            old.putBack()
            old.walk { x in if let p = x.path { nodeByPath[p] = x } }
        } else if let h = r.holder {
            h.grow(by: -r.delta)
            h.reorder()
        }
        if let t = trashBox(make: false) { shrinkTrash(t, by: m.item.bytes, files: 1) }
        mapChanged()
    }

    // MARK: Menu bar

    /// Safe things to clear: from this scan, or from the last one before it.
    var menuSafe: [Finding] {
        (scanned ? findings : store.lastFindings).filter { $0.safety == .safe && $0.kind != .lookOnly && $0.kind != .shrunk && !store.kept.contains($0.path) }
    }

    /// Moves everything marked likely safe to the Trash, after the person has looked through the list. Each is checked again first, as always.
    func clearSafe() {
        let items = menuSafe
        menuReview = false
        guard !items.isEmpty, working == nil, !scanning else { return }
        working = "Moving \(count(items.count)) to the Trash"
        let (place, kept) = (place, store.kept)
        Task.detached(priority: .userInitiated) {
            let out = Trash(place).move(items, kept: kept)
            await MainActor.run {
                self.moved(out)
                self.menuCleared = out.moved
            }
        }
    }

    /// Deletes for good what the menu bar just moved to the Trash, and nothing else.
    func freeCleared() {
        let ids = Set(menuCleared.map(\.id))
        let items = history.filter { ids.contains($0.id) && $0.state == .inTrash }
        menuCleared = []
        menuConfirmFree = false
        if !items.isEmpty { deleteForGood(items) }
    }

    /// The map was changed in place, so its numbers and picture are worked out again.
    private func mapChanged() {
        summaries = [:]
        countClearable()
        findMatches()
        objectWillChange.send()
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

    /// Asks the on-device AI what this is and what deleting it might affect. Both are suggestions only.
    func ask(_ f: Finding) {
        guard opinions[f.id] != .thinking, impacts[f.id] != .thinking else { return }
        opinions[f.id] = .thinking
        impacts[f.id] = .thinking
        Task {
            var about: Adviser.Opinion?
            do {
                let o = try await Adviser.ask(about: f, place: place)
                opinions[f.id] = .said(o)
                about = o
            } catch { opinions[f.id] = .failed(error.localizedDescription) }
            do { impacts[f.id] = .note(try await Adviser.impact(of: f, place: place, about: about)) }
            catch { impacts[f.id] = .failed(error.localizedDescription) }
        }
    }

    func saveSettings(_ new: Preferences) {
        // SwiftUI can hand back the same value; saving it would redraw everything, again and again.
        guard new != settings else { return }
        let dailyChanged = new.dailyCheck != settings.dailyCheck
        if new.openAtLogin != settings.openAtLogin, let why = Daily.syncLogin(on: new.openAtLogin, place: place) {
            notice = why
            var n = new
            n.openAtLogin = false
            settings = n
            store.settings = n
            return
        }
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
