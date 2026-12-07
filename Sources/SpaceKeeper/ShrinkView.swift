import AppKit
import AVFoundation
import AVKit
import SwiftUI
import SpaceKeeperCore

// MARK: Model

extension AppModel {
    func level(_ i: ShrinkItem) -> ShrinkLevel { shrinkLevels[i.path] ?? i.levels[0] }
    private func key(_ i: ShrinkItem) -> String { i.path + "|" + level(i).rawValue }
    func previewState(_ i: ShrinkItem) -> PreviewState? { previews[key(i)] }
    var shrinkFocused: ShrinkItem? { shrinkItems.first { $0.id == shrinkFocus } }

    /// The preview's measured size when there is one; otherwise the guess from the file's format.
    func estimate(_ i: ShrinkItem) -> Int64 {
        if case .ready(let p)? = previews[key(i)] { return p.estimate }
        return i.guess
    }
    func saving(_ items: [ShrinkItem]) -> Int64 { items.reduce(0) { $0 + max(0, $1.bytes - estimate($1)) } }

    /// Takes a closer look at what the scan found, biggest first, off the main thread.
    func lookAtShrinkable(_ found: [ShrinkCandidate]) {
        shrinkItems = []
        shrinkTicked = []
        previews = [:]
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

    func makePreview(_ i: ShrinkItem) {
        let k = key(i), l = level(i)
        if case .making? = previews[k] { return }
        previews[k] = .making
        Task {
            do { previews[k] = .ready(try await Shrinker.preview(i, level: l)) }
            catch { previews[k] = .failed(error.localizedDescription) }
        }
    }

    /// Shrinks files one at a time. Each smaller copy is checked before it replaces anything.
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
                    let d = try await Shrinker.shrink(i, level: level(i), place: place, kept: store.kept)
                    store.history.append(d.moved)
                    history = store.history
                    mapShrunk(d, from: i)
                    shrinkItems.removeAll { $0.id == i.id }
                    shrinkTicked.remove(i.id)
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
                            ShrinkInspector(item: f).id(f.id).frame(width: 340)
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
            Text("Each smaller copy is checked before it replaces anything. A copy that does not look close enough to the original is thrown away and the original stays. Originals go to the Trash, so you can put any of them back.")
        }
    }

    private var top: some View {
        HStack(spacing: 12) {
            Text("Saved again in a newer format, or packed by macOS. You see a preview before anything changes, and the originals wait in the Trash.")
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

// MARK: Preview

struct ShrinkInspector: View {
    @EnvironmentObject var model: AppModel
    var item: ShrinkItem

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(item.name).font(.headline).lineLimit(2)
                    Text(model.place.short(item.folder)).font(.callout).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                    Text(item.detail).font(.callout).foregroundStyle(.secondary)
                }
                Text(item.kind.how).font(.callout).fixedSize(horizontal: false, vertical: true)
                if item.levels.count > 1 {
                    Picker("Quality", selection: Binding(get: { model.level(item) }, set: { model.shrinkLevels[item.path] = $0 })) {
                        ForEach(item.levels, id: \.self) { Text(item.levelTitle($0)).tag($0) }
                    }
                    .pickerStyle(.segmented).labelsHidden()
                }
                switch model.previewState(item) {
                case nil:
                    Button("Make a preview") { model.makePreview(item) }.buttonStyle(.borderedProminent)
                    Text(item.kind == .file ? "Measures how well it packs. Your file is not changed."
                                            : "Makes a short sample both ways. Your file is not changed.")
                        .font(.caption).foregroundStyle(.secondary)
                case .making?:
                    HStack(spacing: 8) { ProgressView().controlSize(.small); Text("Making a preview").foregroundStyle(.secondary) }
                case .failed(let why)?:
                    Text(why).foregroundStyle(.secondary)
                    Button("Try again") { model.previews = model.previews.filter { !$0.key.hasPrefix(item.path + "|") }; model.makePreview(item) }
                case .ready(let p)?:
                    PreviewPane(item: item, preview: p)
                    numbers(p)
                    let good = p.match.map { $0 >= Shrinker.minMatch } ?? true
                    Button("Make this file smaller") { model.shrink([item]) }
                        .buttonStyle(.borderedProminent).disabled(!good || model.shrinking != nil)
                    Text(good ? "The original goes to the Trash. Put it back from Trash history at any time."
                              : "The picture changes too much, so SpaceKeeper will not make this one smaller.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(16)
        }
    }

    @ViewBuilder private func numbers(_ p: ShrinkPreview) -> some View {
        let save = max(0, item.bytes - p.estimate)
        VStack(alignment: .leading, spacing: 6) {
            LabeledContent("Now", value: sizeText(item.bytes))
            LabeledContent("After", value: "about " + sizeText(p.estimate))
            LabeledContent("Saves", value: "about \(sizeText(save)) (\(Int(Double(save) / Double(max(item.bytes, 1)) * 100))%)")
            if let m = p.match {
                LabeledContent("Picture match", value: String(format: "%.3f", m) + " (1 is identical)")
                Text(m >= 0.98 ? "Looks the same." : m >= Shrinker.minMatch ? "Very close. Compare the two above." : "Visibly different.")
                    .font(.callout).foregroundStyle(m >= Shrinker.minMatch ? Color.secondary : Color.red)
            } else if item.kind == .audio {
                Text(p.exact ? "Exactly the same sound: every sample matches." : "AAC at 256 kbit/s. Most people hear no difference; it is not lossless.")
                    .font(.callout).foregroundStyle(.secondary)
            } else if item.kind == .file {
                Text("Exactly the same bytes. Apps open it as usual.").font(.callout).foregroundStyle(.secondary)
            }
            if item.kind == .video || item.kind == .audio {
                Text("The whole file is estimated from the sample.").font(.caption).foregroundStyle(.tertiary)
            }
        }
        .monospacedDigit()
    }
}

/// The original and the smaller copy, side by side for pictures and video frames, and to play in turn.
struct PreviewPane: View {
    var item: ShrinkItem
    var preview: ShrinkPreview
    @State private var zoom = false
    @State private var side = 0
    @StateObject private var player = Player()

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let (a, b) = preview.frames {
                HStack(spacing: 6) {
                    frame(a, "Original")
                    frame(b, "Smaller")
                }
                Toggle("Look closely (middle, full size)", isOn: $zoom).toggleStyle(.checkbox).font(.callout)
            }
            if item.kind == .video || item.kind == .audio {
                Picker("Play", selection: $side) {
                    Text("Original").tag(0)
                    Text("Smaller").tag(1)
                }
                .pickerStyle(.segmented).labelsHidden()
                .onChange(of: side) { player.swap(to: side == 1) }
                if item.kind == .video, let p = player.video {
                    PlayerView(player: p).frame(height: 170).clipShape(.rect(cornerRadius: 6))
                }
                Button(player.playing ? "Pause" : "Play") { player.toggle() }
            }
        }
        .onAppear { player.load(item.kind, preview) }
        .onDisappear { player.stop() }
    }

    private func frame(_ img: CGImage, _ label: String) -> some View {
        let shown: CGImage = {
            guard zoom else { return img }
            let s = min(320, img.width, img.height)
            return img.cropping(to: CGRect(x: (img.width - s) / 2, y: (img.height - s) / 2, width: s, height: s)) ?? img
        }()
        return VStack(spacing: 3) {
            Image(decorative: shown, scale: 1).resizable().interpolation(zoom ? .none : .medium).aspectRatio(contentMode: .fit)
                .frame(maxWidth: .infinity, maxHeight: 130).clipShape(.rect(cornerRadius: 5))
            Text(label).font(.caption).foregroundStyle(.secondary)
        }
    }
}

/// AVKit's own player view. SwiftUI's VideoPlayer could not find AVKit when built without Xcode.
struct PlayerView: NSViewRepresentable {
    var player: AVPlayer
    func makeNSView(context: Context) -> AVPlayerView {
        let v = AVPlayerView()
        v.controlsStyle = .inline
        v.player = player
        return v
    }
    func updateNSView(_ v: AVPlayerView, context: Context) { if v.player !== player { v.player = player } }
}

/// Plays the original part and the smaller sample in turn, from the same moment.
@MainActor
final class Player: ObservableObject {
    @Published var playing = false
    @Published var video: AVPlayer?
    private var sound: AVAudioPlayer?
    private var kind = ShrinkKind.file
    private var preview: ShrinkPreview?
    private var onSmaller = false

    func load(_ k: ShrinkKind, _ p: ShrinkPreview) {
        kind = k
        preview = p
        swap(to: false)
    }

    /// Switches between the two, keeping the place.
    func swap(to smaller: Bool) {
        guard let p = preview else { return }
        let was = playing
        let at = position()
        stop()
        onSmaller = smaller
        if kind == .video, let o = p.original, let s = p.smaller {
            let v = AVPlayer(url: URL(fileURLWithPath: smaller ? s : o))
            v.seek(to: CMTime(seconds: smaller ? at : p.start + at, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
            video = v
        } else if kind == .audio, let path = smaller ? p.smaller : p.original {
            sound = try? AVAudioPlayer(contentsOf: URL(fileURLWithPath: path))
            sound?.currentTime = at
        }
        if was { toggle() }
    }

    /// Seconds into the sample.
    private func position() -> Double {
        if let v = video { return max(0, v.currentTime().seconds - (onSmaller ? 0 : preview?.start ?? 0)) }
        return sound?.currentTime ?? 0
    }

    func toggle() {
        if playing {
            video?.pause()
            sound?.pause()
            playing = false
        } else {
            video?.play()
            sound?.play()
            playing = video != nil || sound != nil
        }
    }

    func stop() {
        video?.pause()
        sound?.stop()
        playing = false
    }
}
