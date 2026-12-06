import Foundation
import SpaceKeeperCore

/// Tries the parts that only macOS itself can prove: the real Trash and the daily job.
/// It only touches one folder it makes for itself, and removes it again.
enum SelfTest {
    static func run(daily demoHome: String?) -> Never {
        var bad = 0
        func check(_ ok: Bool, _ what: String) {
            print(ok ? "ok      " : "FAILED  ", what)
            if !ok { bad += 1 }
        }
        let place = Place()
        let path = place.home + "/Library/Caches/local.spacekeeper.test"
        try? FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
        try? Data(count: 100_000).write(to: URL(fileURLWithPath: path + "/made by SpaceKeeper"))
        guard let st = Files.info(path) else { print("FAILED   could not make the test folder"); exit(1) }
        let f = Finding(path: path, kind: .cache, safety: .safe, bytes: 100_000, lastUsed: nil, why: "", getBack: "", stamp: Stamp(st))
        let t = Trash(place)

        let one = t.move([f])
        check(one.moved.count == 1 && Files.info(path) == nil, "moved to the real Trash \(one.refused.map(\.why))")
        if let m = one.moved.first {
            check(t.stillThere(m), "found again in the Trash")
            let why = t.putBack(m)
            check(why == nil && Files.info(path + "/made by SpaceKeeper") != nil, "put back \(why ?? "")")
        }
        let two = t.move([f])
        if let m = two.moved.first {
            let why = t.deleteForGood(m)
            check(why == nil && Files.info(m.trashPath) == nil, "deleted for good \(why ?? "")")
        } else { check(false, "moved a second time") }
        try? FileManager.default.removeItem(atPath: path)

        // The daily job, under a test name, from a temporary file, on a made-up home.
        if let home = demoHome, let exe = Bundle.main.executablePath {
            let demo = Store(Place(home: home, real: false))
            demo.settings.dailyCheck = true
            demo.settings.lowSpaceGB = 100_000
            demo.lastCheck = nil
            let label = "local.spacekeeper.selftest", plist = home + "/selftest.plist"
            let why = Daily.install(label, plist, [exe, "--daily", "--home", home])
            check(why == nil, "macOS accepts the daily job \(why ?? "")")
            check(Daily.run("/bin/launchctl", ["kickstart", "gui/\(getuid())/\(label)"]) == 0, "and starts it")
            var left = 60
            while Store(Place(home: home, real: false)).lastCheck == nil, left > 0 { sleep(1); left -= 1 }
            check(left > 0, "and it finishes a scan")
            Daily.remove(label, plist)
            check(Daily.run("/bin/launchctl", ["print", "gui/\(getuid())/\(label)"]) != 0, "and it is gone afterwards")
        }
        print(bad == 0 ? "All good." : "\(bad) failed.")
        exit(bad == 0 ? 0 : 1)
    }
}
