import Foundation
import CoreServices
import CryptoKit

public struct Entry {
    public let name: String
    public let st: stat
    public var isDir: Bool { st.st_mode & S_IFMT == S_IFDIR }
    public var isFile: Bool { st.st_mode & S_IFMT == S_IFREG }
    /// An iCloud placeholder: the name is here, the contents are not.
    public var isPlaceholder: Bool { st.st_flags & UInt32(SF_DATALESS) != 0 }
    public var bytesOnDisk: Int64 { Int64(st.st_blocks) * 512 }
}

/// Files with more than one name that were already counted, so a second name adds nothing.
public final class Linked {
    public var inodes = Set<UInt64>()
    public init() {}
}

public enum Files {
    public static func info(_ path: String) -> stat? {
        var st = stat()
        return lstat(path, &st) == 0 ? st : nil
    }

    /// The things inside one folder, sorted by name. Links are never followed.
    public static func list(_ path: String) -> [Entry] {
        guard let d = opendir(path) else { return [] }
        defer { closedir(d) }
        let fd = dirfd(d)
        let offset = MemoryLayout<dirent>.offset(of: \dirent.d_name)!
        var out: [Entry] = []
        while let e = readdir(d) {
            let raw = UnsafeRawPointer(e).advanced(by: offset).assumingMemoryBound(to: CChar.self)
            if raw[0] == 46 && (raw[1] == 0 || (raw[1] == 46 && raw[2] == 0)) { continue }
            var st = stat()
            guard fstatat(fd, raw, &st, AT_SYMLINK_NOFOLLOW) == 0 else { continue }
            out.append(Entry(name: String(cString: raw), st: st))
        }
        return out.sorted { $0.name < $1.name }
    }

    /// False when the folder is there but macOS will not show what is in it.
    public static func mayLook(_ path: String) -> Bool {
        if let d = opendir(path) { closedir(d); return true }
        return errno == ENOENT
    }

    public struct Total {
        public var bytes: Int64 = 0
        public var newest: Double = 0
        public var files = 0
    }

    /// Size on disk of a folder and the newest change inside it. With `unsharedOnly`, files that also
    /// have a name somewhere else (hard links) are left out, because removing this folder frees nothing of them.
    public static func measure(_ path: String, unsharedOnly: Bool = false, linked shared: Linked? = nil, stop: () -> Bool = { false }) -> Total {
        var total = Total()
        var linked = shared?.inodes ?? Set<UInt64>()
        defer { shared?.inodes = linked }
        guard let top = info(path) else { return total }
        if top.st_mode & S_IFMT != S_IFDIR {
            total.bytes = Int64(top.st_blocks) * 512
            total.newest = seconds(top.st_mtimespec)
            total.files = 1
            return total
        }
        var todo = [path]
        while let dir = todo.popLast() {
            if stop() { break }
            for e in list(dir) {
                if e.isDir {
                    if e.st.st_dev == top.st_dev { todo.append(dir + "/" + e.name) }
                    continue
                }
                if e.st.st_nlink > 1 && (unsharedOnly || !linked.insert(e.st.st_ino).inserted) { continue }
                total.bytes += e.bytesOnDisk
                total.files += 1
                total.newest = max(total.newest, seconds(e.st.st_mtimespec))
            }
        }
        return total
    }

    /// A whole file read with plain reads, which keep its last-opened date as it was. Image libraries
    /// that open files themselves map them into memory, and that marks the file as opened.
    public static func quietData(_ path: String, max: Int64 = 80_000_000) -> Data? {
        let fd = open(path, O_RDONLY | O_NOFOLLOW)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var st = stat()
        guard fstat(fd, &st) == 0, st.st_mode & S_IFMT == S_IFREG, st.st_size <= max else { return nil }
        var data = Data(count: Int(st.st_size))
        let got = data.withUnsafeMutableBytes { b -> Int in
            var done = 0
            while done < b.count {
                let n = Darwin.read(fd, b.baseAddress! + done, b.count - done)
                if n <= 0 { break }
                done += n
            }
            return done
        }
        return got == data.count ? data : nil
    }

    public static func seconds(_ t: timespec) -> Double { Double(t.tv_sec) + Double(t.tv_nsec) / 1e9 }

    /// Sets when a file was last opened back to what it was, so that SpaceKeeper looking at it does not
    /// count as you using it. Its contents and change date are not touched.
    public static func restoreAccessTime(_ path: String, _ seconds: Double) {
        guard seconds > 0 else { return }
        let whole = seconds.rounded(.down)
        var times = [timespec(tv_sec: Int(whole), tv_nsec: Int((seconds - whole) * 1e9)), timespec(tv_sec: 0, tv_nsec: Int(UTIME_OMIT))]
        _ = utimensat(AT_FDCWD, path, &times, AT_SYMLINK_NOFOLLOW)
    }

    /// Gives a new copy the original's dates, and its tags and other details stored with the file.
    public static func copyDetails(from src: String, to dst: String, xattrs: Bool) {
        if xattrs {
            let skip: Set<String> = ["com.apple.ResourceFork", "com.apple.decmpfs", "com.apple.rootless", "com.apple.provenance"]
            let size = listxattr(src, nil, 0, XATTR_NOFOLLOW)
            if size > 0 {
                var names = [CChar](repeating: 0, count: size)
                _ = listxattr(src, &names, size, XATTR_NOFOLLOW)
                for raw in names.split(separator: 0) {
                    let name = String(decoding: raw.map { UInt8(bitPattern: $0) }, as: UTF8.self)
                    guard !skip.contains(name) else { continue }
                    let n = getxattr(src, name, nil, 0, 0, XATTR_NOFOLLOW)
                    guard n >= 0 else { continue }
                    var value = [UInt8](repeating: 0, count: n)
                    _ = getxattr(src, name, &value, n, 0, XATTR_NOFOLLOW)
                    _ = setxattr(dst, name, value, n, 0, XATTR_NOFOLLOW)
                }
            }
        }
        if let a = try? FileManager.default.attributesOfItem(atPath: src) {
            var keep: [FileAttributeKey: Any] = [:]
            keep[.creationDate] = a[.creationDate]
            keep[.modificationDate] = a[.modificationDate]
            try? FileManager.default.setAttributes(keep, ofItemAtPath: dst)
        }
    }

    /// The latest sign of use: opened, changed, created, or put in its folder.
    public static func lastUsed(_ path: String, _ st: stat, trustAdded: Bool) -> Date {
        var t = max(seconds(st.st_mtimespec), seconds(st.st_atimespec), seconds(st.st_birthtimespec))
        if let d = spotlightLastUsed(path) { t = max(t, d.timeIntervalSince1970) }
        if trustAdded, let d = added(path) { t = max(t, d.timeIntervalSince1970) }
        return Date(timeIntervalSince1970: t)
    }

    public static func spotlightLastUsed(_ path: String) -> Date? {
        guard let item = MDItemCreate(nil, path as CFString) else { return nil }
        return MDItemCopyAttribute(item, kMDItemLastUsedDate) as? Date
    }

    public static func added(_ path: String) -> Date? {
        try? URL(fileURLWithPath: path).resourceValues(forKeys: [.addedToDirectoryDateKey]).addedToDirectoryDate
    }

    public static func inCloud(_ path: String) -> Bool {
        (try? URL(fileURLWithPath: path).resourceValues(forKeys: [.isUbiquitousItemKey]).isUbiquitousItem) ?? false
    }

    /// APFS lets copies share the same blocks. Deleting such a copy frees almost nothing.
    /// `own` is what would really come back; files with the same `family` share their blocks.
    public static func sharing(_ path: String) -> (own: Int64, family: UInt64)? {
        var want = attrlist()
        want.bitmapcount = u_short(ATTR_BIT_MAP_COUNT)
        want.forkattr = attrgroup_t(0x00000008 | 0x00000100) // PRIVATESIZE | CLONEID
        // Reply: 4-byte length, then the two 8-byte values, packed.
        var reply = [UInt8](repeating: 0, count: 64)
        let options = UInt32(FSOPT_NOFOLLOW) | 0x00000020 // FSOPT_ATTR_CMN_EXTENDED
        guard getattrlist(path, &want, &reply, reply.count, options) == 0 else { return nil }
        return reply.withUnsafeBytes { b in
            guard b.loadUnaligned(fromByteOffset: 0, as: UInt32.self) >= 20 else { return nil }
            return (b.loadUnaligned(fromByteOffset: 4, as: Int64.self),
                    b.loadUnaligned(fromByteOffset: 12, as: UInt64.self))
        }
    }

    /// Fingerprint of the first and last 64 KB: a cheap way to rule out most non-matches.
    static func quickHash(_ path: String, size: Int64) -> String? {
        let fd = open(path, O_RDONLY | O_NOFOLLOW)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var h = SHA256()
        var buf = [UInt8](repeating: 0, count: 65536)
        for start in size > 131072 ? [0, size - 65536] : [0] {
            let n = pread(fd, &buf, buf.count, off_t(start))
            guard n >= 0 else { return nil }
            h.update(data: buf[0..<n])
        }
        return h.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// Fingerprint of every byte. Returns nil if the file changed while it was read.
    public static func fullHash(_ path: String, stop: () -> Bool = { false }) -> String? {
        let fd = open(path, O_RDONLY | O_NOFOLLOW)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        _ = fcntl(fd, F_NOCACHE, 1)
        var before = stat(), after = stat()
        guard fstat(fd, &before) == 0 else { return nil }
        var h = SHA256()
        var buf = [UInt8](repeating: 0, count: 1 << 20)
        var read: Int64 = 0
        while true {
            if stop() { return nil }
            let n = Darwin.read(fd, &buf, buf.count)
            if n < 0 { return nil }
            if n == 0 { break }
            read += Int64(n)
            buf.withUnsafeBytes { h.update(bufferPointer: UnsafeRawBufferPointer(rebasing: $0[0..<n])) }
        }
        guard fstat(fd, &after) == 0, Stamp(before) == Stamp(after), read == before.st_size else { return nil }
        return h.finalize().map { String(format: "%02x", $0) }.joined()
    }
}
