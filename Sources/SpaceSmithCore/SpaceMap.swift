import CoreGraphics
import Foundation

/// What a box on the space map holds, for colouring by type.
public enum FileKind: String, CaseIterable, Sendable {
    // Order is the colour order: each kind keeps its colour whatever else is on screen.
    case video, apps, photos, rebuildable, audio, documents, code, archives, other, system, free

    public var title: String {
        switch self {
        case .video: "Videos"
        case .apps: "Apps"
        case .photos: "Photos and images"
        case .rebuildable: "Caches and rebuildable"
        case .audio: "Music and audio"
        case .documents: "Documents"
        case .code: "Code and projects"
        case .archives: "Archives and installers"
        case .other: "Other"
        case .system: "macOS and system"
        case .free: "Free space"
        }
    }

    static let byType: [String: FileKind] = {
        var m: [String: FileKind] = [:]
        for e in ["mp4", "mov", "mkv", "avi", "m4v", "webm", "wmv", "ts", "mpg", "mpeg", "3gp", "mts"] { m[e] = .video }
        for e in ["jpg", "jpeg", "png", "heic", "heif", "raw", "cr2", "cr3", "nef", "arw", "dng", "tif", "tiff", "psd", "gif", "webp", "bmp", "svg", "ai", "sketch", "fig"] { m[e] = .photos }
        for e in ["mp3", "wav", "m4a", "flac", "aiff", "aif", "aac", "ogg", "opus", "mid", "caf"] { m[e] = .audio }
        for e in ["pdf", "doc", "docx", "xls", "xlsx", "ppt", "pptx", "key", "pages", "numbers", "txt", "md", "rtf", "csv", "epub", "odt"] { m[e] = .documents }
        for e in ["swift", "js", "ts", "tsx", "jsx", "py", "java", "kt", "c", "cc", "cpp", "h", "hpp", "m", "go", "rs", "rb", "php", "cs", "json",
                  "html", "css", "scss", "yaml", "yml", "sh", "gradle", "xml", "sql", "ipynb", "unity", "prefab", "asset", "meta", "lock"] { m[e] = .code }
        for e in ["dmg", "pkg", "mpkg", "zip", "tar", "gz", "tgz", "xz", "bz2", "7z", "rar", "iso", "xip", "img"] { m[e] = .archives }
        for e in ["gguf", "safetensors", "ckpt", "pt", "pth", "onnx", "mlmodel"] { m[e] = .other }
        return m
    }()

    public static func of(_ name: String) -> FileKind { byType[(name as NSString).pathExtension.lowercased()] ?? .other }
}

/// One box on the space map: a folder, a file, or a group of small things.
public final class MapNode: Identifiable {
    public let name: String
    public let isDir: Bool
    /// Not a real file or folder: "Small files", "macOS itself", "Free space".
    public let synthetic: Bool
    public internal(set) var bytes: Int64 = 0
    public internal(set) var files = 0
    /// When anything inside last changed, in seconds since 1970.
    public internal(set) var newest: Double = 0
    public internal(set) var kind: FileKind = .other
    public internal(set) var children: [MapNode] = []
    public internal(set) weak var parent: MapNode?
    /// Set on the top of a real subtree, such as the home folder.
    let base: String?
    /// A short note for synthetic boxes.
    public internal(set) var note = ""
    /// The box of small things grouped together inside a folder.
    public internal(set) var grouped = false
    /// The box for what SpaceSmith moved to the Trash.
    public internal(set) var isTrash = false

    init(_ name: String, dir: Bool, synthetic: Bool = false, base: String? = nil) {
        self.name = name
        isDir = dir
        self.synthetic = synthetic
        self.base = base
    }

    public var id: ObjectIdentifier { ObjectIdentifier(self) }
    public var path: String? {
        if synthetic { return nil }
        if let base { return base }
        guard let p = parent?.path else { return nil }
        return p + "/" + name
    }
    /// Folders the map can open.
    public var canOpen: Bool { isDir && !children.isEmpty }
    public var trail: [MapNode] {
        var out: [MapNode] = [], n: MapNode? = self
        while let x = n { out.insert(x, at: 0); n = x.parent }
        return out
    }

    func add(_ c: MapNode) {
        c.parent = self
        children.append(c)
    }

    /// Every node below this one, depth first, with this one first.
    public func walk(_ body: (MapNode) -> Void) {
        body(self)
        for c in children { c.walk(body) }
    }

    // MARK: Changing the map after a move, a put-back or a delete

    /// Changes the size of this box and of every box around it.
    public func grow(by bytes: Int64, files: Int = 0) {
        var n: MapNode? = self
        while let x = n {
            x.bytes = max(0, x.bytes + bytes)
            x.files = max(0, x.files + files)
            n = x.parent
        }
    }

    /// Takes this box off the map. It keeps the folder it was in, so `putBack()` can return it.
    public func takeOff() {
        guard let p = parent, let i = p.children.firstIndex(where: { $0 === self }) else { return }
        p.children.remove(at: i)
        p.grow(by: -bytes, files: -files)
        p.reorder()
        home = p
    }

    /// Returns a box taken off with `takeOff()` to its folder.
    public func putBack() {
        guard let p = home, parent == nil || parent === p, !p.children.contains(where: { $0 === self }) else { return }
        p.add(self)
        p.grow(by: bytes, files: files)
        reorder()
        home = nil
    }
    private weak var home: MapNode?

    /// Puts a box in this folder, in size order.
    public func insert(_ c: MapNode) {
        add(c)
        grow(by: c.bytes, files: c.files)
        c.reorder()
    }

    /// Puts boxes back in size order after this one changed size: in its folder and every folder around it.
    public func reorder() {
        var n = parent
        while let x = n {
            x.children.sort { ($0.bytes, $1.name) > ($1.bytes, $0.name) }
            n = x.parent
        }
    }

    /// The box that stands for what SpaceSmith moved to the Trash and has not deleted for good.
    public static func trash(_ bytes: Int64, files: Int) -> MapNode {
        let n = MapNode("In the Trash", dir: false, synthetic: true)
        n.bytes = bytes
        n.files = files
        n.isTrash = true
        n.note = "What you moved to the Trash with SpaceSmith. It still takes space until you delete it for good in Trash history."
        return n
    }

    /// A box for a file or folder that came back from the Trash after the map was drawn.
    public static func box(_ name: String, dir: Bool, bytes: Int64, files: Int) -> MapNode {
        let n = MapNode(name, dir: dir)
        n.bytes = bytes
        n.files = files
        n.newest = Date().timeIntervalSince1970
        n.kind = dir ? .other : FileKind.of(name)
        return n
    }

    /// Sets the size of a box that is not a real file, such as free space.
    public func setSize(_ bytes: Int64) { grow(by: bytes - self.bytes) }
}

/// Builds the space map: every folder and every file of 2 MB or more, with the rest grouped as
/// "Small files". It reads names and sizes only, never what is inside a file.
public final class MapBuilder {
    let place: Place
    let stop: () -> Bool
    let tick: (Int) -> Void
    let keep: Int64
    let home: String
    /// One file with two names takes its space once.
    let linked = Linked()
    /// What SpaceSmith has in the Trash, shown as its own box in the home folder.
    public var trash: (bytes: Int64, files: Int) = (0, 0)
    /// Gets a copy of the map so far, a few times a second while it is drawn. Called on the drawing thread.
    public var live: ((MapNode) -> Void)?

    /// The folders being listed right now, outermost first, with the small things counted so far.
    private final class Frame {
        let node: MapNode
        var small = (bytes: Int64(0), files: 0, newest: 0.0)
        init(_ node: MapNode) { self.node = node }
    }
    private var frames: [Frame] = []
    private var lastLive: UInt64 = 0
    /// How often a copy goes out, in nanoseconds.
    public var liveEvery: UInt64 = 400_000_000
    /// Levels and boxes in each live copy. The map shows three levels at a time.
    static let liveLevels = 5, liveBoxes = 6000

    public init(place: Place, keep: Int64 = 2_000_000, stop: @escaping () -> Bool = { false }, tick: @escaping (Int) -> Void = { _ in }) {
        self.place = place
        self.keep = keep
        self.stop = stop
        self.tick = tick
        home = place.home
    }

    /// The whole Mac on a real home; just the home folder on a made-up one.
    public func build() -> MapNode {
        guard place.real else { return withTrash(folder(home, name: "Your home folder", base: home)) }
        let root = MapNode("This Mac", dir: true, synthetic: true)
        frames = [Frame(root)]
        defer { frames = [] }
        let you = withTrash(folder(home, name: "Your home folder", base: home))
        root.add(you)
        let apps = folder("/Applications", name: "Applications", base: "/Applications")
        root.add(apps)
        let disk = Disk.space(home)
        var named = you.bytes + apps.bytes
        func part(_ name: String, _ bytes: Int64?, _ kind: FileKind, _ note: String) {
            guard let b = bytes, b > 0 else { return }
            let n = MapNode(name, dir: false, synthetic: true)
            n.bytes = b
            n.kind = kind
            n.note = note
            root.add(n)
            named += b
        }
        part("macOS itself", Volumes.used("/"), .system, "The sealed system files of macOS. Nothing can make them smaller.")
        let vm = ["/System/Volumes/VM", "/System/Volumes/Preboot", "/System/Volumes/Update", "/System/Volumes/xarts",
                  "/System/Volumes/iSCPreboot", "/System/Volumes/Hardware"].compactMap(Volumes.used).reduce(0, +)
        part("Swap, start-up and update files", vm, .system, "macOS manages these. Swap shrinks after a restart, and installing a waiting update frees its files.")
        let purge = Volumes.purgeable(home) ?? 0
        part("Space macOS frees by itself", purge, .system, "Time Machine copies kept on this Mac and other things macOS removes when it needs room.")
        let used = disk.total - disk.free
        part("Other system files", used - named, .system, "Shared Library folders, other users and files macOS keeps for itself. SpaceSmith does not look in here.")
        part("Free space", disk.free, .free, "Room left on the disk.")
        finish(root)
        return root
    }

    private func withTrash(_ you: MapNode) -> MapNode {
        guard trash.bytes > 0 else { return you }
        you.add(.trash(trash.bytes, files: trash.files))
        finish(you)
        return you
    }

    /// Folders shown as one box: apps, libraries, things a tool can rebuild, and private folders.
    private func single(_ path: String, _ name: String, siblings: Set<String>) -> FileKind? {
        let ext = (name as NSString).pathExtension.lowercased()
        if ext == "app" { return .apps }
        if ext == "photoslibrary" || ext == "photolibrary" || ext == "aplibrary" { return .photos }
        if ext == "musiclibrary" || ext == "logicx" || ext == "band" { return .audio }
        if ext == "imovielibrary" || ext == "fcpbundle" || ext == "tvlibrary" { return .video }
        if Guard.libraryBundles.contains(ext) || ["utm", "pvm", "vmwarevm", "vbox"].contains(ext) { return .other }
        if Guard.neverEnter.contains(name) { return name == "Mobile Documents" || name == "CloudStorage" ? .documents : name == ".git" ? .code : .other }
        if Rules.leftover(named: name, beside: siblings) != nil || Rules.isPythonEnv(path) { return .rebuildable }
        return nil
    }

    /// Folders whose every child is one cache.
    private func isCacheRoot(_ path: String) -> Bool {
        let rel = path.hasPrefix(home + "/") ? String(path.dropFirst(home.count + 1)) : path
        return rel == "Library/Caches" || rel == ".cache" || rel == "Library/Logs" || rel == "Library/Developer/Xcode/DerivedData"
            || Guard.hiddenRoots.contains(rel)
    }

    func folder(_ path: String, name: String, base: String? = nil, depth: Int = 0, hint: FileKind? = nil) -> MapNode {
        let node = MapNode(name, dir: true, base: base)
        guard let top = Files.info(path) else { return node }
        let frame = Frame(node)
        frames.append(frame)
        defer { frames.removeLast() }
        let entries = Files.list(path)
        tick(entries.count)
        let names = Set(entries.map(\.name))
        let cacheRoot = isCacheRoot(path)
        var mix: [FileKind: Int64] = [:]
        for e in entries {
            if stop() { break }
            share()
            let p = path + "/" + e.name
            var child: MapNode
            if e.isDir {
                guard e.st.st_dev == top.st_dev, p != place.home + "/.Trash" else { continue }
                let one: FileKind? = hint == .rebuildable && depth > 0 ? .rebuildable
                    : cacheRoot ? .rebuildable : single(p, e.name, siblings: names)
                if let k = one ?? (depth >= 14 ? hint ?? .other : nil) {
                    let m = Files.measure(p, linked: linked, stop: stop)
                    tick(m.files)
                    child = MapNode(e.name, dir: true)
                    child.bytes = m.bytes
                    child.files = m.files
                    child.newest = m.newest
                    child.kind = k
                } else {
                    child = folder(p, name: e.name, depth: depth + 1, hint: hint)
                }
            } else if e.isFile {
                if e.st.st_nlink > 1 && !linked.inodes.insert(e.st.st_ino).inserted { continue }
                child = MapNode(e.name, dir: false)
                child.bytes = e.bytesOnDisk
                child.files = 1
                child.newest = Files.seconds(e.st.st_mtimespec)
                child.kind = hint ?? FileKind.of(e.name)
            } else { continue }
            mix[child.kind, default: 0] += child.bytes
            if child.bytes >= keep {
                node.add(child)
            } else {
                frame.small.bytes += child.bytes
                frame.small.files += child.files
                frame.small.newest = max(frame.small.newest, child.newest)
            }
        }
        let small = frame.small
        if small.bytes > 0 {
            let s = MapNode("\(small.files.formatted()) small \(small.files == 1 ? "item" : "items")", dir: false, synthetic: true)
            s.bytes = small.bytes
            s.files = small.files
            s.newest = small.newest
            s.kind = .other
            s.note = "Files and folders under \(keep / 1_000_000) MB each, grouped so the map stays readable."
            s.grouped = true
            node.add(s)
        }
        node.kind = mix.max { $0.value < $1.value }?.key ?? .other
        // A coding project is code, whatever its biggest file is.
        if !names.isDisjoint(with: Rules.projectMarkers) && depth > 0 { node.kind = .code }
        finish(node)
        return node
    }

    private func finish(_ node: MapNode) {
        node.children.sort { ($0.bytes, $1.name) > ($1.bytes, $0.name) }
        node.bytes = node.children.reduce(0) { $0 + $1.bytes }
        node.files = node.children.reduce(0) { $0 + $1.files }
        node.newest = node.children.map(\.newest).max() ?? 0
    }

    // MARK: Live copies

    /// Sends a copy of the map so far, if the last one went out long enough ago.
    private func share() {
        guard let live, !frames.isEmpty else { return }
        let now = DispatchTime.now().uptimeNanoseconds
        guard now &- lastLive >= liveEvery else { return }
        lastLive = now
        live(snapshot())
    }

    /// A copy of the map as far as it is drawn: finished folders as they are, and the folders being
    /// listed with what they hold so far. The copy is new, so the screen can use it while drawing goes on.
    func snapshot() -> MapNode {
        // Sizes so far of the folders being listed, from the innermost out.
        var sofar = [(bytes: Int64, files: Int, newest: Double)](repeating: (0, 0, 0), count: frames.count)
        for i in frames.indices.reversed() {
            var t = frames[i].small
            for c in frames[i].node.children { t.bytes += c.bytes; t.files += c.files; t.newest = max(t.newest, c.newest) }
            if i + 1 < frames.count { t.bytes += sofar[i + 1].bytes; t.files += sofar[i + 1].files; t.newest = max(t.newest, sofar[i + 1].newest) }
            sofar[i] = t
        }
        var budget = Self.liveBoxes
        func copy(_ n: MapNode, frame: Int?, level: Int) -> MapNode {
            let c = MapNode(n.name, dir: n.isDir, synthetic: n.synthetic, base: n.base)
            (c.bytes, c.files, c.newest, c.kind, c.note, c.grouped, c.isTrash) = (n.bytes, n.files, n.newest, n.kind, n.note, n.grouped, n.isTrash)
            if let i = frame { (c.bytes, c.files, c.newest) = sofar[i] }
            budget -= 1
            guard level < Self.liveLevels, budget > 0 else { return c }
            var kids = n.children.map { (node: $0, frame: Int?.none, bytes: $0.bytes) }
            if let i = frame, i + 1 < frames.count { kids.append((frames[i + 1].node, i + 1, sofar[i + 1].bytes)) }
            if frame != nil { kids.sort { $0.bytes > $1.bytes } }
            for k in kids.prefix(400) where budget > 0 && k.bytes > 0 { c.add(copy(k.node, frame: k.frame, level: level + 1)) }
            // Small things counted so far, and anything left out of the copy.
            let shown = c.children.reduce(Int64(0)) { $0 + $1.bytes }
            if c.bytes > shown, !c.children.isEmpty {
                let rest = MapNode("Smaller items", dir: false, synthetic: true)
                rest.bytes = c.bytes - shown
                rest.files = max(0, c.files - c.children.reduce(0) { $0 + $1.files })
                rest.grouped = true
                rest.note = "Small files, and things still being measured."
                c.add(rest)
            }
            if frame != nil, n.isDir {
                var mix: [FileKind: Int64] = [:]
                for k in c.children where !k.synthetic { mix[k.kind, default: 0] += k.bytes }
                c.kind = mix.max { $0.value < $1.value }?.key ?? .other
            }
            return c
        }
        return copy(frames[0].node, frame: 0, level: 0)
    }
}

/// Squarified treemap: boxes as close to square as the sizes allow, so they are easy to compare.
public enum Treemap {
    public static func layout(_ values: [Double], in rect: CGRect) -> [CGRect] {
        var out = [CGRect](repeating: .zero, count: values.count)
        let total = values.reduce(0) { $0 + max($1, 0) }
        guard total > 0, rect.width > 0, rect.height > 0 else { return out }
        let scale = Double(rect.width * rect.height) / total
        let area = values.map { max($0, 0) * scale }
        var r = rect
        var i = 0
        func worst(_ from: Int, _ to: Int, _ sum: Double, _ side: Double) -> Double {
            let slice = area[from..<to]
            let hi = slice.max() ?? 0, lo = slice.min() ?? 0
            guard lo > 0, sum > 0 else { return .infinity }
            return max(side * side * hi / (sum * sum), sum * sum / (side * side * lo))
        }
        while i < area.count {
            if area[i] <= 0 { i += 1; continue }
            let side = Double(min(r.width, r.height))
            var j = i + 1, sum = area[i]
            var best = worst(i, j, sum, side)
            while j < area.count && area[j] > 0 {
                let w = worst(i, j + 1, sum + area[j], side)
                if w > best { break }
                best = w
                sum += area[j]
                j += 1
            }
            let thick = CGFloat(sum / side)
            if r.width >= r.height {
                var y = r.minY
                for k in i..<j {
                    let h = CGFloat(area[k]) / thick
                    out[k] = CGRect(x: r.minX, y: y, width: thick, height: h)
                    y += h
                }
                r = CGRect(x: r.minX + thick, y: r.minY, width: max(r.width - thick, 0), height: r.height)
            } else {
                var x = r.minX
                for k in i..<j {
                    let w = CGFloat(area[k]) / thick
                    out[k] = CGRect(x: x, y: r.minY, width: w, height: thick)
                    x += w
                }
                r = CGRect(x: r.minX, y: r.minY + thick, width: r.width, height: max(r.height - thick, 0))
            }
            i = j
        }
        return out
    }
}

/// One box as drawn: a folder frame with its name on top, or a box filled with colour.
public struct MapCell {
    public let rect: CGRect
    public let node: MapNode
    /// A folder whose insides are drawn too.
    public let frame: Bool
    public let depth: Int
}

public enum MapLayout {
    public static let header: CGFloat = 18

    /// Boxes for `root`'s insides, down to `levels` folders deep. A folder too small to show
    /// its insides is drawn as one box.
    public static func cells(_ root: MapNode, in rect: CGRect, levels: Int = 3, hideFree: Bool = true) -> [MapCell] {
        var out: [MapCell] = []
        func place(_ node: MapNode, _ r: CGRect, _ depth: Int) {
            let kids = node.children.filter { !(hideFree && $0.kind == .free) && $0.bytes > 0 }
            let rects = Treemap.layout(kids.map { Double($0.bytes) }, in: r)
            for (c, cr) in zip(kids, rects) {
                // A 2 px gap between neighbours.
                let box = cr.insetBy(dx: 1, dy: 1)
                guard box.width >= 2, box.height >= 2 else { continue }
                let open = c.canOpen && depth < levels && box.width >= 48 && box.height >= header + 24
                out.append(MapCell(rect: box, node: c, frame: open, depth: depth))
                if open {
                    place(c, CGRect(x: box.minX + 2, y: box.minY + header, width: box.width - 4, height: box.height - header - 2), depth + 1)
                }
            }
        }
        place(root, rect, 1)
        return out
    }

    /// The deepest box under a point.
    public static func hit(_ cells: [MapCell], _ p: CGPoint) -> MapCell? { cells.last { $0.rect.contains(p) } }
}

/// What the "Ask" box looks for. The on-device AI writes this from plain words; code does the matching.
public struct MapQuery: Equatable, Sendable {
    public var kinds: Set<FileKind> = []
    public var minBytes: Int64?
    public var maxBytes: Int64?
    public var olderThanDays: Int?
    public var newerThanDays: Int?
    public var name: String?
    public var folder: String?
    public init() {}

    public var isEmpty: Bool { self == MapQuery() }

    /// Matches files and boxes drawn as one piece, never folders that are opened up.
    public func matches(_ n: MapNode, now: Date = Date()) -> Bool {
        guard !n.synthetic || n.kind == .other, !n.canOpen else { return false }
        if !kinds.isEmpty && !kinds.contains(n.kind) { return false }
        if let m = minBytes, n.bytes < m { return false }
        if let m = maxBytes, n.bytes > m { return false }
        let age = Int(now.timeIntervalSince1970 - n.newest) / 86400
        if let d = olderThanDays, age < d { return false }
        if let d = newerThanDays, age > d { return false }
        if let w = name, !n.name.localizedCaseInsensitiveContains(w) { return false }
        if let f = folder, !(n.parent?.trail.contains { $0.name.localizedCaseInsensitiveCompare(f) == .orderedSame } ?? false) { return false }
        return true
    }

    /// Reads the AI's line, such as "kinds=video; min_mb=1000; older_days=365; name=; folder=".
    public static func parse(_ line: String) -> MapQuery? {
        var q = MapQuery(), seen = 0
        let words: [String: FileKind] = ["video": .video, "videos": .video, "movie": .video, "movies": .video, "photo": .photos, "photos": .photos,
                                         "image": .photos, "images": .photos, "music": .audio, "audio": .audio, "document": .documents,
                                         "documents": .documents, "code": .code, "app": .apps, "apps": .apps, "cache": .rebuildable,
                                         "caches": .rebuildable, "archive": .archives, "archives": .archives, "installer": .archives,
                                         "installers": .archives, "other": .other]
        for part in line.split(separator: ";") {
            let kv = part.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
            guard kv.count == 2 else { continue }
            let (k, v) = (kv[0], kv[1].trimmingCharacters(in: CharacterSet(charactersIn: "\"' ")))
            seen += 1
            guard !v.isEmpty, v != "none", v != "any", v != "null" else { continue }
            switch k {
            case "kinds": q.kinds = Set(v.split(separator: ",").compactMap { words[$0.trimmingCharacters(in: .whitespaces)] })
            case "min_mb": q.minBytes = Double(v).map { Int64($0 * 1_000_000) }
            case "max_mb": q.maxBytes = Double(v).map { Int64($0 * 1_000_000) }
            case "older_days": q.olderThanDays = Int(v)
            case "newer_days": q.newerThanDays = Int(v)
            case "name": q.name = v
            case "folder": q.folder = v
            default: seen -= 1
            }
        }
        return seen >= 3 ? q : nil
    }

    static let kindWords: [String: FileKind] = {
        var m: [String: FileKind] = [:]
        for w in ["video", "videos", "movie", "movies", "film", "films", "clip", "clips"] { m[w] = .video }
        for w in ["photo", "photos", "picture", "pictures", "pics", "image", "images", "screenshot", "screenshots", "wallpapers"] { m[w] = .photos }
        for w in ["music", "song", "songs", "audio", "podcast", "podcasts", "mp3", "mp3s"] { m[w] = .audio }
        for w in ["document", "documents", "docs", "pdf", "pdfs"] { m[w] = .documents }
        for w in ["code", "project", "projects", "repos"] { m[w] = .code }
        for w in ["app", "apps", "application", "applications"] { m[w] = .apps }
        for w in ["cache", "caches"] { m[w] = .rebuildable }
        for w in ["zip", "zips", "archive", "archives", "installer", "installers", "dmg", "dmgs"] { m[w] = .archives }
        return m
    }()

    /// Keeps only what the typed words back up. The small on-device model sometimes adds a field
    /// nobody asked for, or reads "the last month" the wrong way round, so each field is checked here.
    public func grounded(in phrase: String) -> MapQuery {
        let p = phrase.lowercased()
        func has(_ re: String) -> Bool { p.range(of: re, options: .regularExpression) != nil }
        let words = p.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
        var q = self
        q.kinds = Set(words.compactMap { Self.kindWords[$0] })
        if let n = q.name?.lowercased() {
            let byName = ["screenshot", "recording", "export", "backup", "copy"].contains { n.hasPrefix($0) }
            if !p.contains(n) || !(byName || has(#"\b(named|called|name|titled|containing)\b"#)) { q.name = nil }
        }
        if let f = q.folder, !p.contains(f.lowercased()) { q.folder = nil }
        if q.maxBytes != nil && !has(#"\b(under|less|smaller|below|up to|at most)\b"#) { q.maxBytes = nil }
        if q.minBytes != nil && !has(#"\d|\b(big|bigger|biggest|huge|large|larger|over|above)\b"#) { q.minBytes = nil }
        let recent = has(#"\b(last|past|this|recent|recently|new|newer|within|today|yesterday)\b"#)
        let old = has(#"\b(old|older|unused|haven'?t|have not|not (used|opened|touched|changed)|untouched|ago)\b"#)
        if recent && !old, let d = q.olderThanDays { q.newerThanDays = d; q.olderThanDays = nil }
        if old && !recent, let d = q.newerThanDays { q.olderThanDays = d; q.newerThanDays = nil }
        if !recent && !old && !has(#"\b(day|days|week|weeks|month|months|year|years|yesterday|today)\b"#) { q.olderThanDays = nil; q.newerThanDays = nil }
        // Exact numbers in the words win over the model's reading of them.
        if let days = Self.days(in: p) {
            if recent && !old { q.newerThanDays = days; q.olderThanDays = nil } else { q.olderThanDays = days; q.newerThanDays = nil }
        }
        let over = Self.size(in: p, after: #"over|above|bigger than|larger than|more than|greater than|at least"#)
        let under = Self.size(in: p, after: #"under|below|smaller than|less than|at most|up to"#)
        if over != nil || under != nil { (q.minBytes, q.maxBytes) = (over, under) }
        return q
    }

    static let numberWords: [String: Int] = ["a": 1, "an": 1, "one": 1, "two": 2, "three": 3, "four": 4, "five": 5, "six": 6,
                                             "seven": 7, "eight": 8, "nine": 9, "ten": 10, "eleven": 11, "twelve": 12, "eighteen": 18]

    /// "3 years", "two weeks", "this month", "yesterday" → days.
    static func days(in p: String) -> Int? {
        let unit: [String: Int] = ["day": 1, "week": 7, "month": 30, "year": 365]
        if let r = p.range(of: #"(\d+|a|an|one|two|three|four|five|six|seven|eight|nine|ten|eleven|twelve|eighteen)\s+(day|week|month|year)s?\b"#, options: .regularExpression) {
            let parts = p[r].split(separator: " ", omittingEmptySubsequences: true)
            let n = Int(parts[0]) ?? numberWords[String(parts[0])] ?? 1
            let u = String(parts[1]).replacingOccurrences(of: "s", with: "", options: .anchored, range: nil)
            return n * (unit.first { u.hasPrefix($0.key) }?.value ?? 1)
        }
        if let r = p.range(of: #"\b(this|last|past)\s+(day|week|month|year)\b"#, options: .regularExpression) {
            let u = String(p[r].split(separator: " ").last ?? "")
            return unit[u]
        }
        if p.range(of: #"\b(yesterday|today)\b"#, options: .regularExpression) != nil { return 1 }
        return nil
    }

    /// "over 1.5 GB" → bytes, for the given words in front.
    static func size(in p: String, after words: String) -> Int64? {
        guard let r = p.range(of: "\\b(\(words))\\s+(\\d+(?:\\.\\d+)?)\\s*(kb|mb|gb|tb)\\b", options: .regularExpression) else { return nil }
        let m = String(p[r])
        guard let n = m.range(of: #"\d+(?:\.\d+)?"#, options: .regularExpression).flatMap({ Double(m[$0]) }) else { return nil }
        let scale: Double = m.hasSuffix("tb") ? 1e12 : m.hasSuffix("gb") ? 1e9 : m.hasSuffix("mb") ? 1e6 : 1e3
        return Int64(n * scale)
    }

    /// The query in plain words, so you can see what the AI understood.
    public var words: String {
        var s: [String] = []
        s.append(kinds.isEmpty ? "Anything" : kinds.sorted { $0.rawValue < $1.rawValue }.map(\.title).joined(separator: " or "))
        if let m = minBytes { s.append("over \(sizeText(m))") }
        if let m = maxBytes { s.append("under \(sizeText(m))") }
        if let d = olderThanDays { s.append("not changed for \(d) days") }
        if let d = newerThanDays { s.append("changed in the last \(d) days") }
        if let n = name { s.append("named like \"\(n)\"") }
        if let f = folder { s.append("in \(f)") }
        return s.joined(separator: ", ")
    }
}

/// Plain facts about one folder, for the AI to put into words and for checking its words.
public enum FolderFacts {
    public static func of(_ n: MapNode, clearable: [Safety: Int64], now: Date = Date()) -> (lines: [String], plain: String) {
        let safe = clearable[.safe] ?? 0, check = (clearable[.review] ?? 0) + (clearable[.careful] ?? 0)
        var mix: [FileKind: Int64] = [:], old: Int64 = 0
        func leaves(_ x: MapNode) {
            if x.children.isEmpty {
                mix[x.kind, default: 0] += x.bytes
                if now.timeIntervalSince1970 - x.newest > 365 * 86400 { old += x.bytes }
            } else { x.children.forEach(leaves) }
        }
        leaves(n)
        let top = mix.sorted { $0.value > $1.value }.prefix(3).filter { $0.value > 0 }
        var lines = ["Folder: \(n.name)", "Total size: \(sizeText(n.bytes)) in \(n.files.formatted()) files"]
        lines.append("Biggest kinds: " + top.map { "\($0.key.title.lowercased()) \(sizeText($0.value))" }.joined(separator: ", "))
        lines.append("Not changed for over a year: \(sizeText(old))")
        let kids = n.children.filter { !$0.synthetic }.prefix(3)
        if !kids.isEmpty { lines.append("Biggest items: " + kids.map { "\($0.name) \(sizeText($0.bytes))" }.joined(separator: ", ")) }
        lines.append("Likely safe to clear now: \(sizeText(safe))")
        lines.append("Could be cleared after you check it: \(sizeText(check))")
        var plain = top.first.map { "Mostly \($0.key.title.lowercased()): \(sizeText($0.value)) of \(sizeText(n.bytes))." } ?? "Empty."
        if old > 0 { plain += " \(sizeText(old)) has not changed for over a year." }
        if safe > 0 { plain += " \(sizeText(safe)) is likely safe to clear now." }
        if check > 0 { plain += " \(sizeText(check)) more could go after you check it." }
        if safe + check == 0 { plain += " SpaceSmith found nothing to clear here." }
        return (lines, plain)
    }

    /// True when every size the AI wrote appears in the facts, so it made none up.
    public static func honest(_ text: String, _ lines: [String]) -> Bool {
        let facts = lines.joined(separator: " ")
        let pattern = #"\d+(?:[.,]\d+)?\s?(?:bytes|KB|MB|GB|TB)"#
        guard let re = try? NSRegularExpression(pattern: pattern) else { return false }
        let ns = text as NSString
        return re.matches(in: text, range: NSRange(location: 0, length: ns.length)).allSatisfy { m in
            facts.contains(ns.substring(with: m.range).replacingOccurrences(of: "\u{00a0}", with: " "))
        }
    }
}
