import Foundation

/// Finds files with exactly the same contents, in three steps from cheap to certain:
/// same size, same first and last 64 KB, same SHA-256 of every byte.
struct Duplicates {
    let scanner: Scanner

    func find() {
        let bySize = Dictionary(grouping: scanner.candidates) { $0.st.st_size }
        for (size, sameSize) in bySize where sameSize.count > 1 {
            // Two names for one file (hard links) take no extra space.
            var seen = Set<UInt64>()
            let files = sameSize.sorted { $0.path < $1.path }.filter { seen.insert($0.st.st_ino).inserted }
            guard files.count > 1 else { continue }
            let quick = Dictionary(grouping: files) { Files.quickHash($0.path, size: size) ?? "" }
            for (q, maybe) in quick where !q.isEmpty && maybe.count > 1 {
                let full = Dictionary(grouping: maybe) { f -> String in
                    if scanner.stop() { return "" }
                    scanner.tick()
                    return Files.fullHash(f.path, stop: scanner.stop) ?? ""
                }
                for (h, same) in full where !h.isEmpty && same.count > 1 { add(same) }
            }
            if scanner.stop() { return }
        }
    }

    private func add(_ same: [Scanner.Candidate]) {
        let ranked = same.sorted {
            let a = Self.worth($0.path, home: scanner.place.home), b = Self.worth($1.path, home: scanner.place.home)
            return a != b ? a > b : ($0.path.count, $0.path) < ($1.path.count, $1.path)
        }
        let keeper = ranked[0]
        let home = scanner.place.home
        for f in ranked.dropFirst() {
            // Copies made in Finder share their blocks until one is edited. Count only what would come back.
            let onDisk = Int64(f.st.st_blocks) * 512
            let bytes = Files.sharing(f.path).map { min($0.own, onDisk) } ?? onDisk
            guard bytes >= Int64(scanner.settings.duplicateMinMB) * 1_000_000 else { continue }
            let obvious = Rules.looksLikeCopy((f.path as NSString).lastPathComponent) || f.path.hasPrefix(home + "/Downloads/")
            scanner.forget(f.path)
            scanner.add(f.path, .duplicate, obvious ? .safe : .review, bytes: bytes, lastUsed: scanner.lastUsed(f.path, f.st),
                        why: "Exactly the same as \(scanner.place.short(keeper.path)), which stays.",
                        getBack: "Copy the one that stays.", keeper: keeper.path)
        }
    }

    /// Higher is a better copy to keep: filed away beats Downloads, a plain name beats "copy 2".
    static func worth(_ path: String, home: String) -> Int {
        let rel = path.dropFirst(home.count + 1)
        var n = 0
        if rel.hasPrefix("Downloads/") { n -= 4 }
        if rel.hasPrefix("Desktop/") { n -= 1 }
        if ["Documents/", "Pictures/", "Movies/", "Music/"].contains(where: rel.hasPrefix) { n += 2 }
        if Rules.looksLikeCopy((path as NSString).lastPathComponent) { n -= 3 }
        return n
    }
}
