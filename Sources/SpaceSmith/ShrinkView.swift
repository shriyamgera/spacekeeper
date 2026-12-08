import AppKit
import AVFoundation
import SwiftUI
import SpaceSmithCore

// MARK: Model

extension AppModel {
    func setting(_ i: ShrinkItem) -> ShrinkSetting { shrinkSettings[i.path] ?? i.standard }
    var shrinkFocused: ShrinkItem? { shrinkItems.first { $0.id == shrinkFocus } }
    var compared: ShrinkItem? { shrinkItems.first { $0.id == comparing } }

    /// The preview made at the file's current setting, once it is ready.
    func current(_ i: ShrinkItem) -> ShrinkPreview? { previews[i.path].flatMap { $0.setting == setting(i) ? $0 : nil } }

    /// The size at the current setting: measured when its preview is ready; while the slider moves, worked out
    /// from the bit rate (video, AAC), else the last measured size, else the guess from the format.
    func estimate(_ i: ShrinkItem) -> Int64 {
        if let p = current(i) { return p.estimate }
        return i.quickEstimate(setting(i), measured: previews[i.path]) ?? previews[i.path]?.estimate ?? i.guess
    }
    func saving(_ items: [ShrinkItem]) -> Int64 { items.reduce(0) { $0 + max(0, $1.bytes - estimate($1)) } }

    /// Measured at this setting, and the picture stays close enough.
    func canShrink(_ i: ShrinkItem) -> Bool {
        guard let p = current(i) else { return false }
        return p.match.map { $0 >= Shrinker.minMatch } ?? true
    }

    func setSetting(_ s: ShrinkSetting, for i: ShrinkItem) {
        guard s != setting(i) else { return }
        shrinkSettings[i.path] = s
        measure(i)
    }

    /// Measures the file at its current setting. While a measurement runs, moving the slider only changes the
    /// setting; when it ends it measures again if the setting moved, so the newest setting always wins.
    func measure(_ i: ShrinkItem, after wait: Double = 0.25) {
        previewErrors[i.path] = nil
        guard !measuring.contains(i.path), current(i) == nil else { return }
        measuring.insert(i.path)
        Task {
            try? await Task.sleep(for: .seconds(wait))
            while true {
                let s = setting(i)
                do {
                    let p = try await Shrinker.preview(i, setting: s)
                    let old = previews[i.path]
                    previews[i.path] = p
                    // Earlier samples are thrown away; the original itself is never in the scratch folder.
                    for f in [old?.original, old?.smaller].compactMap({ $0 })
                    where f.hasPrefix(Shrinker.scratch) && f != p.original && f != p.smaller {
                        try? FileManager.default.removeItem(atPath: f)
                    }
                } catch {
                    previewErrors[i.path] = error.localizedDescription
                    break
                }
                if setting(i) == s { break }
            }
            measuring.remove(i.path)
        }
    }

    /// Takes a closer look at what the scan found, biggest first, off the main thread.
    func lookAtShrinkable(_ found: [ShrinkCandidate]) {
        shrinkItems = []
        shrinkTicked = []
        previews = [:]
        comparing = nil
        shrinkLooking = !found.isEmpty
        let sorted = found.sorted { $0.st.st_size > $1.st.st_size }
        Task {
            var items: [ShrinkItem] = []
            for c in sorted {
                if let i = await Shrinker.inspect(c) {
                    items.append(i)
                    shrinkItems = items
                }
            }
            shrinkLooking = false
            if shrinkFocus.map({ id in !items.contains { $0.id == id } }) ?? true { shrinkFocus = items.first?.id }
        }
    }

    /// Shrinks files one at a time, each at its own setting. Each smaller copy is checked before it replaces anything.
    func shrink(_ items: [ShrinkItem]) {
        guard shrinking == nil, !items.isEmpty else { return }
        let flag = StopFlag()
        shrinkStop = flag
        shrinking = (0, items.count, items[0].name)
        Task {
            var saved: Int64 = 0, done = 0
            var left: [(name: String, why: String)] = []
            for (n, i) in items.enumerated() {
                if flag.isSet { break }
                shrinking = (n, items.count, i.name)
                do {
                    let d = try await Shrinker.shrink(i, setting: setting(i), place: place, kept: store.kept)
                    store.history.append(d.moved)
                    history = store.history
                    mapShrunk(d, from: i)
                    shrinkItems.removeAll { $0.id == i.id }
                    shrinkTicked.remove(i.id)
                    if comparing == i.id { comparing = nil }
                    saved += d.saved
                    done += 1
                } catch { left.append((i.name, error.localizedDescription)) }
            }
            shrinking = nil
            space = Disk.space(place.home)
            if shrinkFocus.map({ id in !shrinkItems.contains { $0.id == id } }) ?? true { shrinkFocus = shrinkItems.first?.id }
            var text = done == 0 ? "" : "Made \(done == 1 ? "1 file" : "\(done) files") smaller. That saves \(sizeText(saved)) once the originals are deleted for good in Trash history."
            if let k = left.first {
                text += (text.isEmpty ? "" : " ") + (left.count == 1 ? "\(k.name): \(k.why)" : "\(left.count) were left as they were. \(k.name): \(k.why)")
            }
            notice = text.isEmpty ? nil : text
            offerTrash = done > 0
        }
    }
}

// MARK: Page

struct ShrinkPage: View {
    @EnvironmentObject var model: AppModel
    @State private var filter: ShrinkKind?
    @State private var sure = false

    private var shown: [ShrinkItem] { model.shrinkItems.filter { filter == nil || $0.kind == filter } }
    private var ticked: [ShrinkItem] { model.shrinkItems.filter { model.shrinkTicked.contains($0.id) } }

    var body: some View {
        let shown = shown
        Group {
            if model.shrinkItems.isEmpty { empty } else {
                VStack(spacing: 0) {
                    HStack(spacing: 0) {
                        VStack(spacing: 0) {
                            top
                            Divider()
                            List(selection: $model.shrinkFocus) {
                                ForEach(shown) { ShrinkRow(item: $0).tag($0.id) }
                            }
                            .listStyle(.inset)
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        if let f = model.shrinkFocused {
                            Divider()
                            ShrinkInspector(item: f).id(f.id).frame(width: 360)
                        }
                    }
                    if !model.shrinkTicked.isEmpty || model.shrinking != nil { bar }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .navigationTitle("Make files smaller")
        .navigationSubtitle(model.shrinkItems.isEmpty ? "" : "\(count(shown.count)), about \(sizeText(model.saving(shown))) to save")
        .confirmationDialog("Make \(count(ticked.count)) smaller?", isPresented: $sure) {
            Button("Make smaller") { model.shrink(ticked) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Look at each file's preview first: what you change is your decision. Each file uses its own quality setting. Each smaller copy is checked before it replaces anything; a copy that does not look close enough to the original is thrown away and the original stays. Originals go to the Trash, so you can put any of them back.")
        }
    }

    private var top: some View {
        HStack(spacing: 12) {
            Text("Saved again in a newer format, or packed by macOS. Pick a file to set its quality and compare it side by side before anything changes. The originals wait in the Trash.")
                .font(.callout).foregroundStyle(.secondary).lineLimit(3).frame(maxWidth: .infinity, alignment: .leading)
            Picker("Show", selection: $filter) {
                Text("All").tag(ShrinkKind?.none)
                ForEach(ShrinkKind.allCases, id: \.self) { k in
                    if model.shrinkItems.contains(where: { $0.kind == k }) { Text(k.title).tag(ShrinkKind?.some(k)) }
                }
            }
            .labelsHidden().fixedSize()
        }
        .padding(.horizontal, 20).padding(.vertical, 12)
    }

    private var bar: some View {
        HStack(spacing: 14) {
            if let s = model.shrinking {
                ProgressView().controlSize(.small)
                Text("Making \(s.done + 1) of \(s.total) smaller: \(s.name)").lineLimit(1).truncationMode(.middle)
                Spacer()
                Button("Stop after this one") { model.shrinkStop.set() }
            } else {
                Text("\(count(ticked.count)) ticked, about \(sizeText(model.saving(ticked))) to save").monospacedDigit()
                Spacer()
                Button("Untick all") { model.shrinkTicked = [] }
                Button("Make smaller") { sure = true }.buttonStyle(.borderedProminent)
            }
        }
        .padding(.horizontal, 20).padding(.vertical, 12).background(.bar)
    }

    @ViewBuilder private var empty: some View {
        if model.scanning || model.shrinkLooking {
            VStack(spacing: 12) {
                if model.scanning { ScanProgress() } else {
                    ProgressView().controlSize(.small)
                    Text("Looking at videos, sound and pictures").foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: 420).padding(20)
        } else if model.scanned {
            ContentUnavailableView("Nothing to make smaller", systemImage: "checkmark.circle",
                                   description: Text("No large videos, uncompressed sound, big pictures or text files that would pack well were found."))
        } else {
            ContentUnavailableView {
                Label("Make files smaller", systemImage: "arrow.down.right.and.arrow.up.left")
            } description: {
                Text("Finds large videos, uncompressed sound, big pictures and text files that could take less space, and shows a preview before changing anything.")
            } actions: {
                Button("Scan this Mac") { model.scan() }.buttonStyle(.borderedProminent)
            }
        }
    }
}

struct ShrinkRow: View {
    @EnvironmentObject var model: AppModel
    var item: ShrinkItem

    var body: some View {
        HStack(spacing: 12) {
            Toggle("", isOn: Binding(get: { model.shrinkTicked.contains(item.id) },
                                     set: { if $0 { model.shrinkTicked.insert(item.id) } else { model.shrinkTicked.remove(item.id) } }))
                .labelsHidden().toggleStyle(.checkbox)
            Image(systemName: item.kind.symbol).font(.system(size: 15, weight: .medium)).foregroundStyle(.white)
                .frame(width: 30, height: 30).background(Color.accentColor.gradient, in: .rect(cornerRadius: 7))
            VStack(alignment: .leading, spacing: 2) {
                Text(item.name).lineLimit(1).truncationMode(.middle)
                Text(item.detail).font(.callout).foregroundStyle(.secondary).lineLimit(1)
                Text(model.place.short(item.folder)).font(.caption).foregroundStyle(.tertiary).lineLimit(1).truncationMode(.middle)
            }
            Spacer(minLength: 8)
            VStack(alignment: .trailing, spacing: 2) {
                Text(sizeText(item.bytes)).monospacedDigit()
                Text("about \(sizeText(model.estimate(item))) after").font(.caption).monospacedDigit().foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 4)
    }
}

// MARK: The panel beside the list

struct ShrinkInspector: View {
    @EnvironmentObject var model: AppModel
    var item: ShrinkItem

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(item.name).font(.headline).lineLimit(2)
                    Text(model.place.short(item.folder)).font(.callout).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                    Text(item.detail).font(.callout).foregroundStyle(.secondary)
                }
                Text(item.kind.how).font(.callout).fixedSize(horizontal: false, vertical: true)
                if item.hasSlider { QualityControl(item: item) }
                ShrinkNumbers(item: item)
                if let p = model.previews[item.path], let (a, b) = p.frames {
                    Button { model.comparing = item.id } label: {
                        HStack(spacing: 6) { thumb(a, "Original"); thumb(b, "Smaller") }
                    }
                    .buttonStyle(.plain).help("Compare side by side")
                }
                if item.kind != .file {
                    Button { model.comparing = item.id } label: {
                        Label(item.kind == .audio ? "Listen to both" : "Compare side by side", systemImage: item.kind == .audio ? "headphones" : "rectangle.split.2x1")
                            .frame(maxWidth: .infinity)
                    }
                    .controlSize(.large).disabled(model.previews[item.path] == nil)
                }
                ShrinkButton(item: item)
            }
            .padding(16)
        }
        .onAppear { model.measure(item, after: 0.3) }
    }

    private func thumb(_ img: CGImage, _ label: String) -> some View {
        VStack(spacing: 3) {
            Image(decorative: img, scale: 1).resizable().interpolation(.medium).aspectRatio(contentMode: .fit)
                .frame(maxWidth: .infinity, maxHeight: 120).clipShape(.rect(cornerRadius: 5))
            Text(label).font(.caption).foregroundStyle(.secondary)
        }
    }
}

/// The quality slider. Size follows it at once; the picture match follows a moment later, once measured.
struct QualityControl: View {
    @EnvironmentObject var model: AppModel
    var item: ShrinkItem

    var body: some View {
        let s = model.setting(item)
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Quality").fontWeight(.medium)
                Spacer()
                Text(item.settingTitle(s)).monospacedDigit().foregroundStyle(.secondary)
            }
            Slider(value: Binding(get: { model.setting(item).quality },
                                  set: { model.setSetting(ShrinkSetting(quality: $0, to1080: model.setting(item).to1080), for: item) }),
                   in: 0...1, step: item.kind == .audio ? 0.25 : 0.01) {
                Text("Quality")
            } minimumValueLabel: {
                Text("Smaller").font(.caption)
            } maximumValueLabel: {
                Text("Better").font(.caption)
            }
            .labelsHidden()
            HStack {
                if item.can1080 {
                    Toggle("Also make it 1080p", isOn: Binding(get: { model.setting(item).to1080 },
                                                               set: { model.setSetting(ShrinkSetting(quality: model.setting(item).quality, to1080: $0), for: item) }))
                        .toggleStyle(.checkbox)
                }
                Spacer()
                if s != item.standard {
                    Button("Suggested setting") { model.setSetting(item.standard, for: item) }.buttonStyle(.link).font(.callout)
                }
            }
        }
    }
}

/// Now, after, saved, and how close the smaller copy stays.
struct ShrinkNumbers: View {
    @EnvironmentObject var model: AppModel
    var item: ShrinkItem
    var wide = false

    var body: some View {
        let after = model.estimate(item)
        let save = max(0, item.bytes - after)
        let pct = Int(Double(save) / Double(max(item.bytes, 1)) * 100)
        let p = model.previews[item.path]
        let fresh = model.current(item) != nil
        let busy = model.measuring.contains(item.path)
        Group {
            if wide {
                HStack(spacing: 22) {
                    stat("Now", sizeText(item.bytes))
                    stat("After", "about " + sizeText(after)).opacity(fresh ? 1 : 0.55)
                    stat("Saves", "\(pct)%").opacity(fresh ? 1 : 0.55)
                    if let m = p?.match { stat("Picture match", String(format: "%.3f", m)).opacity(fresh ? 1 : 0.5) }
                    verdict(p, fresh: fresh)
                    if busy { ProgressView().controlSize(.small) }
                }
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    LabeledContent("Now", value: sizeText(item.bytes))
                    // Grey until measured at this setting: while the slider moves it is worked out, not measured.
                    LabeledContent("After", value: "about " + sizeText(after)).opacity(fresh ? 1 : 0.55)
                    LabeledContent("Saves", value: "about \(sizeText(save)) (\(pct)%)").opacity(fresh ? 1 : 0.55)
                    if let m = p?.match {
                        LabeledContent("Picture match") {
                            HStack(spacing: 6) {
                                if busy { ProgressView().controlSize(.mini) }
                                Text(String(format: "%.3f", m) + " (1 is identical)")
                            }
                        }
                        .opacity(fresh ? 1 : 0.5)
                    }
                    verdict(p, fresh: fresh)
                    if let why = model.previewErrors[item.path] {
                        Text(why).font(.callout).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
                        Button("Try again") { model.measure(item, after: 0) }
                    } else if p == nil {
                        HStack(spacing: 8) { ProgressView().controlSize(.small); Text("Making a preview").foregroundStyle(.secondary) }
                    }
                    if item.kind == .video || item.kind == .audio {
                        Text("Sizes come from a short sample. Your file is not changed until you press the button.")
                            .font(.caption).foregroundStyle(.tertiary).fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
        .monospacedDigit()
    }

    private func stat(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(label).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.title3.weight(.semibold))
        }
    }

    @ViewBuilder private func verdict(_ p: ShrinkPreview?, fresh: Bool) -> some View {
        if let m = p?.match {
            let (text, color): (String, Color) = m >= 0.98 ? ("Looks the same", .green) : m >= Shrinker.minMatch ? ("Very close: compare them", .orange)
                : ("Too different: the original would be kept", .red)
            Label(text, systemImage: m >= Shrinker.minMatch ? "checkmark.circle.fill" : "xmark.octagon.fill")
                .font(.callout.weight(.medium)).foregroundStyle(color).opacity(fresh ? 1 : 0.5)
        } else if item.kind == .audio, let p {
            Text(item.aacBitrate(p.setting) == nil ? (p.exact ? "Exactly the same sound: every sample matches." : "Apple Lossless.")
                 : "AAC: much smaller, but not lossless.")
                .font(.callout).foregroundStyle(.secondary)
        } else if item.kind == .file {
            Text("Exactly the same bytes. Apps open it as usual.").font(.callout).foregroundStyle(.secondary)
        }
    }
}

struct ShrinkButton: View {
    @EnvironmentObject var model: AppModel
    var item: ShrinkItem

    var body: some View {
        let ok = model.canShrink(item)
        VStack(alignment: .leading, spacing: 6) {
            Button { model.shrink([item]) } label: { Text("Make this file smaller").frame(maxWidth: .infinity) }
                .buttonStyle(.borderedProminent).controlSize(.large).disabled(!ok || model.shrinking != nil)
            Text(ok ? "The original goes to the Trash. Put it back from Trash history at any time."
                 : model.current(item) != nil ? "The picture changes too much at this setting. Move the slider towards Better."
                 : "Measuring this setting first.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }
}

// MARK: Side by side

/// The original and the smaller copy in two halves filling the window (and the screen), with the slider below.
/// Zooming and panning move both halves together, so the same spot is always side by side.
struct CompareView: View {
    @EnvironmentObject var model: AppModel
    var item: ShrinkItem
    @State private var zoom: CGFloat = 1
    @State private var offset: CGSize = .zero
    @State private var actual: CGFloat = 1
    @State private var still: (CGImage, CGImage)?
    @State private var window: NSWindow?
    @State private var madeFullScreen = false
    @StateObject private var players = PairPlayer()

    var body: some View {
        let p = model.previews[item.path]
        VStack(spacing: 0) {
            header
            Divider()
            ZStack {
                Color.black
                if let p { stage(p) } else { ProgressView().controlSize(.large) }
            }
            Divider()
            footer(p)
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .onAppear {
            enterFullScreen()
            if let p { players.load(item.kind, p) }
        }
        .onDisappear { players.stop(); leaveFullScreen() }
        .onChange(of: p?.smaller) {
            still = nil
            if let p = model.previews[item.path] { players.load(item.kind, p) }
        }
        .onChange(of: players.playing) { if !players.playing { grabStill() } }
        .onExitCommand { model.comparing = nil }
    }

    private var header: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(item.name).font(.headline).lineLimit(1).truncationMode(.middle)
                Text(item.detail).font(.callout).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            if model.place.real {
                Button { window?.toggleFullScreen(nil) } label: { Label("Full screen", systemImage: "arrow.up.left.and.arrow.down.right") }
            }
            Button("Done") { model.comparing = nil }.keyboardShortcut(.cancelAction)
        }
        .padding(.horizontal, 20).padding(.vertical, 10)
    }

    @ViewBuilder private func stage(_ p: ShrinkPreview) -> some View {
        let labels = ("Original · \(sizeText(item.bytes))", "Smaller · about \(sizeText(model.estimate(item))) · \(item.settingTitle(p.setting))")
        switch item.kind {
        case .picture:
            if let (a, b) = p.frames { ZoomPair(a: a, b: b, labels: labels, zoom: $zoom, offset: $offset, actual: $actual) }
        case .video:
            if players.playing, let a = players.a, let b = players.b {
                HStack(spacing: 2) {
                    PlayerLayerView(player: a).overlay(alignment: .topLeading) { Tag(text: labels.0) }
                    PlayerLayerView(player: b).overlay(alignment: .topLeading) { Tag(text: labels.1) }
                }
            } else if let (a, b) = still ?? p.frames {
                ZoomPair(a: a, b: b, labels: labels, zoom: $zoom, offset: $offset, actual: $actual)
            }
        case .audio:
            VStack(spacing: 18) {
                Image(systemName: "waveform").font(.system(size: 56)).foregroundStyle(.white.opacity(0.8))
                Picker("Listen to", selection: Binding(get: { players.listenSmaller }, set: { players.listen(smaller: $0) })) {
                    Text("Original").tag(false)
                    Text("Smaller · \(item.settingTitle(p.setting))").tag(true)
                }
                .pickerStyle(.segmented).labelsHidden().frame(width: 420)
                Text("Switch while it plays: it carries on from the same moment.").foregroundStyle(.white.opacity(0.7))
            }
        case .file:
            EmptyView()
        }
    }

    private func footer(_ p: ShrinkPreview?) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center, spacing: 24) {
                if item.hasSlider { QualityControl(item: item).frame(maxWidth: 460) }
                ShrinkNumbers(item: item, wide: true)
                Spacer(minLength: 0)
            }
            HStack(spacing: 10) {
                if item.kind == .picture || (item.kind == .video && !players.playing) {
                    Button("Fit") { withAnimation(.snappy) { zoom = 1; offset = .zero } }
                    Button("Actual pixels") { withAnimation(.snappy) { zoom = max(1, actual); offset = .zero } }
                    Button("2×") { withAnimation(.snappy) { zoom = max(1, actual * 2); offset = .zero } }
                    Text(zoom <= 1.001 ? "Fit · pinch or double-click to zoom, drag to move" : "\(Int((zoom / actual * 100).rounded()))% · drag to move")
                        .font(.callout).foregroundStyle(.secondary).monospacedDigit()
                }
                if item.kind == .video || item.kind == .audio, p != nil {
                    Button { players.toggle() } label: { Label(players.playing ? "Pause" : "Play", systemImage: players.playing ? "pause.fill" : "play.fill") }
                        .keyboardShortcut(.space, modifiers: [])
                    if item.kind == .video {
                        Slider(value: Binding(get: { players.time }, set: { players.seek(to: $0); if !players.playing { grabStill() } }),
                               in: 0...max(0.1, players.length))
                            .frame(maxWidth: 260)
                        Text(String(format: "%.1f s", players.time)).monospacedDigit().foregroundStyle(.secondary)
                    }
                }
                Spacer()
                ShrinkButton(item: item).frame(width: 300)
            }
        }
        .padding(.horizontal, 20).padding(.vertical, 14)
    }

    /// While paused, the two frames at the paused moment, at full size, to zoom into.
    private func grabStill() {
        guard item.kind == .video, let p = model.previews[item.path] else { return }
        let t = players.time
        Task {
            if let pair = await Shrinker.framePair(p, at: t), abs(players.time - t) < 0.05 { still = pair }
        }
    }

    private func enterFullScreen() {
        window = NSApp.keyWindow
        guard model.place.real, let w = window, !w.styleMask.contains(.fullScreen) else { return }
        w.toggleFullScreen(nil)
        madeFullScreen = true
    }

    private func leaveFullScreen() {
        guard madeFullScreen, let w = window, w.styleMask.contains(.fullScreen) else { return }
        w.toggleFullScreen(nil)
    }
}

/// A label on a half of the side-by-side view.
struct Tag: View {
    var text: String
    var body: some View {
        Text(text).font(.callout.weight(.medium)).foregroundStyle(.white).lineLimit(1)
            .padding(.horizontal, 10).padding(.vertical, 5).background(.black.opacity(0.65), in: .capsule).padding(12)
    }
}

/// Two pictures in two halves that zoom and pan together.
struct ZoomPair: View {
    var a: CGImage
    var b: CGImage
    var labels: (String, String)
    @Binding var zoom: CGFloat
    @Binding var offset: CGSize
    /// The zoom at which one pixel of the picture is one pixel of the screen.
    @Binding var actual: CGFloat
    @State private var startZoom: CGFloat?
    @State private var startOffset: CGSize?

    var body: some View {
        GeometryReader { g in
            let half = CGSize(width: max(1, (g.size.width - 2) / 2), height: max(1, g.size.height))
            let fit = fitted(half)
            HStack(spacing: 2) {
                pane(a, labels.0, half)
                pane(b, labels.1, half)
            }
            .contentShape(Rectangle())
            .gesture(MagnifyGesture()
                .onChanged { v in
                    if startZoom == nil { startZoom = zoom }
                    zoom = min(max(1, (startZoom ?? 1) * v.magnification), max(4, actual * 4))
                    offset = clamp(offset, fit)
                }
                .onEnded { _ in startZoom = nil })
            .simultaneousGesture(DragGesture(minimumDistance: 2)
                .onChanged { v in
                    if startOffset == nil { startOffset = offset }
                    let s = startOffset ?? .zero
                    offset = clamp(CGSize(width: s.width + v.translation.width, height: s.height + v.translation.height), fit)
                }
                .onEnded { _ in startOffset = nil })
            .onTapGesture(count: 2) {
                withAnimation(.snappy) {
                    if zoom > 1.01 { zoom = 1; offset = .zero } else { zoom = max(2, actual) }
                }
            }
            .onChange(of: half, initial: true) {
                let backing = NSScreen.main?.backingScaleFactor ?? 2
                actual = max(0.01, CGFloat(a.width) / (fit.width * backing))
            }
        }
    }

    /// The size the picture takes in a half at zoom 1.
    private func fitted(_ half: CGSize) -> CGSize {
        let k = min(half.width / CGFloat(a.width), half.height / CGFloat(a.height))
        return CGSize(width: CGFloat(a.width) * k, height: CGFloat(a.height) * k)
    }

    private func clamp(_ o: CGSize, _ fit: CGSize) -> CGSize {
        let mx = max(0, (fit.width * zoom - fit.width) / 2), my = max(0, (fit.height * zoom - fit.height) / 2)
        return CGSize(width: min(max(o.width, -mx), mx), height: min(max(o.height, -my), my))
    }

    private func pane(_ img: CGImage, _ label: String, _ size: CGSize) -> some View {
        Image(decorative: img, scale: 1).resizable().interpolation(zoom >= actual * 1.5 ? .none : .high)
            .aspectRatio(contentMode: .fit)
            .frame(width: size.width, height: size.height)
            .scaleEffect(zoom)
            .offset(offset)
            .frame(width: size.width, height: size.height)
            .clipped()
            .overlay(alignment: .topLeading) { Tag(text: label) }
    }
}

/// A video picture without controls; the side-by-side view drives both players itself.
struct PlayerLayerView: NSViewRepresentable {
    var player: AVPlayer
    func makeNSView(context: Context) -> NSView {
        let v = NSView()
        let layer = AVPlayerLayer(player: player)
        layer.videoGravity = .resizeAspect
        layer.backgroundColor = NSColor.black.cgColor
        v.layer = layer
        v.wantsLayer = true
        return v
    }
    func updateNSView(_ v: NSView, context: Context) {
        if let l = v.layer as? AVPlayerLayer, l.player !== player { l.player = player }
    }
}

/// Plays a video's original part and its smaller sample side by side, started on the same clock tick so they
/// stay in step; or, for sound, one at a time, switching at the same moment.
@MainActor
final class PairPlayer: ObservableObject {
    @Published var playing = false
    /// Seconds into the sample.
    @Published var time = 0.0
    @Published var listenSmaller = false
    @Published private(set) var a: AVPlayer?
    @Published private(set) var b: AVPlayer?
    private(set) var length = 0.0
    private var start = 0.0
    private var observer: Any?
    private var sound: AVAudioPlayer?
    private var kind = ShrinkKind.file
    private var preview: ShrinkPreview?
    private var loaded = false

    func load(_ k: ShrinkKind, _ p: ShrinkPreview) {
        stop()
        kind = k
        preview = p
        start = p.start
        length = p.length
        // The first time, start where the preview's frames were taken: the middle of the sample.
        if !loaded { time = p.length / 2 }
        loaded = true
        time = min(time, max(0, length - 0.1))
        if k == .video, let o = p.original, let s = p.smaller {
            let pa = AVPlayer(url: URL(fileURLWithPath: o)), pb = AVPlayer(url: URL(fileURLWithPath: s))
            pb.isMuted = true
            for x in [pa, pb] {
                x.automaticallyWaitsToMinimizeStalling = false
                x.actionAtItemEnd = .pause
            }
            a = pa
            b = pb
            seek(to: time)
            observer = pb.addPeriodicTimeObserver(forInterval: CMTime(seconds: 0.1, preferredTimescale: 600), queue: .main) { [weak self] t in
                MainActor.assumeIsolated {
                    guard let self, self.playing else { return }
                    self.time = min(t.seconds, self.length)
                    if t.seconds >= self.length - 0.05 { self.pause(); self.seek(to: 0); self.play() }
                }
            }
        } else if k == .audio {
            loadSound()
        }
    }

    func seek(to t: Double) {
        time = t
        a?.seek(to: CMTime(seconds: start + t, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
        b?.seek(to: CMTime(seconds: t, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
        sound?.currentTime = t
    }

    func toggle() { playing ? pause() : play() }

    func play() {
        if kind == .video, let a, let b {
            if time >= length - 0.1 { seek(to: 0) }
            let host = CMClockGetTime(CMClockGetHostTimeClock()) + CMTime(seconds: 0.2, preferredTimescale: 600)
            a.setRate(1, time: CMTime(seconds: start + time, preferredTimescale: 600), atHostTime: host)
            b.setRate(1, time: CMTime(seconds: time, preferredTimescale: 600), atHostTime: host)
            playing = true
        } else if let sound {
            sound.play()
            playing = true
        }
    }

    func pause() {
        a?.pause()
        b?.pause()
        sound?.pause()
        if let b { time = min(max(0, b.currentTime().seconds), length) }
        playing = false
    }

    func stop() {
        pause()
        if let observer, let b { b.removeTimeObserver(observer) }
        observer = nil
        a = nil
        b = nil
        sound?.stop()
        sound = nil
    }

    func listen(smaller: Bool) {
        let was = playing, at = sound?.currentTime ?? 0
        sound?.stop()
        listenSmaller = smaller
        loadSound()
        sound?.currentTime = at
        if was { sound?.play() }
        playing = was
    }

    private func loadSound() {
        guard let p = preview, let path = listenSmaller ? p.smaller : p.original else { return }
        sound = try? AVAudioPlayer(contentsOf: URL(fileURLWithPath: path))
        sound?.prepareToPlay()
    }
}
