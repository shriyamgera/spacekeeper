import AppKit
import SwiftUI
import SpaceKeeperCore

/// Takes pictures of the app's own window, on a made-up home only. Used to check how it looks.
@MainActor
enum Snapshot {
    /// A photo of one of this app's own windows, exactly as macOS draws it. macOS allows that without
    /// screen-recording permission, and nothing else on the screen can be in it.
    static func photo(_ w: NSWindow) -> CGImage? {
        typealias Make = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
        guard let f = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImage") else { return nil }
        let onlyThisWindow: UInt32 = 1 << 3, withoutShadow: UInt32 = 1
        return unsafeBitCast(f, to: Make.self)(.null, onlyThisWindow, UInt32(w.windowNumber), withoutShadow)?.takeRetainedValue()
    }

    /// True when the sidebar and page area are exactly as tall as the window, not pushed out of it.
    static func inPlace(_ w: NSWindow) -> Bool {
        func split(_ v: NSView) -> NSView? { v is NSSplitView ? v : v.subviews.lazy.compactMap(split).first }
        guard let c = w.contentView, let s = split(c) else { return false }
        let r = s.convert(s.bounds, to: nil)
        return abs(r.minY) < 1 && abs(r.height - w.frame.height) < 1
    }

    /// Runs inside the real app (`--home <made-up> --snapshot <dir>`), so the title bar and sidebar are the real ones.
    static func take(_ model: AppModel, to dir: String) async {
        guard !model.place.real else { print("Pictures need --home with a made-up home."); exit(1) }
        let dark = CommandLine.arguments.contains("--dark")
        NSApp.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        func wait(_ s: Double) async { try? await Task.sleep(for: .seconds(s)) }
        func save(_ name: String, _ w: NSWindow?, after: Double = 1.2) async {
            await wait(after)
            guard let w, let i = photo(w) else { print("no picture of \(name)"); return }
            try! NSBitmapImageRep(cgImage: i).representation(using: .png, properties: [:])!
                .write(to: URL(fileURLWithPath: dir + "/\(name)\(dark ? "-dark" : "").png"))
            print(name, Int(w.frame.width), Int(w.frame.height), inPlace(w) ? "ok" : "BROKEN: contents are outside the window")
        }
        await wait(1)
        let main = NSApp.windows.first { $0.identifier?.rawValue.contains("main") == true }
        if let v = value("--width").flatMap(Double.init), let m = main {
            m.setContentSize(.init(width: v, height: value("--height").flatMap(Double.init) ?? 720))
        }
        var settings = model.settings
        settings.bigMB = 10
        model.saveSettings(settings)
        await save("1-start", main)
        model.page = .kind(.duplicate)
        await save("1b-not-scanned", main)
        // While it scans: the map and the lists fill in as they go.
        model.page = .map
        model.scan()
        await save("2l-map-live", main, after: 0.3)
        print("While scanning:", model.scanning ? "yes" : "no", "| map", model.map.map { sizeText($0.bytes) } ?? "none", "| findings", model.findings.count)
        model.page = .overview
        await save("2l-overview-live", main, after: 0.2)
        print("While scanning:", model.scanning ? "yes" : "no", "| findings", model.findings.count)
        while model.scanning { await wait(0.1) }
        await save("2-overview", main)
        model.page = .map
        await save("2m-map-ai", main)
        model.mapColors = .type
        await save("2m-map-type", main)
        if let docs = model.map?.children.first(where: { $0.name == "Documents" }) ?? model.map?.children.first(where: \.canOpen) {
            model.zoom(docs)
            model.summarize(docs)
            var left = 100
            while model.summaries[docs.id]?.done != true, left > 0 { await wait(0.1); left -= 1 }
            print("Summary:", model.summaries[docs.id].map { "AI guess: \($0.guess ?? "-") | \($0.text)" } ?? "none")
            await save("2m-map-zoom", main)
            model.zoom(model.map)
        }
        model.mapColors = .age
        await save("2m-map-age", main)
        model.mapColors = .verdict
        model.askMap("old videos over 10 MB")
        var waited = 100
        while model.asking, waited > 0 { await wait(0.1); waited -= 1 }
        print("Ask:", model.mapQuery.words, model.mapMatches.map(\.name), model.askNote ?? "")
        await save("2m-map-ask", main)
        model.clearQuery()
        model.page = .system
        await save("2b-system", main)
        if let first = model.system.first(where: { !$0.children.isEmpty })?.children.first {
            model.describe(first)
            var left = 100
            while model.opinions[first.id] == .thinking, left > 0 { await wait(0.1); left -= 1 }
            print("AI on \(first.title):", model.opinions[first.id].map { "\($0)" } ?? "nothing")
            await save("2c-system-ai", main)
        }
        for (n, k) in [("3-big", Kind.bigUnused), ("4-caches", .cache), ("4b-duplicates", .duplicate), ("4c-lookonly", .lookOnly), ("4d-apps", .app),
                       ("4e-orphans", .orphan), ("4f-similar", .similar), ("4g-tools", .tools)] {
            model.page = .kind(k)
            model.focused = k == .cache ? nil : (model.items(k).first { $0.name.contains("wedding") } ?? model.items(k).first)?.id
            if k == .bigUnused, let f = model.focus {
                model.ask(f)
                var left = 100
                while model.opinions.values.contains(.thinking), left > 0 { await wait(0.1); left -= 1 }
            }
            await save(n, main)
        }
        // Clearing: everything on a page, then everything else, then deleting for good, as a person would.
        func settle() async { while model.working != nil { await wait(0.1) } }
        func mapLine(_ label: String) {
            guard let m = model.map else { print(label, "no map"); return }
            var ok = true
            m.walk { n in if !n.children.isEmpty && n.bytes != n.children.reduce(0, { $0 + $1.bytes }) { ok = false } }
            let box = m.children.first(where: \.isTrash)?.bytes ?? 0
            print("Map \(label): \(m.bytes) bytes, Trash box \(box), in Trash \(model.inTrashBytes), " + (ok ? "adds up" : "DOES NOT ADD UP"))
        }
        mapLine("before clearing")
        model.page = .kind(.duplicate)
        await wait(0.5)
        let rest = model.ticked
        model.ticked = Set(model.items(.duplicate).map(\.id))
        model.moveTicked()
        await settle()
        await save("5-page-emptied", main)
        model.page = .kind(.cache)
        model.focused = model.items(.cache).first?.id
        model.ticked = rest.filter { id in model.findings.contains { $0.id == id } }
        await wait(0.5)
        model.moveTicked()
        await settle()
        await save("6-some-left", main)
        mapLine("after two moves")
        model.page = .map
        await save("6m-map-after-move", main)
        model.page = .history
        if let m = model.inTrash.first { model.putBack(m) }
        mapLine("after a put-back")
        await save("7-history", main)
        if let m = model.inTrash.last { model.deleteForGood([m]) }
        await settle()
        await save("8-one-deleted", main)
        mapLine("after deleting one")
        model.deleteForGood(model.inTrash)
        await settle()
        await save("9-all-deleted", main)
        mapLine("after deleting all")
        model.page = .map
        await save("9m-map-emptied", main)
        model.page = .overview
        await save("10-overview-after", main)
        model.page = .kind(.cache)
        model.notice = "macOS did not let SpaceKeeper look in Desktop, Documents, Downloads, Movies, Music and Pictures. "
            + "To allow it, open System Settings, then Privacy & Security, then Files & Folders."
        await save("11-long-message", main)
        exit(0)
    }
}
