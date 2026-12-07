import AppKit
import SpaceSmithCore

/// The once-a-day check. macOS starts it from a small file in ~/Library/LaunchAgents,
/// which exists only while the setting is on.
enum Daily {
    static let label = "local.spacesmith.daily"
    static var plist: String { NSHomeDirectory() + "/Library/LaunchAgents/\(label).plist" }

    static func run(_ place: Place) {
        // Two copies would overwrite each other's history, so the open window wins.
        let others = NSRunningApplication.runningApplications(withBundleIdentifier: "local.spacesmith")
        if place.real && others.contains(where: { $0.processIdentifier != getpid() }) { return }
        let store = Store(place)
        let open = place.real ? Set(NSWorkspace.shared.runningApplications.compactMap { $0.bundleURL?.path }) : []
        let r = Upkeep.run(store, free: Disk.space(place.home).free, running: open, trustAdded: place.real)
        guard let text = r.message else { return }
        place.real ? notify(text) : print(text)
    }

    static func notify(_ text: String) {
        let script = ["on run argv", "display notification (item 1 of argv) with title \"SpaceSmith\"", "end run"]
        run("/usr/bin/osascript", script.flatMap { ["-e", $0] } + [text])
    }

    /// Make macOS match the setting. Returns a message when it could not.
    static func sync(on: Bool, place: Place) -> String? {
        guard place.real else { return nil }
        guard on else {
            remove(label, plist)
            return nil
        }
        guard let exe = Bundle.main.executablePath, Bundle.main.bundlePath.hasSuffix(".app") else {
            return "Open SpaceSmith from its app to use the daily check."
        }
        if let old = NSDictionary(contentsOfFile: plist), old["ProgramArguments"] as? [String] == [exe, "--daily"] { return nil }
        return install(label, plist, [exe, "--daily"])
    }

    /// Starting in the menu bar at login, from its own small file in ~/Library/LaunchAgents.
    static let loginLabel = "local.spacesmith.menubar"
    static var loginPlist: String { NSHomeDirectory() + "/Library/LaunchAgents/\(loginLabel).plist" }

    static func syncLogin(on: Bool, place: Place) -> String? {
        guard place.real else { return nil }
        guard on else {
            remove(loginLabel, loginPlist)
            return nil
        }
        guard let exe = Bundle.main.executablePath, Bundle.main.bundlePath.hasSuffix(".app") else {
            return "Open SpaceSmith from its app to start it at login."
        }
        // Written for next time only: loading it now would start a second copy straight away.
        let job: [String: Any] = ["Label": loginLabel, "ProgramArguments": [exe, "--menu-bar"], "RunAtLoad": true,
                                  "ProcessType": "Interactive", "LimitLoadToSessionType": "Aqua"]
        do {
            try FileManager.default.createDirectory(atPath: (loginPlist as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
            try PropertyListSerialization.data(fromPropertyList: job, format: .xml, options: 0).write(to: URL(fileURLWithPath: loginPlist))
        } catch { return error.localizedDescription }
        return nil
    }

    /// The daily check and login start from when the app was called SpaceKeeper. They point at the old app,
    /// so they go, and `sync` / `syncLogin` set up new ones if the settings are on.
    static func removeOld(place: Place) {
        guard place.real else { return }
        for old in ["local.spacekeeper.daily", "local.spacekeeper.menubar"] {
            let file = NSHomeDirectory() + "/Library/LaunchAgents/\(old).plist"
            if FileManager.default.fileExists(atPath: file) { remove(old, file) }
        }
    }

    static func remove(_ label: String, _ plist: String) {
        run("/bin/launchctl", ["bootout", "gui/\(getuid())/\(label)"])
        try? FileManager.default.removeItem(atPath: plist)
    }

    static func install(_ label: String, _ plist: String, _ command: [String]) -> String? {
        remove(label, plist)
        let job: [String: Any] = ["Label": label, "ProgramArguments": command, "ProcessType": "Background",
                                  "StartCalendarInterval": ["Hour": 11, "Minute": 0]]
        let fm = FileManager.default
        do {
            try fm.createDirectory(atPath: (plist as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
            try PropertyListSerialization.data(fromPropertyList: job, format: .xml, options: 0).write(to: URL(fileURLWithPath: plist))
        } catch { return error.localizedDescription }
        return run("/bin/launchctl", ["bootstrap", "gui/\(getuid())", plist]) == 0 ? nil : "macOS did not accept the daily check."
    }

    @discardableResult
    static func run(_ tool: String, _ args: [String]) -> Int32 {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = args
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return -1 }
        p.waitUntilExit()
        return p.terminationStatus
    }
}
