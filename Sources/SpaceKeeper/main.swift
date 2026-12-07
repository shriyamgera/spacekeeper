import AppKit
import SpaceKeeperCore

// First thing, before anything else runs: cut this process off from every network.
guard Offline.lock() else {
    let a = NSAlert()
    a.messageText = "SpaceKeeper could not switch its network off"
    a.informativeText = "It only runs when macOS blocks all its internet access, so it is closing now."
    a.runModal()
    exit(1)
}
Offline.readQuietly()
Shrinker.clearScratch()

func value(_ flag: String) -> String? {
    let a = CommandLine.arguments
    guard let i = a.firstIndex(of: flag), i + 1 < a.count else { return nil }
    return a[i + 1]
}

/// `--home <folder>` runs on a made-up home folder instead of yours.
let place: Place = {
    guard let h = value("--home"), let r = realpath(h, nil) else { return Place() }
    defer { free(r) }
    return Place(home: String(cString: r), real: false)
}()

/// Started at login: only the menu bar, no window.
let menuOnly = CommandLine.arguments.contains("--menu-bar")

if CommandLine.arguments.contains("--daily") {
    Daily.run(place)
    exit(0)
}
if CommandLine.arguments.contains("--self-test") {
    SelfTest.run(daily: value("--self-test"))
}
SpaceKeeperApp.main()
