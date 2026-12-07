import AppKit
import SwiftUI
import SpaceKeeperCore

/// Keeps SpaceKeeper running in the menu bar after its window closes, and starts it there at login.
final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationWillFinishLaunching(_ notification: Notification) {
        if menuOnly { NSApp.setActivationPolicy(.accessory) }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        MainActor.assumeIsolated { !(AppModel.shared?.settings.menuBar ?? false) }
    }
}

/// Free space in the menu bar, with a warning sign when it runs low.
struct MenuLabel: View {
    @ObservedObject var model: AppModel
    var body: some View {
        HStack(spacing: 3) {
            Image(systemName: model.low ? "exclamationmark.triangle.fill" : "internaldrive")
            Text(shortSize(model.space.free))
        }
        .accessibilityLabel("\(sizeText(model.space.free)) free")
    }

    /// "42 GB" rather than "42.1 GB", so the menu bar stays narrow.
    private func shortSize(_ b: Int64) -> String {
        let f = ByteCountFormatter()
        f.countStyle = .file
        f.allowsNonnumericFormatting = false
        f.isAdaptive = b < 10_000_000_000
        return f.string(fromByteCount: b)
    }
}

/// What opens from the menu bar: free space, safe things to clear in one click, and freeing them for good.
struct MenuPanel: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        let safe = model.menuSafe
        let safeBytes = safe.reduce(0) { $0 + $1.bytes }
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                Text("SpaceKeeper").font(.headline)
                Spacer()
                Text("\(sizeText(model.space.free)) free").monospacedDigit().foregroundStyle(model.low ? Color.orange : Color.secondary)
            }
            SpaceBar(total: model.space.total, free: model.space.free, canClear: safeBytes)
            if model.low {
                Label("Less than \(model.settings.lowSpaceGB) GB free", systemImage: "exclamationmark.triangle.fill")
                    .font(.callout).foregroundStyle(.orange)
            }
            Divider()
            if let w = model.working {
                HStack(spacing: 8) { ProgressView().controlSize(.small); Text(w).lineLimit(1) }
            } else if model.scanning {
                HStack(spacing: 8) { ProgressView().controlSize(.small); Text(model.progress.stage).lineLimit(1) }
            } else if !model.menuCleared.isEmpty {
                cleared
            } else if !safe.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Safe to clear: \(sizeText(safeBytes))").fontWeight(.medium)
                    ForEach(safe.sorted { $0.bytes > $1.bytes }.prefix(4)) { f in
                        HStack {
                            Text(model.title(f)).lineLimit(1).truncationMode(.middle)
                            Spacer()
                            Text(sizeText(f.bytes)).monospacedDigit().foregroundStyle(.secondary)
                        }
                        .font(.callout)
                    }
                    if safe.count > 4 { Text("and \(safe.count - 4) more").font(.caption).foregroundStyle(.secondary) }
                    Text(checked).font(.caption).foregroundStyle(.secondary)
                }
                Button { model.clearSafe() } label: {
                    Text("Clear safe things (\(sizeText(safeBytes)))").frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent).controlSize(.large)
                Text("Only things marked safe. They go to the Trash first, so any of them can be put back.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            } else {
                Text(model.scanned || model.store.lastCheck != nil ? "Nothing safe to clear right now." : "Not checked yet.")
                    .foregroundStyle(.secondary)
                Text(checked).font(.caption).foregroundStyle(.secondary)
            }
            Divider()
            HStack {
                Button("Open SpaceKeeper") { open() }
                Button("Check now") { model.scan() }.disabled(model.scanning)
                Spacer()
                Button("Quit") { NSApp.terminate(nil) }
            }
            .controlSize(.small)
        }
        .padding(16).frame(width: 320)
    }

    private var cleared: some View {
        let bytes = model.menuCleared.reduce(0) { $0 + $1.item.bytes }
        return VStack(alignment: .leading, spacing: 8) {
            Label("\(sizeText(bytes)) is in the Trash", systemImage: "checkmark.circle.fill").foregroundStyle(.green).fontWeight(.medium)
            Text("The space comes back when it is deleted for good. Other things in your Trash are not touched.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Button { model.freeCleared() } label: { Text("Free \(sizeText(bytes)) now").frame(maxWidth: .infinity) }
                .buttonStyle(.borderedProminent).controlSize(.large)
            Button("Keep them in the Trash for now") { model.menuCleared = [] }.buttonStyle(.link).font(.callout)
        }
    }

    private var checked: String {
        guard let d = model.store.lastCheck else { return "" }
        return "Last checked " + d.formatted(.relative(presentation: .named)) + (model.scanned ? "" : ". Each item is checked again before it moves.")
    }

    private func open() {
        NSApp.setActivationPolicy(.regular)
        openWindow(id: "main")
        NSApp.activate()
    }
}
