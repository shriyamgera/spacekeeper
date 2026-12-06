import Foundation

/// One thing SpaceKeeper moved to the Trash.
public struct Moved: Codable, Identifiable, Hashable, Sendable {
    public enum State: String, Codable, Sendable { case inTrash, putBack, deleted, gone }
    public var id = UUID()
    public var when: Date
    public var item: Finding
    public var trashPath: String
    public var byItself = false
    public var state = State.inTrash
    public init(when: Date, item: Finding, trashPath: String, byItself: Bool = false) {
        self.when = when
        self.item = item
        self.trashPath = trashPath
        self.byItself = byItself
    }
}

public struct MoveResult: Sendable {
    public var moved: [Moved] = []
    public var refused: [(path: String, why: String)] = []
    public var bytes: Int64 { moved.reduce(0) { $0 + $1.item.bytes } }
}

public struct Trash {
    let place: Place
    let guardian: Guard
    public init(_ place: Place) {
        self.place = place
        guardian = Guard(place)
    }

    /// Move items to the Trash. Every item is checked again first, and anything that changed since
    /// the scan is left where it is.
    public func move(_ items: [Finding], byItself: Bool = false, kept: Set<String> = []) -> MoveResult {
        var out = MoveResult()
        let going = Set(items.map(\.path))
        for f in items {
            if let why = problem(f, going: going, kept: kept) {
                out.refused.append((f.path, why))
                continue
            }
            do {
                let where_ = try send(f.path)
                out.moved.append(Moved(when: Date(), item: f, trashPath: where_, byItself: byItself))
            } catch {
                out.refused.append((f.path, "macOS did not allow it: \(error.localizedDescription)"))
            }
        }
        return out
    }

    func problem(_ f: Finding, going: Set<String>, kept: Set<String>) -> String? {
        if let why = guardian.refusal(f.path, kind: f.kind) { return why }
        if kept.contains(where: { $0 == f.path || $0.hasPrefix(f.path + "/") || f.path.hasPrefix($0 + "/") }) { return "you chose to keep it" }
        guard let st = Files.info(f.path) else { return "it is no longer there" }
        let now = Stamp(st)
        guard now.inode == f.stamp.inode, now.dev == f.stamp.dev else { return "it was replaced after the scan" }
        if st.st_mode & S_IFMT == S_IFREG && now != f.stamp { return "it changed after the scan" }
        if f.kind == .duplicate {
            guard let k = f.keeper else { return "the copy that stays is unknown" }
            if going.contains(k) { return "the copy that should stay is ticked too" }
            guard let ks = Files.info(k), ks.st_mode & S_IFMT == S_IFREG, ks.st_ino != st.st_ino else {
                return "the copy that should stay is gone"
            }
            guard let a = Files.fullHash(f.path), let b = Files.fullHash(k), a == b else { return "the two files are no longer the same" }
        }
        if f.kind == .similar {
            guard let k = f.keeper else { return "the photo that stays is unknown" }
            if going.contains(k) { return "the photo that should stay is ticked too" }
            guard let ks = Files.info(k), ks.st_mode & S_IFMT == S_IFREG, ks.st_ino != st.st_ino else { return "the photo that should stay is gone" }
        }
        return nil
    }


    private func send(_ path: String) throws -> String {
        let url = URL(fileURLWithPath: path)
        if place.real {
            var out: NSURL?
            try FileManager.default.trashItem(at: url, resultingItemURL: &out)
            return out?.path ?? ""
        }
        // A made-up home has its own Trash, so checks and the demo stay out of yours.
        let bin = place.home + "/.Trash"
        try FileManager.default.createDirectory(atPath: bin, withIntermediateDirectories: true)
        var to = bin + "/" + url.lastPathComponent
        if Files.info(to) != nil { to = bin + "/\(UUID().uuidString.prefix(8)) " + url.lastPathComponent }
        try FileManager.default.moveItem(atPath: path, toPath: to)
        return to
    }

    /// Is the thing at this place in the Trash still the one we put there?
    public func stillThere(_ m: Moved) -> Bool {
        guard m.trashPath.contains("/.Trash/") || m.trashPath.contains("/.Trashes/"),
              !m.trashPath.contains("/../"), let st = Files.info(m.trashPath) else { return false }
        return st.st_ino == m.item.stamp.inode && st.st_dev == m.item.stamp.dev
    }

    public func putBack(_ m: Moved) -> String? {
        guard stillThere(m) else { return "It is no longer in the Trash." }
        guard Files.info(m.item.path) == nil else { return "Something else is now at \(place.short(m.item.path))." }
        do {
            try FileManager.default.createDirectory(atPath: m.item.folder, withIntermediateDirectories: true)
            try FileManager.default.moveItem(atPath: m.trashPath, toPath: m.item.path)
            return nil
        } catch { return error.localizedDescription }
    }

    /// Permanent. Only ever touches things SpaceKeeper itself put in the Trash.
    public func deleteForGood(_ m: Moved) -> String? {
        guard stillThere(m) else { return "It is no longer in the Trash." }
        do {
            try FileManager.default.removeItem(atPath: m.trashPath)
            return nil
        } catch { return error.localizedDescription }
    }
}
