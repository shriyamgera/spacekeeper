import Foundation

/// Everything SpaceSmith remembers, as plain JSON files in one folder on this Mac.
public final class Store {
    public let place: Place
    public var settings: Preferences { didSet { save(settings, "settings") } }
    public var brain: Brain { didSet { save(brain, "learned") } }
    public var kept: Set<String> { didSet { save(kept.sorted(), "kept") } }
    public var history: [Moved] { didSet { save(history, "history") } }
    public var lastCheck: Date? { didSet { save([lastCheck], "last-check") } }
    /// What the last scan found, so the menu bar can offer safe things before the next scan.
    /// Every item is checked again before it moves.
    public var lastFindings: [Finding] { didSet { save(lastFindings, "last-findings") } }

    public init(_ place: Place) {
        self.place = place
        Self.moveOld(place)
        func load<T: Decodable>(_ name: String, _ type: T.Type) -> T? {
            guard let d = FileManager.default.contents(atPath: place.support + "/\(name).json") else { return nil }
            let j = JSONDecoder()
            j.dateDecodingStrategy = .secondsSince1970
            return try? j.decode(type, from: d)
        }
        settings = load("settings", Preferences.self) ?? Preferences()
        brain = load("learned", Brain.self) ?? Brain()
        kept = Set(load("kept", [String].self) ?? [])
        history = load("history", [Moved].self) ?? []
        lastCheck = (load("last-check", [Date?].self) ?? []).first ?? nil
        lastFindings = load("last-findings", [Finding].self) ?? []
    }

    /// Brings settings, history and what it learned across from when the app was called SpaceKeeper.
    static func moveOld(_ place: Place) {
        let fm = FileManager.default
        guard !fm.fileExists(atPath: place.support), fm.fileExists(atPath: place.oldSupport) else { return }
        do { try fm.moveItem(atPath: place.oldSupport, toPath: place.support) }
        catch { NSLog("SpaceSmith could not move its old settings: %@", error.localizedDescription) }
    }

    private func save<T: Encodable>(_ value: T, _ name: String) {
        let j = JSONEncoder()
        j.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        j.dateEncodingStrategy = .secondsSince1970
        do {
            try FileManager.default.createDirectory(atPath: place.support, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            try j.encode(value).write(to: URL(fileURLWithPath: place.support + "/\(name).json"), options: .atomic)
        } catch { NSLog("SpaceSmith could not save %@: %@", name, error.localizedDescription) }
    }

    /// Mark history items that you emptied from the Trash yourself.
    public func refreshHistory() {
        let t = Trash(place)
        var h = history
        for i in h.indices where h[i].state == .inTrash && !t.stillThere(h[i]) { h[i].state = .gone }
        if h != history { history = h }
    }

    public func scored(_ f: [Finding]) -> [Finding] {
        f.map { var g = $0; g.score = brain.score($0); return g }
    }
}

public enum Disk {
    public static func space(_ path: String) -> (total: Int64, free: Int64) {
        let v = try? URL(fileURLWithPath: path).resourceValues(forKeys: [.volumeTotalCapacityKey, .volumeAvailableCapacityKey,
                                                                        .volumeAvailableCapacityForImportantUsageKey])
        let plain = Int64(v?.volumeAvailableCapacity ?? 0)
        // The same number Finder shows: space macOS can clear by itself counts as free.
        return (Int64(v?.volumeTotalCapacity ?? 0), max(plain, v?.volumeAvailableCapacityForImportantUsage ?? 0))
    }
}

/// The check that runs once a day when you switch it on.
public enum Upkeep {
    public struct Report: Sendable {
        public var scanned = false
        public var message: String?
        public var cleared: Int64 = 0
        public var deleted: Int64 = 0
    }

    /// Only caches that have been quiet for two weeks are ever cleared without asking.
    public static func mayClearAlone(_ f: Finding, now: Date = Date()) -> Bool {
        f.kind == .cache && f.safety == .safe && f.score >= 0.6 && (f.idleDays(now: now) ?? 0) >= 14
    }

    public static func run(_ store: Store, free: Int64, running: Set<String> = [], trustAdded: Bool = true, now: Date = Date()) -> Report {
        var r = Report()
        guard store.settings.dailyCheck else { return r }
        let low = free < Int64(store.settings.lowSpaceGB) * 1_000_000_000
        let due = store.lastCheck.map { now.timeIntervalSince($0) > 6.5 * 86400 } ?? true

        let trash = Trash(store.place)
        if store.settings.autoClean {
            for i in store.history.indices {
                let m = store.history[i]
                guard m.byItself, m.state == .inTrash, m.item.kind == .cache, now.timeIntervalSince(m.when) > 7 * 86400 else { continue }
                if trash.deleteForGood(m) == nil {
                    store.history[i].state = .deleted
                    r.deleted += m.item.bytes
                }
            }
        }
        guard low || due else { return r }

        let found = store.scored(Scanner(place: store.place, settings: store.settings, kept: store.kept, running: running,
                                         trustAdded: trustAdded, now: now).run())
        r.scanned = true
        store.lastCheck = now
        if store.settings.autoClean {
            let out = trash.move(found.filter { mayClearAlone($0, now: now) }, byItself: true, kept: store.kept)
            store.history += out.moved
            r.cleared = out.bytes
        }
        let left = found.filter { $0.safety <= .review }.reduce(0) { $0 + $1.bytes } - r.cleared
        var parts: [String] = []
        if low { parts.append("Only \(sizeText(free)) free.") }
        if r.cleared > 0 { parts.append("Moved \(sizeText(r.cleared)) of old caches to the Trash.") }
        if left > 500_000_000 { parts.append("\(sizeText(left)) more to look at in SpaceSmith.") }
        r.message = parts.isEmpty ? nil : parts.joined(separator: " ")
        return r
    }
}
