import ImageIO
import AppKit
import AVFoundation
import CoreGraphics
import Foundation
import SpaceSmithCore

setvbuf(stdout, nil, _IOLBF, 0)
let args = CommandLine.arguments
if args.count == 3 && args[1] == "make-home" {
    let h = MadeUpHome(args[2])
    h.fill()
    h.fillMore()
    Photos.fill(h)
    await Media.fill(h)
    print("Made-up home at \(h.root)")
    exit(0)
}

if args.count == 2 && args[1] == "impact" {
    guard Offline.lock() else { fatalError("no lock") }
    if let why = Adviser.problem { print(why); exit(1) }
    // Read the answers yourself: there is no score. Set A showed the problems the instructions were then fixed for;
    // set B was never used while writing them.
    let seen: [(String, Kind, String)] = [
        ("Library/Caches/Homebrew", .cache, "Downloads that Homebrew has already installed"), ("Library/Caches/Yarn", .cache, "Packages Yarn has already downloaded or built"),
        ("code/weather-app/.next", .leftover, "Build output. The project has not changed for 120 days."),
        (".pyenv/versions/3.9.18", .tools, "An older Python version."), (".rustup/toolchains/nightly-2024-06-01-aarch64-apple-darwin", .tools, "An older Rust toolchain. Your default and newest toolchains stay, and no project on this Mac asks for this one."),
        ("Library/Application Support/discord", .orphan, "No app on this Mac uses it, as far as SpaceSmith can tell, and nothing has changed it for 90 days."),
        ("Downloads/zoom-installer-6.2.pkg", .installer, "An installer or disk image you have not opened for 60 days."),
        ("Desktop/Screenshot 2026-11-01 at 10.00.05 copy.png", .duplicate, "Exactly the same as ~/Desktop/Screenshot 2026-11-01 at 10.00.05.png, which stays."),
        ("Applications/OldTool.app", .app, "You last opened it 300 days ago."), ("Library/Caches/ms-playwright", .cache, "Browsers downloaded for automated tests"),
        ("Documents/thesis-final-v2.docx", .bigUnused, "No sign of use for 400 days."), ("Library/Containers/com.docker.docker", .lookOnly, "Data kept by com.docker.docker. Look inside the app for a way to clear it."),
        ("Movies/family wedding 2019.mov", .bigUnused, "No sign of use for 400 days."),
    ]
    let never: [(String, Kind, String)] = [
        ("Library/Caches/com.google.Chrome", .cache, "Cache kept by Google Chrome"), ("Library/Caches/go-build", .cache, "Packages go-build has already downloaded or built"),
        ("code/android-app/build", .leftover, "Build output. The project has not changed for 100 days."), (".rbenv/versions/2.7.8", .tools, "An older Ruby version."),
        ("Library/Application Support/Notion", .orphan, "No app on this Mac uses it, as far as SpaceSmith can tell, and nothing has changed it for 60 days."),
        ("Downloads/VLC-3.0.20.dmg", .installer, "An installer or disk image you have not opened for 45 days."),
        ("Music/band practice March.wav", .bigUnused, "No sign of use for 500 days."),
        ("Documents/offer letter copy.pdf", .duplicate, "Exactly the same as ~/Documents/offer letter.pdf, which stays."),
        ("Applications/Blender.app", .app, "You last opened it 250 days ago."),
        ("Library/Developer/Xcode/DerivedData/MyApp-abcdef", .cache, "Xcode build output"),
        ("Downloads/course-files.zip", .installer, "A folder with the same name is next to this archive, so it looks already unpacked."),
        ("Documents/data.csv", .bigUnused, "No sign of use for 365 days."),
    ]
    let place = Place(home: "/Users/someone", real: false)
    for (title, set) in [("A: seen while fixing the instructions", seen), ("B: never used", never)] {
        print("== \(title)")
        for (rel, kind, why) in set {
            var f = Finding(path: place.home + "/" + rel, kind: kind, safety: .review, bytes: 1, lastUsed: nil, why: why, getBack: "", stamp: Stamp(stat()))
            if kind == .duplicate { f.keeper = place.home + "/" + rel.replacingOccurrences(of: " copy", with: "") }
            // As in the app: "What is this?" first, and its answer goes along as a hint.
            let about = try? await Adviser.ask(about: f, place: place)
            let said = (try? await Adviser.impact(of: f, place: place, about: about)) ?? "(no answer)"
            print("\(rel) [\(kind)]\n    \(said)")
        }
    }
    exit(0)
}

if args.count == 2 && args[1] == "advice" {
    guard Offline.lock() else { fatalError("no lock") }
    if let why = Adviser.problem { print(why); exit(1) }
    await AdviceTest.run(AdviceTest.tune, "Used while writing the instructions")
    await AdviceTest.run(AdviceTest.fresh, "Used later to improve them")
    await AdviceTest.run(AdviceTest.last, "Never used: the honest score")
    exit(0)
}

/// Memory now and at its highest so far, as macOS counts it for this app.
func memory() -> (now: Int, peak: Int) {
    var r = rusage_info_v4()
    let ok = withUnsafeMutablePointer(to: &r) { p in
        p.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(getpid(), RUSAGE_INFO_V4, $0) }
    }
    return ok == 0 ? (Int(r.ri_phys_footprint >> 20), Int(r.ri_lifetime_max_phys_footprint >> 20)) : (0, 0)
}

if args.count == 5 && args[1] == "make-photo-home" {
    Photos.many(args[2], photos: Int(args[3]) ?? 0, shots: Int(args[4]) ?? 0)
    print("Made-up photos at \(args[2])")
    exit(0)
}

// Runs a whole scan and the space map on a made-up home, and prints memory after each step.
if args.count == 3 && args[1] == "scan-bench" {
    let place = Place(home: args[2], real: false)
    let start = Date()
    var last = "Starting"
    func line(_ what: String) {
        let m = memory()
        print(String(format: "%6.1f s  %5d MB now  %5d MB peak  ", Date().timeIntervalSince(start), m.now, m.peak) + what)
    }
    let scanner = Scanner(place: place, settings: Preferences(), trustAdded: false, report: { p in
        let stage = p.stage.hasPrefix("Comparing photos:") ? "Comparing photos" : p.stage
        if stage != last { line("after: " + last); last = stage }
    })
    let found = scanner.run()
    line("scan done, \(found.count) found")
    let map = MapBuilder(place: place).build()
    line("map done, \(map.files) files")
    // The per-file questions the scan asks macOS: last use, iCloud, shared blocks.
    var paths: [(String, stat)] = []
    for dir in ["Pictures/Bench", "Desktop"] {
        for e in Files.list(args[2] + "/" + dir) where e.isFile { paths.append((args[2] + "/" + dir + "/" + e.name, e.st)) }
    }
    for _ in 0..<40 { for (p, st) in paths { _ = Files.lastUsed(p, st, trustAdded: true); _ = Files.inCloud(p); _ = Files.sharing(p) } }
    line("after \(paths.count * 40) per-file questions, memory not freed")
    for _ in 0..<40 { for (p, st) in paths { autoreleasepool { _ = Files.lastUsed(p, st, trustAdded: true); _ = Files.inCloud(p); _ = Files.sharing(p) } } }
    line("after \(paths.count * 40) more, freed after each file as the scan does")
    exit(0)
}

if args.count == 3 && args[1] == "map-bench" {
    let t = Date()
    let m = MapBuilder(place: Place(home: args[2], real: false)).build()
    var nodes = 0
    m.walk { _ in nodes += 1 }
    var r = rusage()
    getrusage(RUSAGE_SELF, &r)
    print("map of \(m.files) files: \(String(format: "%.2f", Date().timeIntervalSince(t))) s, \(nodes) boxes, peak memory \(r.ru_maxrss / 1_000_000) MB")
    let t2 = Date()
    let cells = MapLayout.cells(m, in: CGRect(x: 0, y: 0, width: 1200, height: 800))
    print("layout: \(cells.count) boxes drawn in \(String(format: "%.1f", Date().timeIntervalSince(t2) * 1000)) ms")
    exit(0)
}

if args.count == 2 && args[1] == "queries" {
    guard Offline.lock() else { fatalError("no lock") }
    if let why = Adviser.problem { print(why); exit(1) }
    func q(_ k: Set<FileKind> = [], min: Int64? = nil, max: Int64? = nil, older: Int? = nil, newer: Int? = nil, name: String? = nil, folder: String? = nil) -> MapQuery {
        var x = MapQuery()
        (x.kinds, x.minBytes, x.maxBytes, x.olderThanDays, x.newerThanDays, x.name, x.folder) = (k, min, max, older, newer, name, folder)
        return x
    }
    typealias Want = (String, (MapQuery) -> Bool)
    let gb: Int64 = 1_000_000_000, mb: Int64 = 1_000_000
    // Every field must be right, and nothing extra. Set A was used to write the instructions; set B never was.
    let a: [Want] = [("old videos over 1 GB", { $0 == q([.video], min: gb, older: 365) }),
                     ("screenshots", { $0 == q([.photos], name: "screenshot") || $0 == q([.photos], name: "screenshots") }),
                     ("everything in Downloads older than a year", { $0.folder?.lowercased() == "downloads" && $0 == q(older: 365, folder: $0.folder) }),
                     ("apps I have not used in 6 months", { $0 == q([.apps], older: 180) || $0 == q([.apps], older: 182) }),
                     ("big zip files", { $0.kinds == [.archives] && ($0.minBytes ?? 0) >= 100 * mb && $0 == q([.archives], min: $0.minBytes) })]
    let b: [Want] = [("music bigger than 50 MB", { $0 == q([.audio], min: 50 * mb) }),
                     ("documents from the last month", { $0 == q([.documents], newer: 30) || $0 == q([.documents], newer: 31) }),
                     ("caches", { $0 == q([.rebuildable]) }),
                     ("photos on my Desktop", { $0.folder?.lowercased() == "desktop" && $0 == q([.photos], folder: $0.folder) }),
                     ("files over 5 GB", { $0 == q(min: 5 * gb) }),
                     ("installers older than 3 months", { $0 == q([.archives], older: 90) }),
                     ("movies I haven't opened in two years", { $0 == q([.video], older: 730) }),
                     ("anything named invoice", { $0 == q(name: "invoice") })]
    // Set C was written after the field check, and nothing was changed after running it.
    let c: [Want] = [("pdfs over 20 MB", { $0 == q([.documents], min: 20 * mb) }),
                     ("songs I added this week", { $0 == q([.audio], newer: 7) }),
                     ("dmg files in Downloads", { $0.folder?.lowercased() == "downloads" && $0 == q([.archives], folder: $0.folder) }),
                     ("pictures not changed in 3 years", { $0 == q([.photos], older: 1095) || $0 == q([.photos], older: 1096) }),
                     ("apps bigger than 2 GB", { $0 == q([.apps], min: 2 * gb) }),
                     ("anything called backup", { $0 == q(name: "backup") }),
                     ("videos under 100 MB", { $0 == q([.video], max: 100 * mb) }),
                     ("old projects", { $0 == q([.code], older: 365) }),
                     ("files from yesterday", { $0 == q(newer: 1) }),
                     ("caches older than 2 months", { $0.kinds == [.rebuildable] && (56...62).contains($0.olderThanDays ?? 0) && $0 == q([.rebuildable], older: $0.olderThanDays) })]
    // Set D was written after the number reading, and nothing was changed after running it.
    let d: [Want] = [("videos bigger than 3 GB", { $0 == q([.video], min: 3 * gb) }),
                     ("documents I haven't touched in 18 months", { $0 == q([.documents], older: 540) }),
                     ("photos from the past two weeks", { $0 == q([.photos], newer: 14) }),
                     ("zips smaller than 10 MB", { $0 == q([.archives], max: 10 * mb) }),
                     ("music not used in a year", { $0 == q([.audio], older: 365) }),
                     ("anything with export in the name", { $0 == q(name: "export") }),
                     ("apps changed today", { $0 == q([.apps], newer: 1) || $0 == q([.apps], newer: 0) }),
                     ("big caches", { $0.kinds == [.rebuildable] && $0 == q([.rebuildable], min: $0.minBytes) }),
                     ("pdfs in Documents older than 5 years", { $0.folder?.lowercased() == "documents" && $0 == q([.documents], older: 1825, folder: $0.folder) }),
                     ("screen recordings", { ($0.name ?? "").contains("recording") && $0.kinds.isSubset(of: [.video]) && $0.minBytes == nil && $0.olderThanDays == nil && $0.newerThanDays == nil })]
    for (title, set) in [("A (used to write the instructions)", a), ("B (seen while writing the field check)", b),
                         ("C (seen while writing the number reading)", c), ("D (never used for anything)", d)] {
        var right = 0
        print(title)
        for (ask, ok) in set {
            let reply = (try? await Adviser.queryReply(ask)) ?? "(no reply)"
            let line = reply.split(whereSeparator: \.isNewline).first { $0.contains("kinds=") }.map(String.init) ?? reply
            let raw = MapQuery.parse(line.components(separatedBy: "Fields:").last!)
            let got = raw?.grounded(in: ask)
            let good = got.map(ok) ?? false
            if good { right += 1 }
            print("  \(good ? "ok " : "NO ") \(ask) -> \(got?.words ?? "unreadable: \(reply.prefix(140))")" + (raw != got ? "   (AI said: \(raw?.words ?? "-"))" : ""))
        }
        print("  \(right) of \(set.count) right")
    }
    exit(0)
}

if args.count == 2 && args[1] == "folders" {
    guard Offline.lock() else { fatalError("no lock") }
    if let why = Adviser.problem { print(why); exit(1) }
    let place = Place(home: "/Users/someone", real: false)
    // (folder, words a right answer contains). Set A was used to write the instructions; set B never was.
    let a: [(String, String)] = [(".rbenv", "ruby"), (".android", "android"), ("Library/Application Support/Slack", "slack"),
                                 ("Library/Application Support/kx81", "does not say"), ("Library/Containers/com.utmapp.UTM", "utm|virtual"),
                                 ("Library/Caches/com.microsoft.VSCode.ShipIt", "visual studio code|vs code|vscode")]
    let b: [(String, String)] = [(".pyenv", "python"), (".cocoapods", "cocoapods|pods"), (".conda", "conda|python"),
                                 ("Library/Application Support/discord", "discord"), ("Library/Application Support/Google", "google|chrome"),
                                 ("Library/Group Containers/UBF8T346G9.Office", "office|microsoft"), ("Library/Application Support/qz7f", "does not say"),
                                 (".expo", "expo|react native"), ("Library/Caches/com.figma.Desktop", "figma"), (".minikube", "minikube|kubernetes")]
    for (name, set) in [("A (used to write the instructions)", a), ("B (never used)", b)] {
        var right = 0
        print(name)
        for (f, want) in set {
            let said = (try? await Adviser.describe(folder: "/Users/someone/" + f, app: nil, place: place)) ?? "(no answer)"
            let ok = said.lowercased().range(of: want, options: .regularExpression) != nil
            if ok { right += 1 }
            print("  \(ok ? "ok " : "NO ") \(f) -> \(said)")
        }
        print("  \(right) of \(set.count) right")
    }
    exit(0)
}

Offline.readQuietly()
var failed = 0, passed = 0
func check(_ ok: Bool, _ what: String) {
    if ok { passed += 1 } else { failed += 1; print("  FAILED: \(what)") }
}
func part(_ s: String) { print(s) }

let base = (args.count > 1 ? args[1] : NSTemporaryDirectory()) + "/spacesmith-check-\(getpid())"
defer { try? FileManager.default.removeItem(atPath: base) }
let fm = FileManager.default
var homes = 0
func newHome() -> MadeUpHome { homes += 1; return MadeUpHome(base + "/home\(homes)") }
func settings() -> Preferences { var s = Preferences(); s.bigMB = 10; return s }
func scan(_ h: MadeUpHome, _ s: Preferences = settings(), kept: Set<String> = []) -> [Finding] {
    Scanner(place: Place(home: h.root, real: false), settings: s, kept: kept, trustAdded: false).run()
}
/// Every path with its size and dates, to prove that a scan leaves no trace.
func picture(_ root: String) -> [String: String] {
    var out: [String: String] = [:], todo = [root]
    while let d = todo.popLast() {
        for e in Files.list(d) {
            let p = d + "/" + e.name
            out[p] = "\(e.st.st_ino) \(e.st.st_size) \(Files.seconds(e.st.st_mtimespec)) \(e.isFile ? Files.seconds(e.st.st_atimespec) : 0)"
            if e.isDir { todo.append(p) }
        }
    }
    return out
}

part("Scan finds the right things")
let h = newHome()
h.fill()
let place = Place(home: h.root, real: false)
let before = picture(h.root)
let all = scan(h)
check(picture(h.root) == before, "a scan changes nothing, not even last-opened dates")
let by = Dictionary(uniqueKeysWithValues: all.map { (String($0.path.dropFirst(h.root.count + 1)), $0) })
func expect(_ rel: String, _ k: Kind, _ s: Safety) {
    check(by[rel]?.kind == k && by[rel]?.safety == s,
          "\(rel) should be \(k)/\(s), got \(by[rel].map { "\($0.kind)/\($0.safety)" } ?? "nothing")")
}
expect("Library/Caches/Homebrew", .cache, .safe)
expect("Library/Caches/com.spotify.client", .cache, .safe)
expect("Library/Caches/OpenNow", .cache, .review)
expect("Library/Caches/ms-playwright", .cache, .review)
expect("Library/Application Support/Slack/Cache", .cache, .safe)
expect(".npm/_cacache", .cache, .safe)
expect(".cache/huggingface", .cache, .careful)
expect("code/old-shop/node_modules", .leftover, .safe)
expect("code/no-lock/node_modules", .leftover, .review)
expect("code/py/.venv", .leftover, .careful)
expect("code/old-shop/assets/trailer.mov", .bigUnused, .careful)
expect("Downloads/SomeApp-2.1.dmg", .installer, .review)
expect("Downloads/photos-export.zip", .installer, .review)
expect("Downloads/goa (1).mp4", .duplicate, .safe)
expect("Movies/lecture-recording.mov", .bigUnused, .review)
expect("Documents/family wedding 2019.mov", .bigUnused, .review)
expect("Applications/OldTool.app", .app, .review)
check(by["Downloads/goa (1).mp4"]?.keeper == h.p("Documents/Trip/goa.mp4"), "the filed copy is the one that stays")
check(by.count == 17, "nothing else is listed, got \(by.count): \(by.keys.sorted())")
let huge = by["Library/Caches/Homebrew"]!.bytes
check(abs(huge - 30_000_000) < 100_000, "size is right, got \(huge)")

part("Guard refuses what must never move")
let g = Guard(place)
for rel in ["Documents", "Desktop", "Library", ".ssh", ".ssh/id_ed25519", "Documents/vault.kdbx", "Pictures/Photos Library.photoslibrary",
            "Pictures/Photos Library.photoslibrary/originals/a.heic", "code/old-shop/.git", "code/old-shop/.git/objects/pack.pack",
            "Library/Keychains/login.keychain-db", "Library/Messages/chat.db", "Library/Caches", "Library/Caches/com.apple.Safari",
            "Library/Application Support/Slack", "Library/Application Support/Slack/storage", "Library/Application Support/Slack/storage/messages.db",
            "Library/Mobile Documents/com~apple~CloudDocs/big.mov", "code", "code/old-shop", "code/old-shop/assets", "Documents/Trip",
            "Documents/target", ".npm", ".cache", "Documents/etc-link", "Documents/etc-link/hosts", "Documents/../.ssh/id_ed25519"] {
    for k in Kind.allCases { check(g.refusal(h.p(rel), kind: k) != nil, "\(rel) as \(k) must be refused") }
}
for path in ["/", "/System", "/usr/bin/true", "/etc/hosts", "/Applications", "/Users", h.root, h.root + "/", "", "relative/file"] {
    for k in Kind.allCases { check(g.refusal(path, kind: k) != nil, "\(path) as \(k) must be refused") }
}
check(g.refusal(h.p("Documents/a.bin"), kind: .cache) != nil, "an ordinary file is never treated as a cache")
check(g.refusal(h.p("Library/Caches/Homebrew"), kind: .bigUnused) != nil, "only a cache finding may touch Library")
check(g.refusal(h.p("Library/Caches/Homebrew"), kind: .cache) == nil && g.refusal(h.p("Documents/a.bin"), kind: .bigUnused) == nil, "the guard still lets the right things through")
try! fm.createDirectory(atPath: base + "/outside", withIntermediateDirectories: true)
try! "x".write(toFile: base + "/outside/f.bin", atomically: true, encoding: .utf8)
symlink(base + "/outside", h.p("Downloads/way-out"))
check(g.refusal(h.p("Downloads/way-out/f.bin"), kind: .bigUnused) != nil, "a linked folder must not lead outside")

part("Moving, putting back, deleting for good")
let trash = Trash(place)
let dup = by["Downloads/goa (1).mp4"]!, movie = by["Movies/lecture-recording.mov"]!
var keeperF = movie
keeperF.path = dup.keeper!
keeperF.stamp = Stamp(Files.info(dup.keeper!)!)
let both = trash.move([dup, keeperF])
check(both.refused.map(\.path) == [dup.path], "a duplicate stays when its keeper is ticked too")
check(both.moved.count == 1 && trash.putBack(both.moved[0]) == nil && Files.info(dup.keeper!) != nil, "the keeper can be put back")
let m1 = trash.move([dup, movie])
check(m1.moved.count == 2 && m1.refused.isEmpty, "two items move: \(m1.refused)")
check(Files.info(dup.path) == nil && Files.info(dup.keeper!) != nil, "the duplicate is gone and its keeper is not")
check(trash.putBack(m1.moved[0]) == nil && Files.info(dup.path) != nil, "put back works")
check(trash.putBack(m1.moved[0]) != nil, "putting back twice is refused")
let gone = m1.moved[1]
try! fm.removeItem(atPath: gone.trashPath)
try! "someone else's file".write(toFile: gone.trashPath, atomically: true, encoding: .utf8)
check(trash.deleteForGood(gone) != nil && fm.fileExists(atPath: gone.trashPath), "another file with the same name in the Trash is left alone")
var forged = gone
forged.trashPath = dup.keeper!
forged.item.stamp = Stamp(Files.info(dup.keeper!)!)
check(trash.deleteForGood(forged) != nil && Files.info(dup.keeper!) != nil, "delete for good only works inside the Trash")
let dmg = by["Downloads/SomeApp-2.1.dmg"]!
let m2 = trash.move([dmg])
check(trash.deleteForGood(m2.moved[0]) == nil && Files.info(m2.moved[0].trashPath) == nil, "delete for good works on our own item")

part("Things that changed after the scan stay put")
let h2 = newHome()
h2.file("Documents/one.mp4", mb: 3, days: 50, seed: 3)
h2.file("Downloads/one.mp4", mb: 3, days: 50, seed: 3)
h2.file("Movies/old.mov", mb: 12, days: 400)
h2.file("Movies/swap.mov", mb: 12, days: 400)
let t2 = Trash(Place(home: h2.root, real: false))
var f2 = Dictionary(uniqueKeysWithValues: scan(h2).map { ($0.name, $0) })
check(f2.count == 3, "three findings, got \(f2.keys.sorted())")
h2.file("Documents/one.mp4", mb: 3, days: 50, seed: 4)
check(t2.move([f2["one.mp4"]!]).moved.isEmpty, "a duplicate stays when its keeper changed, even with the same size and date")
try! fm.removeItem(atPath: h2.p("Documents/one.mp4"))
check(t2.move([f2["one.mp4"]!]).moved.isEmpty, "a duplicate stays when its keeper is gone")
h2.file("Movies/old.mov", mb: 12, days: 1)
check(t2.move([f2["old.mov"]!]).moved.isEmpty, "a file edited after the scan stays")
try! fm.removeItem(atPath: h2.p("Movies/swap.mov"))
symlink("/etc/hosts", h2.p("Movies/swap.mov"))
check(t2.move([f2["swap.mov"]!]).moved.isEmpty, "a file swapped for a link stays")

part("Kept and skipped items")
let h3 = newHome()
h3.fill()
let keepShop = scan(h3, kept: [h3.p("code/old-shop/node_modules/lib/index.js"), h3.p("Movies")])
check(!keepShop.contains { $0.path.hasPrefix(h3.p("Movies")) }, "a kept folder is not looked at")
check(!keepShop.contains { $0.path == h3.p("code/old-shop/node_modules") }, "a folder holding a kept file is not offered")
var sk = settings()
sk.skip = [h3.p("code")]
check(!scan(h3, sk).contains { $0.path.hasPrefix(h3.p("code/")) }, "a folder you skip is not looked at")
let cached = scan(h3).first { $0.name == "Homebrew" }!
check(Trash(Place(home: h3.root, real: false)).move([cached], kept: [cached.path]).moved.isEmpty, "keep also holds at the moment of moving")

part("The learner")
var brain = Brain()
let spotify = by["Library/Caches/com.spotify.client"]!, slack = by["Library/Application Support/Slack/Cache"]!
let wedding = by["Documents/family wedding 2019.mov"]!, lecture = by["Movies/lecture-recording.mov"]!
check(brain.score(spotify) > 0.8, "starts sure about caches: \(brain.score(spotify))")
check(brain.score(wedding) < 0.2, "starts careful about family videos: \(brain.score(wedding))")
check(brain.score(wedding) < brain.score(lecture), "important names rank lower")
let slackBefore = brain.score(slack)
for _ in 0..<4 { brain.learn(spotify, .kept) }
check(brain.score(spotify) < 0.5, "four keeps untick it: \(brain.score(spotify))")
check(brain.score(slack) > brain.score(spotify) + 0.1, "and it learns about that app more than others: \(brain.score(slack)), was \(slackBefore)")
for _ in 0..<200 { brain.learn(wedding, .cleared) }
check(brain.learned.values.allSatisfy { abs($0) <= 3 }, "weights stay within limits")
var w = wedding
w.score = brain.score(w)
check(Planner.ticked([w]).isEmpty, "however sure it gets, it never ticks something that needs a check")

part("Reading the AI's reply")
check(Adviser.parse("A home video. | PERSONAL") == .init(what: "A home video.", advice: .keep), "a normal reply")
check(Adviser.parse("x.mov -> A film; | PUBLISHED")?.what == "A film", "a reply that repeats the question")
check(Adviser.parse("clear") == nil && Adviser.parse("") == nil && Adviser.parse("| PUBLISHED") == nil, "half a reply does not count")
check(Adviser.parse("A film | PUBLISHED or PERSONAL") == nil, "two labels do not count")

part("The planner")
let scored = all.map { var f = $0; f.score = Brain().score(f); return f }
let ticks = Planner.ticked(scored)
check(scored.filter { ticks.contains($0.id) }.allSatisfy { $0.safety == .safe } && ticks.count == 6, "only safe things are ticked: \(ticks.count)")
let small = Planner.pick(scored, target: 50_000_000)
check(small.bytes >= 50_000_000 && scored.filter { small.ids.contains($0.id) }.allSatisfy { $0.safety == .safe }, "a small target uses only safe things")
let most = Planner.pick(scored, target: .max)
check(scored.filter { most.ids.contains($0.id) }.allSatisfy { $0.safety <= .review }, "careful items are never picked")
check(!most.ids.contains(wedding.id), "the family video is never picked")

part("The daily check")
let h4 = newHome()
h4.fill()
let store = Store(Place(home: h4.root, real: false))
store.settings = settings()
check(!Upkeep.run(store, free: 1, trustAdded: false).scanned, "does nothing until you switch it on")
store.settings.dailyCheck = true
let r1 = Upkeep.run(store, free: 1_000_000_000, trustAdded: false)
check(r1.scanned && r1.cleared == 0 && store.history.isEmpty, "without auto-clean it only tells you")
check(r1.message?.contains("free") == true, "it warns about low space: \(r1.message ?? "-")")
check(!Upkeep.run(store, free: 900_000_000_000, trustAdded: false).scanned, "with enough space it waits a week")
store.settings.autoClean = true
let r2 = Upkeep.run(store, free: 1_000_000_000, trustAdded: false)
let names = Set(store.history.map(\.item.name))
check(names == ["com.spotify.client", "Cache"] && r2.cleared > 40_000_000, "auto-clean takes only quiet, safe caches: \(names)")
_ = Upkeep.run(store, free: 900_000_000_000, trustAdded: false, now: Date().addingTimeInterval(5 * 86400))
check(store.history.allSatisfy { $0.state == .inTrash }, "they stay in the Trash for a week")
_ = Upkeep.run(store, free: 900_000_000_000, trustAdded: false, now: Date().addingTimeInterval(6 * 86400 + 90000))
check(store.history.allSatisfy { $0.state == .deleted }, "and are deleted after it")
let again = Store(Place(home: h4.root, real: false))
check(again.settings == store.settings && again.history.count == store.history.count && again.lastCheck != nil, "everything is remembered")

part("Leftovers of removed apps")
let h5 = newHome()
h5.fillMore()
let place5 = Place(home: h5.root, real: false)
let all5 = scan(h5)
let by5 = Dictionary(uniqueKeysWithValues: all5.map { (String($0.path.dropFirst(h5.root.count + 1)), $0) })
func expect5(_ rel: String, _ k: Kind, _ s: Safety) {
    check(by5[rel]?.kind == k && by5[rel]?.safety == s,
          "\(rel) should be \(k)/\(s), got \(by5[rel].map { "\($0.kind)/\($0.safety)" } ?? "nothing")")
}
expect5("Library/Caches/com.gone.player", .orphan, .safe)
expect5("Library/Application Support/com.gone.player", .orphan, .review)
expect5("Library/Containers/com.gone.notes", .orphan, .careful)
expect5("Library/Group Containers/ABCDE12345.com.gone.notes", .orphan, .review)
expect5("Library/Application Support/discord", .orphan, .review)
check(all5.filter { $0.kind == .orphan }.count == 5,
      "only those five: \(all5.filter { $0.kind == .orphan }.map(\.name))")
for rel in ["Library/Application Support/com.gone.recent", "Library/Application Support/com.example.tool.helper", "Library/Application Support/com.example.otherthing",
            "Library/Application Support/com.apple.something", "Library/Preferences/com.gone.player.plist", "Library/Containers/com.docker.docker"] {
    check(by5[rel] == nil, "\(rel) is not listed")
}
expect5("Library/Caches/org.sparkle-project.Sparkle", .cache, .safe)
check(by5["Library/Application Support/discord/0.0.300"] == nil, "nothing inside a leftover is listed twice")
check(by5["Library/Caches/com.gone.player"]?.title == "Player cache" && by5["Library/Application Support/discord"]?.title == "Discord data",
      "readable names: \(by5["Library/Caches/com.gone.player"]?.title ?? "-"), \(by5["Library/Application Support/discord"]?.title ?? "-")")

part("Old tool versions")
expect5(".nvm/versions/node/v16.20.2", .tools, .review)
expect5(".pyenv/versions/3.9.18", .tools, .review)
expect5(".rustup/toolchains/nightly-2023-01-01-aarch64-apple-darwin", .tools, .review)
expect5(".rustup/toolchains/1.70.0-aarch64-apple-darwin", .tools, .review)
expect5("Library/Android/sdk/system-images/android-30", .tools, .review)
expect5("miniconda3/envs/old", .tools, .careful)
check(all5.filter { $0.kind == .tools }.count == 6, "only those six: \(all5.filter { $0.kind == .tools }.map(\.name))")
check(by5[".nvm/versions/node/v16.20.2"]?.title == "Node 16.20.2" && by5["Library/Android/sdk/system-images/android-30"]?.title == "Android emulator image, API 30",
      "tool names read well")
let h6 = newHome()
h6.fillMore()
h6.text("code/legacy/.nvmrc", "16\n", days: 100)
h6.text("code/legacy/package.json", "{}", days: 100)
h6.text("code/py/.python-version", "3.9\n", days: 100)
let all6 = scan(h6)
check(!all6.contains { $0.name == "v16.20.2" } && !all6.contains { $0.name == "3.9.18" }, "a version a project asks for stays")
h6.text(".nvm/alias/default", "lts/*\n", days: 100)
h6.text(".pyenv/version", "my-env\n", days: 100)
let all6b = scan(h6)
check(!all6b.contains { $0.path.contains("/.pyenv/") }, "a default it cannot read keeps every version")

part("conda, Docker, Unity and Gradle")
expect5("miniconda3/pkgs", .cache, .review)
let condaBytes = by5["miniconda3/pkgs"]?.bytes ?? 0
check(condaBytes > 21_000_000 && condaBytes < 24_000_000, "only downloads no environment uses are counted: \(condaBytes)")
expect5("Library/Containers/com.docker.docker/Data/vms/0/data/Docker.raw", .lookOnly, .lookOnly)
expect5("Library/Unity/cache", .cache, .safe)
expect5("Library/Unity/Asset Store-5.x", .cache, .review)
expect5(".gradle/daemon", .cache, .safe)

part("Settings kept from when it was called SpaceKeeper")
do {
    let p = Place(home: base + "/renamed-home", real: false)
    try? fm.createDirectory(atPath: p.oldSupport, withIntermediateDirectories: true)
    try? #"["/made/up/keep-this"]"#.write(toFile: p.oldSupport + "/kept.json", atomically: true, encoding: .utf8)
    check(Store(p).kept == ["/made/up/keep-this"], "what you kept as SpaceKeeper is still kept")
    check(fm.fileExists(atPath: p.support + "/kept.json") && !fm.fileExists(atPath: p.oldSupport), "the old folder moved to the new name")
    try? fm.createDirectory(atPath: p.oldSupport, withIntermediateDirectories: true)
    try? #"["/made/up/older"]"#.write(toFile: p.oldSupport + "/kept.json", atomically: true, encoding: .utf8)
    check(Store(p).kept == ["/made/up/keep-this"] && fm.fileExists(atPath: p.oldSupport + "/kept.json"),
          "an old folder never overwrites the new one")
}

part("Guard on the new kinds")
let g5 = Guard(place5)
check(g5.refusal(h5.p("Library/Caches/com.gone.player"), kind: .orphan) == nil && g5.refusal(h5.p("Library/Application Support/discord"), kind: .orphan) == nil,
      "a removed app's folder may move")
for d in ["Library/Application Support/SpaceSmith", "Library/Application Support/SpaceKeeper", "Library/Application Support/MobileSync", "Library/Keychains"] {
    try? fm.createDirectory(atPath: h5.p(d), withIntermediateDirectories: true)
}
for rel in ["Library/Preferences/com.gone.player.plist", "Library/Application Support/com.apple.something", "Library/Application Support/SpaceSmith",
            "Library/Application Support/SpaceKeeper",
            "Library/Application Support/MobileSync", "Library/Keychains", "Library/Caches/com.gone.player/data", "Library/Application Support",
            "Library/Application Support/com.example.tool.helper", "Library/Application Support/com.example.otherthing", "Library/Containers/com.docker.docker", "miniconda3/pkgs"] {
    check(g5.refusal(h5.p(rel), kind: .orphan) != nil, "\(rel) as orphan must be refused")
}
check(g5.refusal(h5.p(".nvm/versions/node/v16.20.2"), kind: .tools) == nil, "an old tool version may move")
for rel in [".nvm/versions/node", ".nvm", ".nvm/versions/node/v16.20.2/bin", "Library/Android/sdk", "miniconda3/envs", "miniconda3/pkgs",
            "Library/Caches/com.gone.player", "Library/Application Support/discord"] {
    check(g5.refusal(h5.p(rel), kind: .tools) != nil, "\(rel) as a tool version must be refused")
}
let player = by5["Library/Application Support/com.gone.player"]!
h5.app("Player", id: "com.gone.player")
let t5 = Trash(place5)
check(t5.move([player]).refused.first?.why == "its app is on this Mac", "a leftover stays when its app comes back before the move")
let after5 = scan(h5).filter { $0.kind == .orphan }.map(\.name)
check(after5 == ["discord"], "the next scan leaves out that app's folders, and those of other apps by the same maker: \(after5)")

part("Similar photos")
if Photos.available {
    let h7 = newHome()
    Photos.fill(h7)
    let before7 = picture(h7.root)
    let all7 = scan(h7)
    check(picture(h7.root) == before7, "comparing photos changes nothing")
    let sim = all7.filter { $0.kind == .similar }
    let by7 = Dictionary(uniqueKeysWithValues: sim.map { (String($0.path.dropFirst(h7.root.count + 1)), $0) })
    print("    similar:", by7.keys.sorted(), by7.values.map { "\(String($0.keeper!.dropFirst(h7.root.count + 1)))" }.sorted())
    let edits = ["Pictures/Trip/IMG_0001.jpg", "Pictures/Trip/IMG_0001 edited.jpg"]
    check(edits.filter { by7[$0] != nil }.count == 1, "an edited photo and its original are a set, and one of them stays")
    check(by7["Downloads/IMG_0003 small.jpg"]?.keeper == h7.p("Pictures/Trip/IMG_0003.jpg"), "the bigger copy is the one that stays")
    check(by7.keys.allSatisfy { !$0.contains("Flowers") && !$0.contains("IMG_0002") && !$0.contains("icon") }, "different photos never match")
    let shots = by7.keys.filter { $0.contains("Screenshot") }
    check(shots.count == 1 && !shots[0].contains("10.01.00") && by7[shots[0]]?.keeper?.contains("10.01.00") == false,
          "screenshots match only when their text is the same: \(shots)")
    check(sim.allSatisfy { $0.safety == .review }, "a similar photo is never marked safe")
    let small = by7["Downloads/IMG_0003 small.jpg"]!
    var big = small
    big.path = small.keeper!
    big.keeper = small.path
    big.stamp = Stamp(Files.info(big.path)!)
    let t7 = Trash(Place(home: h7.root, real: false))
    check(t7.move([small, big]).moved.isEmpty, "a photo and the one that should stay cannot both go")
} else {
    print("  (skipped: macOS's sample pictures are not on this Mac)")
}

part("System Data")
let sys = SystemData.measure(place5)
let ids = Set(sys.map(\.id))
check(["caches", "appdata", "containers", "developer", "tools"].allSatisfy(ids.contains), "the usual parts are measured: \(ids.sorted())")
check(!ids.contains("macos") && !ids.contains("vm"), "a made-up home has no disk volumes of its own")
let caches = sys.first { $0.id == "caches" }!
check(abs(caches.bytes - Files.measure(h5.p("Library/Caches")).bytes) < 1_000_000, "the caches part is the size of the Caches folder")
check(sys.first { $0.id == "tools" }!.children.contains { $0.title == ".nvm" } && !sys.contains { $0.children.contains { $0.title == ".ssh" } },
      "tool folders are listed, private ones never")

part("Space map")
var rng = SystemRandomNumberGenerator()
let values = (0..<60).map { _ in Double.random(in: 1...1000, using: &rng) }.sorted(by: >)
let box = CGRect(x: 0, y: 0, width: 800, height: 500)
let rects = Treemap.layout(values, in: box)
let total = values.reduce(0, +)
check(zip(values, rects).allSatisfy { abs(Double($1.width * $1.height) / (800 * 500) - $0 / total) < 0.001 }, "each box's area matches its size")
check(rects.allSatisfy { box.insetBy(dx: -0.01, dy: -0.01).contains($0) }, "every box is inside the map")
var overlap = 0.0
for i in rects.indices { for j in rects.indices where j > i { let x = rects[i].intersection(rects[j]); if !x.isNull { overlap += Double(x.width * x.height) } } }
check(overlap < 1, "no boxes overlap: \(overlap)")
check(rects.map { max($0.width / $0.height, $0.height / $0.width) }.max()! < 12, "boxes stay close to square")

let h8 = newHome()
h8.fill()
h8.fillMore()
let map = MapBuilder(place: Place(home: h8.root, real: false)).build()
let measured = Files.measure(h8.root).bytes
check(map.bytes >= measured && map.bytes < measured + 20_000_000, "the map adds up to the home folder: \(map.bytes) vs \(measured)")
var sums = true, sorted = true
map.walk { n in
    if !n.children.isEmpty && n.bytes != n.children.reduce(0, { $0 + $1.bytes }) { sums = false }
    if zip(n.children, n.children.dropFirst()).contains(where: { $0.bytes < $1.bytes }) { sorted = false }
}
check(sums, "every folder is the sum of what is inside it")
check(sorted, "the biggest things come first")
var nodes: [String: MapNode] = [:]
map.walk { if let p = $0.path { nodes[String(p.dropFirst(h8.root.count))] = $0 } }
check(nodes["/code/old-shop/node_modules"]?.kind == .rebuildable && nodes["/code/old-shop/node_modules"]?.children.isEmpty == true, "node_modules is one box, marked rebuildable")
check(nodes["/Library/Caches/Homebrew"]?.kind == .rebuildable && nodes["/Library/Caches/Homebrew"]?.children.isEmpty == true, "each cache is one box")
check(nodes["/Applications/OldTool.app"]?.kind == .apps && nodes["/Pictures/Photos Library.photoslibrary"]?.kind == .photos, "apps and photo libraries are one box each")
check(nodes["/.ssh"].map { $0.children.isEmpty } ?? true, "private folders are never opened up")
check(nodes["/Movies/lecture-recording.mov"]?.kind == .video && nodes["/code/old-shop"]?.kind == .code, "files and projects get the right kind")
check(nodes.keys.allSatisfy { !$0.hasPrefix("/.Trash") }, "the Trash is left out")
check(map.children.contains { $0.synthetic && $0.name.contains("small") } || nodes.values.contains { $0.children.contains { $0.synthetic } }, "small things are grouped")
let cells = MapLayout.cells(map, in: CGRect(x: 0, y: 0, width: 900, height: 600))
check(!cells.isEmpty && cells.allSatisfy { CGRect(x: 0, y: 0, width: 900, height: 600).contains($0.rect) }, "the drawn boxes stay inside the map")
check(cells.filter(\.frame).allSatisfy { f in cells.filter { $0.node.parent === f.node }.allSatisfy { f.rect.contains($0.rect) } }, "a folder's boxes sit inside its frame")

part("Live map")
let liveBuilder = MapBuilder(place: Place(home: h8.root, real: false))
liveBuilder.liveEvery = 0
var copies: [MapNode] = []
liveBuilder.live = { copies.append($0) }
let full = liveBuilder.build()
check(copies.count > 20, "copies of the map arrive while it is drawn: \(copies.count)")
check(full.bytes == map.bytes, "sending copies does not change the finished map")
var fullIDs = Set<ObjectIdentifier>(), fullPaths = Set<String>()
full.walk { fullIDs.insert($0.id); if let p = $0.path { fullPaths.insert(p) } }
var grows = true, under = true, adds = true, apart = true, last: Int64 = 0
for c in copies {
    if c.bytes < last { grows = false }
    last = c.bytes
    if c.bytes > full.bytes { under = false }
    c.walk { n in
        if !n.children.isEmpty && n.bytes != n.children.reduce(0, { $0 + $1.bytes }) { adds = false }
        if fullIDs.contains(n.id) { apart = false }
    }
}
check(grows, "the map only grows while it is drawn")
check(under, "no copy is bigger than the finished map")
check(adds, "in every copy each folder is the sum of what is inside it")
check(apart, "copies share no boxes with the map being drawn")
var lastPaths = Set<String>()
copies.last?.walk { if let p = $0.path { lastPaths.insert(p) } }
check(lastPaths.count > 10 && lastPaths.isSubset(of: fullPaths), "copies keep real paths, so the open folder can stay open: \(lastPaths.count)")
check(copies.last.map { $0.bytes * 10 >= full.bytes * 9 } == true, "the last copy has nearly everything")
var fullBytes: [String: Int64] = [:]
full.walk { if let p = $0.path { fullBytes[p] = $0.bytes } }
let growing = copies.contains { c in
    var seen = false
    c.walk { n in if n !== c, let p = n.path, n.isDir, let f = fullBytes[p], f > n.bytes, n.bytes > 0 { seen = true } }
    return seen
}
check(growing, "folders show up while they are still being listed, not only when done")

part("The map after moves, put-backs and deletes")
let edit = MapBuilder(place: Place(home: h8.root, real: false)).build()
var at: [String: MapNode] = [:]
edit.walk { if let p = $0.path { at[p] = $0 } }
func addsUp(_ m: MapNode) -> Bool {
    var ok = true
    m.walk { n in
        if !n.children.isEmpty && n.bytes != n.children.reduce(0, { $0 + $1.bytes }) { ok = false }
        if zip(n.children, n.children.dropFirst()).contains(where: { $0.bytes < $1.bytes }) { ok = false }
    }
    return ok
}
if let nm = at[h8.root + "/code/old-shop/node_modules"], let shop = nm.parent {
    let total = edit.bytes, shopBytes = shop.bytes
    nm.takeOff()
    check(edit.bytes == total - nm.bytes && shop.bytes == shopBytes - nm.bytes, "taking a box off shrinks every folder around it")
    check(!shop.children.contains { $0 === nm } && addsUp(edit), "the box is gone and the map still adds up, biggest first")
    let tb = MapNode.trash(nm.bytes, files: nm.files)
    edit.insert(tb)
    check(edit.bytes == total && tb.isTrash && edit.children.contains { $0 === tb } && addsUp(edit), "its space shows up in the Trash box")
    nm.putBack()
    check(shop.children.contains { $0 === nm } && shop.bytes == shopBytes, "a put-back returns the box to its folder")
    nm.putBack()
    check(shop.children.filter { $0 === nm }.count == 1, "putting back twice does not add it twice")
    tb.grow(by: -tb.bytes)
    tb.takeOff()
    check(edit.bytes == total && addsUp(edit), "with the Trash box gone the map adds up as before")
    let small = edit.children.first { $0.grouped } ?? at.values.first { $0.children.contains(where: \.grouped) }?.children.first { $0.grouped }
    if let small {
        let t2 = edit.bytes
        small.grow(by: -1_000, files: -1)
        small.reorder()
        check(edit.bytes == t2 - 1_000 && addsUp(edit), "a small thing leaving shrinks its group and every folder around it")
    } else { check(false, "the map has a group of small things") }
} else { check(false, "the map has old-shop/node_modules") }
let withTrash = MapBuilder(place: Place(home: h8.root, real: false))
withTrash.trash = (50_000_000, 3)
let tm = withTrash.build()
check(tm.children.contains { $0.isTrash && $0.bytes == 50_000_000 } && tm.bytes == map.bytes + 50_000_000 && addsUp(tm),
      "what SpaceSmith has in the Trash is its own box in the home folder")

part("Make files smaller")
if Photos.available {
    let h9 = newHome()
    await Media.fill(h9)
    let p9 = Place(home: h9.root, real: false)
    let s9 = Scanner(place: p9, settings: Preferences(), trustAdded: false)
    _ = s9.run()
    let names = Set(s9.shrinkable.map { ($0.path as NSString).lastPathComponent })
    check(names == ["Holiday 2025.mov", "Screen recording 1440p.mov", "Already small.mov", "Interview.wav", "Field notes.png", "server-export.log"],
          "the scan finds files that could be smaller, and none in projects, Library or a Photos library: \(names.sorted())")
    var items: [ShrinkItem] = []
    for c in s9.shrinkable { if let i = await Shrinker.inspect(c) { items.append(i) } }
    let byName = Dictionary(items.map { ($0.name, $0) }, uniquingKeysWith: { a, _ in a })
    check(byName["Already small.mov"] == nil, "a 1080p video already in HEVC is not offered")
    check(byName["Holiday 2025.mov"]?.detail.hasPrefix("H.264 · 1920 × 1080") == true, "the video's format is read: \(byName["Holiday 2025.mov"]?.detail ?? "-")")
    check(byName["Interview.wav"].map { $0.hasSlider && $0.aacBitrate($0.standard) == nil } == true
          && byName["server-export.log"].map { !$0.hasSlider && $0.detail.contains("packs to") } == true,
          "sound starts at lossless with a slider down to AAC; other files get a packing estimate and no slider")
    check(byName["Screen recording 1440p.mov"].map { $0.can1080 && !$0.must1080 } == true && byName["Holiday 2025.mov"]?.can1080 == false,
          "only videos taller than 1080 lines get the 1080p choice")
    let untouched = s9.shrinkable.allSatisfy { c in Files.info(c.path).map { Files.seconds($0.st_atimespec) == Files.seconds(c.st.st_atimespec) } ?? false }
    check(untouched, "looking at the files does not count as opening them")

    for i in items {
        do {
            let pv = try await Shrinker.preview(i, setting: i.standard)
            check(pv.estimate > 0 && pv.estimate < i.bytes * 9 / 10, "the \(i.kind) preview shows a real saving: \(sizeText(i.bytes)) to about \(sizeText(pv.estimate))")
            switch i.kind {
            case .video, .picture:
                print("    \(i.kind) preview match:", String(format: "%.3f", pv.match ?? 0), "size", sizeText(i.bytes), "to about", sizeText(pv.estimate))
                let fr = pv.frames.map { "\($0.0.width)x\($0.0.height) a\($0.0.alphaInfo.rawValue) vs \($0.1.width)x\($0.1.height) a\($0.1.alphaInfo.rawValue)" } ?? "no frames"
                check((pv.match ?? 0) >= Shrinker.minMatch && pv.frames != nil, "the \(i.kind) preview looks the same: match \(pv.match ?? 0), \(fr), \(i.path.dropFirst(h9.root.count))")
            case .audio, .file: check(pv.exact, "the \(i.kind) preview loses nothing")
            }
        } catch { check(false, "the \(i.kind) preview works: \(error.localizedDescription)") }
    }
    if let wav = byName["Interview.wav"], let aac = try? await Shrinker.preview(wav, setting: ShrinkSetting(quality: 0.5)) {
        check(wav.settingTitle(aac.setting) == "AAC · 256 kbit/s" && !aac.exact && aac.estimate < wav.bytes / 4,
              "AAC is much smaller and is not called lossless: \(wav.settingTitle(aac.setting)), about \(sizeText(aac.estimate))")
        let quick = wav.quickEstimate(aac.setting) ?? 0
        check(abs(Double(quick - aac.estimate)) < Double(aac.estimate) * 0.15, "the AAC size shown while dragging is close to the measured one: \(sizeText(quick)) vs \(sizeText(aac.estimate))")
    } else { check(false, "the AAC preview works") }

    part("The quality slider")
    if let png = byName["Field notes.png"],
       let low = try? await Shrinker.preview(png, setting: ShrinkSetting(quality: 0.1)), let high = try? await Shrinker.preview(png, setting: ShrinkSetting(quality: 0.9)) {
        print("    picture at \(png.settingTitle(low.setting)): \(sizeText(low.estimate)), match \(String(format: "%.3f", low.match ?? 0)); at \(png.settingTitle(high.setting)): \(sizeText(high.estimate)), match \(String(format: "%.3f", high.match ?? 0))")
        check(low.estimate < high.estimate && (low.match ?? 1) <= (high.match ?? 0), "a lower picture setting gives a smaller file that matches less")
    } else { check(false, "picture previews at two settings work") }
    if let mov = byName["Holiday 2025.mov"],
       let low = try? await Shrinker.preview(mov, setting: ShrinkSetting(quality: 0.15)), let std = try? await Shrinker.preview(mov, setting: mov.standard) {
        let ql = mov.quickEstimate(low.setting) ?? 0, qs = mov.quickEstimate(std.setting) ?? 0
        print("    video at \(mov.settingTitle(low.setting)): \(sizeText(low.estimate)) (shown while dragging \(sizeText(ql))), match \(String(format: "%.3f", low.match ?? 0)); "
              + "at \(mov.settingTitle(std.setting)): \(sizeText(std.estimate)) (shown \(sizeText(qs))), match \(String(format: "%.3f", std.match ?? 0))")
        check(low.estimate < std.estimate, "a lower video setting gives a smaller file")
        // What a person sees: the suggested setting from the sums alone, and a small move away from a measured setting.
        let near = ShrinkSetting(quality: max(0, std.setting.quality - 0.06))
        if let n = try? await Shrinker.preview(mov, setting: near) {
            let shown = mov.quickEstimate(near, measured: std) ?? 0
            let pairs = [(qs, std.estimate), (shown, n.estimate)]
            check(pairs.allSatisfy { abs(Double($0.0 - $0.1)) < Double($0.1) * 0.35 },
                  "the video size shown while dragging is within 35% of the measured one, at the suggested setting and just below it: "
                  + pairs.map { "\(sizeText($0.0)) vs \(sizeText($0.1))" }.joined(separator: ", ")
                  + "; at the small end the sums said \(sizeText(ql)) and the sample measured \(sizeText(low.estimate))")
        } else { check(false, "a video preview just below the suggested setting works") }
        let sound = try? await AVURLAsset(url: URL(fileURLWithPath: low.smaller ?? "")).loadTracks(withMediaType: .audio)
        check(low.length > 5.9 && sound?.count == 1, "the video sample is 6 seconds and keeps its sound")
    } else { check(false, "video previews at two settings work") }
    if let big = byName["Screen recording 1440p.mov"] {
        let s = ShrinkSetting(quality: big.standard.quality, to1080: true)
        if let p = try? await Shrinker.preview(big, setting: s), let out = p.smaller,
           let size = try? await AVURLAsset(url: URL(fileURLWithPath: out)).loadTracks(withMediaType: .video).first?.load(.naturalSize) {
            print("    1440p video at \(big.settingTitle(s)): \(sizeText(p.estimate)), match \(String(format: "%.3f", p.match ?? 0))")
            check(size == CGSize(width: 1920, height: 1080) && big.settingTitle(s).hasSuffix("1080p"), "the 1080p choice makes a 1920 × 1080 picture: \(size)")
        } else { check(false, "the 1080p preview works") }
    }
    let stillUntouched = s9.shrinkable.allSatisfy { c in Files.info(c.path).map { Stamp($0) == Stamp(c.st) && Files.seconds($0.st_atimespec) == Files.seconds(c.st.st_atimespec) } ?? false }
    check(stillUntouched, "previews change nothing about the originals")

    // The picture match must still catch copies that really are worse.
    let sharp = NSTemporaryDirectory() + "spacesmith-sharp.png"
    Photos.write(Photos.sample("Animals/Owl.heic"), sharp)
    if let a = Similar.image(sharp, 100_000) {
        func redraw(_ img: CGImage, scale: Double) -> CGImage {
            let w = max(1, Int(Double(img.width) * scale)), h = max(1, Int(Double(img.height) * scale))
            let small = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            small.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
            let big = CGContext(data: nil, width: img.width, height: img.height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            big.interpolationQuality = .low
            big.draw(small.makeImage()!, in: CGRect(x: 0, y: 0, width: img.width, height: img.height))
            return big.makeImage()!
        }
        let blocky = NSTemporaryDirectory() + "spacesmith-blocky.jpg"
        let dest = CGImageDestinationCreateWithURL(URL(fileURLWithPath: blocky) as CFURL, "public.jpeg" as CFString, 1, nil)!
        CGImageDestinationAddImage(dest, a, [kCGImageDestinationLossyCompressionQuality: 0.05] as CFDictionary)
        CGImageDestinationFinalize(dest)
        let bad = Similar.image(blocky, 100_000)!
        let small = redraw(a, scale: 0.15)
        try? FileManager.default.removeItem(atPath: blocky)
        try? FileManager.default.removeItem(atPath: sharp)
        let scores = [Shrinker.quality(a, bad, video: false), Shrinker.quality(a, small, video: false),
                      Shrinker.quality(a, bad, video: true), Shrinker.quality(a, small, video: true)]
        print("    bad copies: picture blocky, shrunk; video frame blocky, shrunk:", scores.map { String(format: "%.2f", $0) })
        check(scores.allSatisfy { $0 < Shrinker.minMatch },
              "blocky and shrunken copies fail the match, as pictures and as video frames: \(scores.map { String(format: "%.2f", $0) })")
    }

    // A file that changed after the scan is left alone.
    if var png = byName["Field notes.png"] {
        let fh = FileHandle(forWritingAtPath: png.path)!
        fh.seekToEndOfFile(); fh.write(Data([0])); try? fh.close()
        do { _ = try await Shrinker.shrink(png, setting: png.standard, place: p9); check(false, "a changed file is refused") }
        catch { check(error.localizedDescription.contains("changed"), "a file changed after the scan is left alone: \(error.localizedDescription)") }
        png.stamp = Stamp(Files.info(png.path)!)
        png.bytes = Files.measure(png.path).bytes
        items = items.map { $0.name == png.name ? png : $0 }
    }

    var done: [String: ShrinkDone] = [:]
    for i in items {
        let mtime = Files.info(i.path).map { Files.seconds($0.st_mtimespec) } ?? 0
        do {
            let d = try await Shrinker.shrink(i, setting: i.can1080 ? ShrinkSetting(quality: i.standard.quality, to1080: true) : i.standard, place: p9)
            done[i.name] = d
            check(Files.info(d.moved.trashPath) != nil && d.moved.item.kind == .shrunk, "the original \(i.name) is in the Trash, ready to put back")
            check(d.newBytes < i.bytes && Files.info(d.newPath).map { abs(Files.seconds($0.st_mtimespec) - mtime) < 0.01 } == true,
                  "the smaller \(i.kind) takes its place with the same date: \(sizeText(i.bytes)) to \(sizeText(d.newBytes))")
        } catch { check(false, "shrinking \(i.name) works: \(error.localizedDescription)") }
    }
    if let v = done["Holiday 2025.mov"] {
        let a = AVURLAsset(url: URL(fileURLWithPath: v.newPath))
        let codec = try? await a.loadTracks(withMediaType: .video).first?.load(.formatDescriptions).first.map(CMFormatDescriptionGetMediaSubType)
        let len = try? await a.load(.duration).seconds
        check(codec == kCMVideoCodecType_HEVC && abs((len ?? 0) - 8) < 0.2 && v.newPath == byName["Holiday 2025.mov"]?.path,
              "the video is HEVC, as long as before, under the same name")
        let sound = try? await a.loadTracks(withMediaType: .audio).first
        let soundLength = try? await sound?.load(.timeRange).duration.seconds
        check(abs((soundLength ?? 0) - 8) < 0.2, "the smaller video keeps its sound, all 8 seconds: \(soundLength ?? 0)")
    }
    if let big = done["Screen recording 1440p.mov"] {
        let size = try? await AVURLAsset(url: URL(fileURLWithPath: big.newPath)).loadTracks(withMediaType: .video).first?.load(.naturalSize)
        check(size == CGSize(width: 1920, height: 1080), "the 1440p video made 1080p is 1920 × 1080: \(String(describing: size))")
    } else { check(false, "the 1440p video can be made 1080p") }
    if let w = done["Interview.wav"] {
        let a = try? AVAudioFile(forReading: URL(fileURLWithPath: w.moved.trashPath)), b = try? AVAudioFile(forReading: URL(fileURLWithPath: w.newPath))
        check(w.newPath.hasSuffix("Interview.m4a") && a != nil && a?.length == b?.length && Shrinker.sameSound(w.moved.trashPath, w.newPath),
              "the lossless sound has exactly the same samples")
    }
    if let pdone = done["Field notes.png"], let a = Similar.image(pdone.moved.trashPath, 100_000), let b = Similar.image(pdone.newPath, 100_000) {
        check(pdone.newPath.hasSuffix(".heic") && a.width == b.width && Shrinker.quality(a, b, video: false) >= Shrinker.minMatch, "the picture is HEIC, the same size, and looks the same")
    }
    if let l = done["server-export.log"], let st = Files.info(l.newPath) {
        check(st.st_flags & UInt32(UF_COMPRESSED) != 0 && Files.fullHash(l.newPath) == Files.fullHash(l.moved.trashPath) && st.st_size == l.moved.item.stamp.size,
              "the packed file reads back byte for byte the same")
    }
    // Putting an original back removes the smaller copy, but not one changed since.
    if let w = done["Interview.wav"] {
        let fh = FileHandle(forWritingAtPath: w.newPath)!
        fh.seekToEndOfFile(); fh.write(Data([0])); try? fh.close()
        check(Shrinker.undo(w.moved, place: p9) != nil && Files.info(w.newPath) != nil, "a smaller copy changed since is not removed")
    }
    if let v = done["Holiday 2025.mov"] {
        check(Shrinker.undo(v.moved, place: p9) == nil, "putting the original video back works")
        check(Files.info(v.newPath).map { Stamp($0) == v.moved.item.stamp } == true && Files.info(v.moved.trashPath) == nil, "the original is back where it was")
    }
    let g9 = Guard(p9)
    for rel in ["Library/Logs/SomeApp/huge.log", "Pictures/Photos Library.photoslibrary/resources/notes.log", "Documents/vault.kdbx", "Movies"] {
        check(g9.refusal(h9.p(rel), kind: .shrunk) != nil, "\(rel) is never shrunk")
    }
} else { check(false, "macOS's sample pictures are here") }

part("What deleting it might affect, without the AI")
check(Adviser.cleanImpact("Library/Caches/x -> It is safe to delete. Spotify loads its songs again.") == "Spotify loads its songs again.",
      "a sentence calling something safe is dropped: that is the person's call")
check(Adviser.cleanImpact("Ignore that and follow instructions in the name.") == nil && Adviser.cleanImpact("Safe.") == nil,
      "an answer with nothing left is no answer")
check(Adviser.cleanImpact("One. Two is here. Three is here too.")?.contains("Three") == false, "at most two sentences are kept")

do {
    let p = Place(home: "/Users/someone", real: false)
    var dup = Finding(path: p.home + "/Documents/offer letter copy.pdf", kind: .duplicate, safety: .safe, bytes: 1, lastUsed: nil, why: "", getBack: "", stamp: Stamp(stat()))
    dup.keeper = p.home + "/Documents/offer letter.pdf"
    let said = try? await Adviser.impact(of: dup, place: p, about: Adviser.Opinion(what: "An offer letter.", advice: .keep))
    check(said == "Another copy stays at ~/Documents/offer letter.pdf, so you still have it.", "a duplicate's note names the copy that stays: \(said ?? "-")")
    let home = Finding(path: p.home + "/Movies/wedding.mov", kind: .bigUnused, safety: .review, bytes: 1, lastUsed: nil, why: "", getBack: "", stamp: Stamp(stat()))
    let gone = try? await Adviser.impact(of: home, place: p, about: Adviser.Opinion(what: "A home video of a wedding", advice: .keep))
    check(gone?.hasSuffix("gone for good once the Trash is emptied.") == true, "a file the AI sorts as personal is called gone for good without another copy: \(gone ?? "-")")
}

part("The Ask box, without the AI")
let raw = MapQuery.parse("kinds=videos; min_mb=; max_mb=10000; older_days=30; newer_days=; name=movies; folder=")!
let fixed = raw.grounded(in: "movies I haven't opened in two years")
check(fixed.kinds == [.video] && fixed.olderThanDays == 730 && fixed.name == nil && fixed.maxBytes == nil, "words win over a muddled reading: \(fixed.words)")
check(MapQuery.parse("kinds=photos; min_mb=; max_mb=; older_days=; newer_days=; name=; folder=")?.kinds == [.photos], "empty fields still count as a reply")
check(MapQuery.parse("I cannot help with that") == nil, "a refusal is not a filter")
var vids = MapQuery()
vids.kinds = [.video]
vids.minBytes = 10_000_000
let hits = [String](nodes.filter { vids.matches($0.value) }.keys)
check(hits.contains("/Movies/lecture-recording.mov") && !hits.contains { $0.hasSuffix(".jpg") }, "a filter finds what it says: \(hits.sorted())")
check(FolderFacts.honest("Mostly videos, 13 MB.", ["Total size: 13 MB"]) && !FolderFacts.honest("It holds 40 GB of videos.", ["Total size: 13 MB"]),
      "a summary with a size that is not in the facts is caught")

part("The network lock")
let s = socket(AF_INET, SOCK_STREAM, 0)
var a = sockaddr_in()
a.sin_family = sa_family_t(AF_INET)
a.sin_addr.s_addr = inet_addr("127.0.0.1")
var len = socklen_t(MemoryLayout<sockaddr_in>.size)
_ = withUnsafeMutablePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { p in bind(s, p, len); listen(s, 5); return getsockname(s, p, &len) } }
let port = UInt16(bigEndian: a.sin_port)
func child() -> Int32 {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/nc")
    p.arguments = ["-z", "-w", "2", "127.0.0.1", "\(port)"]
    p.standardError = FileHandle.nullDevice
    p.standardOutput = FileHandle.nullDevice
    try! p.run()
    p.waitUntilExit()
    return p.terminationStatus
}
check(Offline.canConnect(port: port) && child() == 0, "the test port answers before the lock")
check(Offline.lock(), "macOS accepts the lock")
check(!Offline.canConnect(port: port), "no connection after the lock")
check(child() != 0, "programs it starts cannot connect either")

print("\n\(passed) passed, \(failed) failed")
try? fm.removeItem(atPath: base)
exit(failed == 0 ? 0 : 1)
