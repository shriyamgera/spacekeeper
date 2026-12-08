import AppKit
import SwiftUI
import SpaceSmithCore

/// Keeps SpaceSmith running in the menu bar after its window closes, and starts it there at login.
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

/// What opens from the menu bar: free space, what is likely safe to clear (looked through before it moves), and freeing it for good.
struct MenuPanel: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        let safe = model.menuSafe
        let safeBytes = safe.reduce(0) { $0 + $1.bytes }
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                Text("SpaceSmith").font(.headline)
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
            } else if !safe.isEmpty && model.menuReview {
                review(safe, safeBytes)
            } else if !safe.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Likely safe to clear: \(sizeText(safeBytes))").fontWeight(.medium)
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
                Button { model.menuReview = true } label: {
                    Text("Review and clear (\(sizeText(safeBytes)))").frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent).controlSize(.large)
                Text("You see the whole list before anything moves.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            } else {
                Text(model.scanned || model.store.lastCheck != nil ? "Nothing likely safe to clear right now." : "Not checked yet.")
                    .foregroundStyle(.secondary)
                Text(checked).font(.caption).foregroundStyle(.secondary)
            }
            Divider()
            HStack {
                Button("Open SpaceSmith") { open() }
                Button("Check now") { model.scan() }.disabled(model.scanning)
                Spacer()
                Button("Quit") { NSApp.terminate(nil) }
            }
            .controlSize(.small)
        }
        .padding(16).frame(width: 320)
    }

    /// Every item, to look through before anything moves. The labels are suggestions; the person decides.
    private func review(_ safe: [Finding], _ bytes: Int64) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Look through these first").fontWeight(.medium)
            ScrollView {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(safe.sorted { $0.bytes > $1.bytes }) { f in
                        HStack(alignment: .firstTextBaseline) {
                            VStack(alignment: .leading, spacing: 1) {
                                Text(model.title(f)).lineLimit(1).truncationMode(.middle)
                                Text(model.place.short(f.path)).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                            }
                            Spacer()
                            Text(sizeText(f.bytes)).monospacedDigit().foregroundStyle(.secondary)
                        }
                        .font(.callout)
                    }
                }
            }
            .frame(maxHeight: 190)
            Label("SpaceSmith marks these likely safe, but it can be wrong. If you need any of them, open SpaceSmith and choose Always keep this for it: what you delete is your decision.",
                  systemImage: "exclamationmark.triangle")
                .font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            Button { model.clearSafe() } label: { Text("I've looked: move these to the Trash").frame(maxWidth: .infinity) }
                .buttonStyle(.borderedProminent).controlSize(.large)
            HStack {
                Button("Cancel") { model.menuReview = false }
                Spacer()
                Button("Keep some in SpaceSmith") { model.menuReview = false; open() }.buttonStyle(.link)
            }
            .font(.callout)
        }
    }

    private var cleared: some View {
        let bytes = model.menuCleared.reduce(0) { $0 + $1.item.bytes }
        return VStack(alignment: .leading, spacing: 8) {
            Label("\(sizeText(bytes)) is in the Trash", systemImage: "checkmark.circle.fill").foregroundStyle(.green).fontWeight(.medium)
            Text("The space comes back when it is deleted for good. Until then you can put anything back from Trash history. Other things in your Trash are not touched.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if model.menuConfirmFree {
                Text("Delete them for good? This cannot be undone.").font(.callout).fontWeight(.medium)
                Button(role: .destructive) { model.freeCleared() } label: { Text("Delete for good").frame(maxWidth: .infinity) }
                    .buttonStyle(.borderedProminent).controlSize(.large)
                Button("Not now") { model.menuConfirmFree = false }.buttonStyle(.link).font(.callout)
            } else {
                Button { model.menuConfirmFree = true } label: { Text("Free \(sizeText(bytes)) now").frame(maxWidth: .infinity) }
                    .buttonStyle(.borderedProminent).controlSize(.large)
                Button("Keep them in the Trash for now") { model.menuCleared = [] }.buttonStyle(.link).font(.callout)
            }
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
