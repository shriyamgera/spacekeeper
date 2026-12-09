import SwiftUI
import SpaceSmithCore

struct SpaceSmithApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @StateObject private var model = AppModel(place)
    var body: some Scene {
        Window("SpaceSmith", id: "main") {
            MainView().environmentObject(model).frame(minWidth: 900, minHeight: 560)
                .task {
                    if let out = value("--snapshot") { await Snapshot.take(model, to: out) }
                    if let out = value("--demo") { await Demo.record(model, to: out) }
                }
        }
        .defaultSize(width: 1120, height: 720)
        .defaultLaunchBehavior(menuOnly ? .suppressed : .presented)
        .commands {
            CommandGroup(after: .newItem) {
                Button("Scan") { model.scan() }.keyboardShortcut("r").disabled(model.scanning)
            }
        }
        Settings { SettingsView().environmentObject(model) }
        MenuBarExtra(isInserted: Binding(get: { model.settings.menuBar },
                                         set: { on in
                                             guard on != model.settings.menuBar else { return }
                                             var s = model.settings
                                             s.menuBar = on
                                             model.saveSettings(s)
                                         })) {
            MenuPanel().environmentObject(model)
        } label: {
            MenuLabel(model: model)
        }
        .menuBarExtraStyle(.window)
    }
}

extension Safety {
    var color: Color {
        switch self {
        case .safe: .green
        case .review: .orange
        case .careful: .red
        case .lookOnly: .secondary
        }
    }
    var symbol: String {
        switch self {
        case .safe: "checkmark.circle.fill"
        case .review: "magnifyingglass.circle.fill"
        case .careful: "exclamationmark.triangle.fill"
        case .lookOnly: "eye.circle.fill"
        }
    }
}

extension Kind {
    var color: Color {
        switch self {
        case .cache: .blue
        case .leftover: .brown
        case .tools: .mint
        case .orphan: .orange
        case .installer: .purple
        case .duplicate: .teal
        case .similar: .cyan
        case .bigUnused: .indigo
        case .app: .pink
        case .lookOnly: .gray
        case .shrunk: .green
        }
    }
}

struct KindIcon: View {
    var kind: Kind
    var body: some View {
        Image(systemName: kind.symbol).font(.system(size: 15, weight: .medium)).foregroundStyle(.white)
            .frame(width: 32, height: 32).background(kind.color.gradient, in: .rect(cornerRadius: 8))
    }
}

extension View {
    func card() -> some View {
        padding(20).frame(maxWidth: .infinity, alignment: .leading)
            .background(.quaternary.opacity(0.4), in: .rect(cornerRadius: 14))
    }
}

func count(_ n: Int) -> String { n == 1 ? "1 item" : "\(n.formatted()) items" }

struct SafetyLabel: View {
    var safety: Safety
    var body: some View {
        Label { Text(safety.title) } icon: { Image(systemName: safety.symbol).foregroundStyle(safety.color) }
            .font(.callout).labelStyle(.titleAndIcon)
    }
}

struct MainView: View {
    @EnvironmentObject var model: AppModel
    var body: some View {
        NavigationSplitView {
            Sidebar().navigationSplitViewColumnWidth(min: 210, ideal: 240, max: 300)
        } detail: {
            // The reader gives the pages exactly the space the window has, so nothing on a page
            // can ask for more and push the window's contents out of view.
            GeometryReader { g in
                VStack(spacing: 0) {
                    if let n = model.notice { NoticeBar(text: n) }
                    Group {
                        switch model.page ?? .overview {
                        case .overview: Overview()
                        case .system: SystemDataPage()
                        case .map: SpaceMapPage()
                        case .shrink: ShrinkPage()
                        case .kind(let k): KindPage(kind: k).id(k)
                        case .history: HistoryPage()
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    if !model.ticked.isEmpty && model.page != .history && model.page != .shrink { ActionBar() }
                }
                .frame(width: g.size.width, height: g.size.height, alignment: .top)
            }
            .background(Color(nsColor: .windowBackgroundColor))
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    SettingsLink { Label("Settings", systemImage: "gearshape") }.help("Settings")
                }
            }
        }
        // The side-by-side view covers the whole window, sidebar and toolbar included.
        .overlay { if let c = model.compared { CompareView(item: c).id(c.id) } }
        .toolbar(model.comparing == nil ? .automatic : .hidden, for: .windowToolbar)
        // With the menu bar on, closing the window leaves only the menu bar, without a Dock icon.
        .onAppear { NSApp.setActivationPolicy(.regular) }
        .onDisappear { if model.settings.menuBar { NSApp.setActivationPolicy(.accessory) } }
    }
}

struct Sidebar: View {
    @EnvironmentObject var model: AppModel
    var body: some View {
        List(selection: $model.page) {
            Label("Overview", systemImage: "internaldrive").tag(Page.overview)
            Label("Space map", systemImage: "square.grid.3x3.square").tag(Page.map)
            HStack {
                Label("System Data", systemImage: "cylinder.split.1x2")
                Spacer(minLength: 4)
                if model.scanned {
                    Text(sizeText(model.system.reduce(0) { $0 + $1.bytes })).font(.caption).monospacedDigit().foregroundStyle(.secondary)
                }
            }
            .tag(Page.system)
            Section("Make smaller") {
                HStack {
                    Label("Shrink files", systemImage: "arrow.down.right.and.arrow.up.left")
                    Spacer(minLength: 4)
                    if model.shrinkLooking { ProgressView().controlSize(.mini) }
                    else if !model.shrinkItems.isEmpty {
                        Text(sizeText(model.saving(model.shrinkItems))).font(.caption).monospacedDigit().foregroundStyle(.secondary)
                    }
                }
                .tag(Page.shrink)
            }
            Section("Found") {
                ForEach(Kind.pages, id: \.self) { k in
                    HStack {
                        Label { Text(k.title) } icon: { Image(systemName: k.symbol).foregroundStyle(k.color) }
                        Spacer(minLength: 4)
                        if model.scanned && !model.items(k).isEmpty {
                            Text(sizeText(model.bytes(k))).font(.caption).monospacedDigit().foregroundStyle(.secondary)
                        }
                    }
                    .tag(Page.kind(k))
                }
            }
            Section("Cleared") {
                HStack {
                    Label("Trash history", systemImage: "trash")
                    Spacer(minLength: 4)
                    if !model.inTrash.isEmpty {
                        Text(sizeText(model.inTrashBytes)).font(.caption).monospacedDigit().foregroundStyle(.secondary)
                    }
                }
                .tag(Page.history)
            }
        }
    }
}

struct NoticeBar: View {
    @EnvironmentObject var model: AppModel
    var text: String
    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "info.circle").foregroundStyle(.secondary)
            // No fixedSize here: in a narrow trial layout it made this bar thousands of points tall.
            Text(text).lineLimit(4).frame(maxWidth: .infinity, alignment: .leading)
            if model.offerTrash && model.page != .history {
                Button("Open Trash history") { model.page = .history }
            }
            Button { model.notice = nil } label: { Image(systemName: "xmark") }
                .buttonStyle(.borderless).accessibilityLabel("Close message")
        }
        .padding(.horizontal, 20).padding(.vertical, 10)
        .background(.quaternary.opacity(0.4))
        Divider()
    }
}

// MARK: Overview

struct Overview: View {
    @EnvironmentObject var model: AppModel
    @State private var goal = 10

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 12) {
                    HStack(alignment: .firstTextBaseline) {
                        Text("\(sizeText(model.space.free)) free").font(.system(size: 30, weight: .semibold)).monospacedDigit()
                        Spacer()
                        Text("of \(sizeText(model.space.total))").foregroundStyle(.secondary).monospacedDigit()
                    }
                    SpaceBar(total: model.space.total, free: model.space.free, canClear: model.canClear)
                    HStack(spacing: 18) {
                        key(.secondary, "In use", model.space.total - model.space.free - min(model.canClear, model.space.total - model.space.free))
                        if model.canClear > 0 { key(.accentColor, "Could be cleared", model.canClear) }
                    }
                    .font(.callout)
                }
                .card()
                if model.scanning {
                    ScanProgress().card()
                    // What has been found so far, while the scan goes on.
                    if !model.findings.isEmpty { results }
                } else if model.scanned { results } else { start.card() }
            }
            .padding(24).frame(maxWidth: 780).frame(maxWidth: .infinity)
        }
        .navigationTitle("Overview")
    }

    private func key(_ c: Color, _ name: String, _ b: Int64) -> some View {
        HStack(spacing: 6) {
            RoundedRectangle(cornerRadius: 2).fill(c).frame(width: 10, height: 10)
            Text("\(name): \(sizeText(b))").monospacedDigit()
        }
    }

    private var start: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("See what is taking space").font(.title2).fontWeight(.semibold)
            VStack(alignment: .leading, spacing: 12) {
                promise("eye", "A scan only looks. Nothing moves until you say so.")
                promise("trash", "Everything goes to the Trash first, and you can put it back.")
                promise("wifi.slash", "macOS blocks SpaceSmith from the internet, so nothing about your files can leave this Mac.")
            }
            Button("Scan this Mac") { model.scan() }.buttonStyle(.borderedProminent).controlSize(.large)
        }
    }

    private func promise(_ symbol: String, _ text: String) -> some View {
        Label { Text(text).fixedSize(horizontal: false, vertical: true) } icon: {
            Image(systemName: symbol).foregroundStyle(.secondary).frame(width: 22)
        }
    }

    @ViewBuilder private var results: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(model.canClear == 0 ? "Nothing left to clear" : "\(sizeText(model.canClear)) could be cleared")
                        .font(.title2).fontWeight(.semibold)
                    Text(model.canClear == 0 ? "This Mac is tidy."
                         : model.safeBytes == 0 ? "None of it is marked Safe, so look through it yourself."
                         : "\(sizeText(model.safeBytes)) of it is marked Safe.")
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("Scan again") { model.scan() }
            }
            if model.canClear > 0 {
                HStack(spacing: 10) {
                    Text("I need")
                    Picker("Space needed", selection: $goal) {
                        ForEach([2, 5, 10, 20, 50, 100], id: \.self) { Text("\($0) GB").tag($0) }
                    }
                    .labelsHidden().fixedSize()
                    Button("Tick the best choices") { model.pick(gigabytes: goal) }
                }
            }
        }
        .card()
        let kinds = Kind.pages.filter { !model.items($0).isEmpty }
        if !kinds.isEmpty {
            VStack(spacing: 0) {
                ForEach(kinds, id: \.self) { k in
                    Button { model.page = .kind(k) } label: { row(k) }.buttonStyle(.plain)
                    if k != kinds.last { Divider().padding(.leading, 46) }
                }
            }
            .padding(.vertical, -10).card()
        }
    }

    private func row(_ k: Kind) -> some View {
        HStack(spacing: 14) {
            KindIcon(kind: k)
            VStack(alignment: .leading, spacing: 2) {
                Text(k.title).fontWeight(.medium)
                Text(k.blurb).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 20)
            VStack(alignment: .trailing, spacing: 2) {
                Text(sizeText(model.bytes(k))).monospacedDigit()
                Text(count(model.items(k).count)).font(.callout).foregroundStyle(.secondary)
            }
            Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
        }
        .padding(.vertical, 12).contentShape(Rectangle())
    }
}

struct ScanProgress: View {
    @EnvironmentObject var model: AppModel
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                ProgressView().controlSize(.small)
                Text(model.progress.stage).lineLimit(1)
                Spacer()
                Button("Stop") { model.stop() }
            }
            Text("\(model.progress.files.formatted()) files looked at, \(sizeText(model.progress.foundBytes)) found so far")
                .font(.callout).monospacedDigit().foregroundStyle(.secondary)
        }
    }
}

struct SpaceBar: View {
    var total: Int64, free: Int64, canClear: Int64
    var body: some View {
        GeometryReader { g in
            let used = CGFloat(total - free) / CGFloat(max(total, 1)) * g.size.width
            let clear = min(used, CGFloat(canClear) / CGFloat(max(total, 1)) * g.size.width)
            ZStack(alignment: .leading) {
                Rectangle().fill(.quaternary)
                Rectangle().fill(.secondary).frame(width: used)
                // At least a sliver, so a small amount can still be seen.
                if canClear > 0 { Rectangle().fill(Color.accentColor).frame(width: max(clear, 3)).offset(x: used - max(clear, 3)) }
            }
        }
        .frame(height: 18).clipShape(RoundedRectangle(cornerRadius: 5))
        .accessibilityElement()
        .accessibilityLabel("\(sizeText(total - free)) in use, \(sizeText(canClear)) of it could be cleared, \(sizeText(free)) free")
    }
}

// MARK: One kind

struct KindPage: View {
    @EnvironmentObject var model: AppModel
    var kind: Kind
    @State private var search = ""
    @State private var width: CGFloat = 600

    private var shown: [Finding] {
        let all = model.items(kind)
        return search.isEmpty ? all : all.filter { $0.path.localizedCaseInsensitiveContains(search) || model.title($0).localizedCaseInsensitiveContains(search) }
    }
    private var canTick: Bool { kind != .lookOnly }

    var body: some View {
        let shown = shown
        Group {
            if model.items(kind).isEmpty { empty } else {
                HStack(spacing: 0) {
                    VStack(spacing: 0) {
                        top(shown)
                        Divider()
                        if shown.isEmpty {
                            ContentUnavailableView.search(text: search).frame(maxWidth: .infinity, maxHeight: .infinity)
                        } else {
                            List(selection: $model.focused) {
                                ForEach(shown) { f in FindingRow(f: f, canTick: canTick, roomy: width > 470).tag(f.id) }
                            }
                            .listStyle(.inset)
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .onGeometryChange(for: CGFloat.self, of: { $0.size.width }, action: { width = $0 })
                    if let f = model.focus, f.kind == kind {
                        Divider()
                        Inspector(f: f).frame(width: 280)
                    }
                }
                .searchable(text: $search, placement: .toolbar, prompt: "Search")
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .navigationTitle(kind.title)
        .navigationSubtitle(shown.isEmpty ? "" : "\(count(shown.count)), \(sizeText(shown.reduce(0) { $0 + $1.bytes }))")
        .onAppear(perform: focusFirst)
        .onChange(of: shown.count) { focusFirst() }
    }

    /// Keeps the details panel filled, also after the item it showed has been cleared.
    private func focusFirst() {
        if !shown.contains(where: { $0.id == model.focused }) { model.focused = shown.first?.id }
    }

    private func top(_ shown: [Finding]) -> some View {
        HStack(spacing: 16) {
            Text(kind.blurb).font(.callout).foregroundStyle(.secondary).lineLimit(3).frame(maxWidth: .infinity, alignment: .leading)
            if canTick && !shown.isEmpty {
                let all = shown.allSatisfy { model.ticked.contains($0.id) }
                Button(all ? "Untick all" : "Tick all") { model.tick(shown, !all) }.fixedSize()
            }
        }
        .padding(.horizontal, 20).padding(.vertical, 12)
    }

    @ViewBuilder private var empty: some View {
        if model.scanning {
            ScanProgress().frame(maxWidth: 420).padding(20)
        } else if model.scanned {
            ContentUnavailableView("Nothing here", systemImage: "checkmark.circle", description: Text("There is nothing to clear on this page."))
        } else {
            ContentUnavailableView {
                Label("Not scanned yet", systemImage: kind.symbol)
            } description: {
                Text(kind.blurb)
            } actions: {
                Button("Scan this Mac") { model.scan() }.buttonStyle(.borderedProminent)
            }
        }
    }
}

struct FindingRow: View {
    @EnvironmentObject var model: AppModel
    var f: Finding
    var canTick: Bool
    /// Wide enough for the safety words. In a narrow list only their symbol stays.
    var roomy: Bool
    var body: some View {
        HStack(spacing: 10) {
            if canTick {
                Toggle("Clear \(model.title(f))", isOn: Binding(get: { model.ticked.contains(f.id) }, set: { model.tick([f], $0) }))
                    .toggleStyle(.checkbox).labelsHidden()
            }
            Image(nsImage: model.icon(f)).resizable().frame(width: 28, height: 28)
            VStack(alignment: .leading, spacing: 1) {
                Text(model.title(f)).lineLimit(1).truncationMode(.middle)
                Text(model.whereabouts(f)).font(.callout).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if f.inCloud { Image(systemName: "icloud").foregroundStyle(.secondary).help("Also in iCloud") }
            if canTick {
                if roomy { SafetyLabel(safety: f.safety).frame(width: 105, alignment: .leading) } else {
                    Image(systemName: f.safety.symbol).foregroundStyle(f.safety.color).help(f.safety.title).accessibilityLabel(f.safety.title)
                }
            }
            Text(sizeText(f.bytes)).monospacedDigit().lineLimit(1).frame(width: 72, alignment: .trailing)
        }
        .padding(.vertical, 5)
    }
}

struct Inspector: View {
    @EnvironmentObject var model: AppModel
    var f: Finding

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack(alignment: .top, spacing: 12) {
                    Image(nsImage: model.icon(f)).resizable().frame(width: 40, height: 40)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(model.title(f)).font(.headline).textSelection(.enabled)
                        Text(model.whereabouts(f)).font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
                    }
                }
                VStack(alignment: .leading, spacing: 6) {
                    SafetyLabel(safety: f.safety)
                    Text("\(sizeText(f.bytes)), last used \(idleText(f.idleDays()))").font(.callout)
                }
                if let k = f.keeper, model.isPicture(f.path) { Compare(f: f, keeper: k) }
                block("Why it is here", f.why)
                if !f.getBack.isEmpty { block("If you need it again", f.getBack) }
                if f.inCloud { block("In iCloud", "Removing it here removes it from your other devices too.") }
                if f.kind != .lookOnly { likely }
                opinion
                VStack(alignment: .leading, spacing: 8) {
                    Button("Show in Finder") { model.show(f.path) }
                    if let k = f.keeper { Button("Show the copy that stays") { model.show(k) } }
                    if f.kind != .lookOnly { Button("Always keep this") { model.keep(f) } }
                }
            }
            .padding(20).frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func block(_ title: String, _ text: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.callout).fontWeight(.medium)
            Text(text).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
        }
    }

    private var likely: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text("Chance you want it gone").font(.callout).fontWeight(.medium)
                Spacer()
                Text(f.score, format: .percent.precision(.fractionLength(0))).font(.callout).monospacedDigit()
            }
            ProgressView(value: f.score)
            ForEach(Array(model.store.brain.reasons(f).enumerated()), id: \.offset) { _, r in
                Label(r.text, systemImage: r.up ? "arrow.up" : "arrow.down").font(.caption).foregroundStyle(.secondary)
            }
            Text(model.store.brain.lessons == 0 ? "A first guess. It learns from what you clear and keep."
                 : "Learned from \(model.store.brain.lessons) of your choices.").font(.caption).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private var opinion: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("On-device AI").font(.callout).fontWeight(.medium)
            switch model.opinions[f.id] {
            case nil:
                if let why = Adviser.problem {
                    Text(why).font(.callout).foregroundStyle(.secondary)
                } else {
                    Button("What is this, and what would deleting it affect?") { model.ask(f) }
                }
            case .thinking:
                HStack(spacing: 8) { ProgressView().controlSize(.small); Text("Thinking").font(.callout).foregroundStyle(.secondary) }
            case .failed(let why):
                Text(why).font(.callout).foregroundStyle(.secondary)
            case .note(let s):
                Text(s).font(.callout).fixedSize(horizontal: false, vertical: true)
            case .said(let o):
                Text(o.what).font(.callout).fixedSize(horizontal: false, vertical: true)
                Text(advice(o.advice)).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            switch model.impacts[f.id] {
            case .thinking?:
                if model.opinions[f.id] != .thinking {
                    HStack(spacing: 8) { ProgressView().controlSize(.small); Text("Thinking about what it would affect").font(.callout).foregroundStyle(.secondary) }
                }
            case .note(let s)?:
                Text("What deleting it might affect").font(.callout).fontWeight(.medium).padding(.top, 4)
                Text(s).font(.callout).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            case .failed(let why)?:
                Text(why).font(.callout).foregroundStyle(.secondary)
            default:
                EmptyView()
            }
            if model.opinions[f.id] != nil {
                Text("A guess from the name and folder only. It can be wrong: look at it yourself, the decision is yours.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func advice(_ a: Adviser.Opinion.Advice) -> String {
        switch a {
        case .clear: "You can probably get this again, so it may be fine to clear."
        case .keep: "This looks personal. Keep it unless you have another copy."
        case .check: "The name does not say enough. Open it and look first."
        }
    }
}

/// The photo and the copy that stays, side by side, so you can see the difference before you clear.
struct Compare: View {
    @EnvironmentObject var model: AppModel
    var f: Finding
    var keeper: String
    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            picture(f.path, "This one")
            picture(keeper, "Stays")
        }
    }
    private func picture(_ path: String, _ label: String) -> some View {
        VStack(spacing: 4) {
            Group {
                if let i = model.thumb(path, 400) {
                    Image(nsImage: i).resizable().scaledToFit()
                } else {
                    Image(systemName: "photo").font(.title).foregroundStyle(.tertiary)
                }
            }
            .frame(maxWidth: .infinity).frame(height: 110).background(.quaternary.opacity(0.4), in: .rect(cornerRadius: 6))
            .onTapGesture(count: 2) { NSWorkspace.shared.open(URL(fileURLWithPath: path)) }
            Text(label).font(.caption).foregroundStyle(.secondary)
        }
        .help("Double-click to open")
    }
}

// MARK: System Data

struct SystemDataPage: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        Group {
            if model.system.isEmpty {
                if model.scanning {
                    ScanProgress().frame(maxWidth: 420).padding(20).frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ContentUnavailableView {
                        Label("What is System Data?", systemImage: "cylinder.split.1x2")
                    } description: {
                        Text("Your Mac's storage settings use System Data for everything that is not an app, a document or a photo. Scan to see what it is made of.")
                    } actions: {
                        Button("Scan this Mac") { model.scan() }.buttonStyle(.borderedProminent)
                    }
                }
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        Text("Your Mac's storage settings use System Data for everything that is not an app, a document or a photo. "
                             + "These are the parts SpaceSmith can measure. macOS adds up its own total in a different way, so the numbers will not match exactly.")
                            .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        ForEach(model.system) { PartCard(part: $0) }
                    }
                    .padding(24).frame(maxWidth: 780).frame(maxWidth: .infinity)
                }
            }
        }
        .navigationTitle("System Data")
    }
}

struct PartCard: View {
    @EnvironmentObject var model: AppModel
    var part: SystemPart
    @State private var all = false

    private var clearable: [(kind: Kind, bytes: Int64)] {
        part.kinds.filter { $0 != .lookOnly }.map { ($0, model.share($0, in: part)) }.filter { $0.bytes > 0 }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 14) {
                Image(systemName: part.symbol).font(.system(size: 15, weight: .medium)).foregroundStyle(.secondary)
                    .frame(width: 32, height: 32).background(.quaternary.opacity(0.6), in: .rect(cornerRadius: 8))
                VStack(alignment: .leading, spacing: 3) {
                    Text(part.title).fontWeight(.medium)
                    Text(part.explain).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    if part.partly {
                        Text("macOS did not let SpaceSmith look inside some of it, so it may be bigger.").font(.caption).foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 12)
                Text(sizeText(part.bytes)).monospacedDigit()
            }
            HStack(spacing: 8) {
                handling
                Spacer()
                ForEach(clearable, id: \.kind) { c in
                    Button("\(c.kind.title): \(sizeText(c.bytes))") { model.page = .kind(c.kind) }
                        .help("What SpaceSmith found in this part. The page lists everything of this sort.")
                }
            }
            .padding(.leading, 46)
            if !part.children.isEmpty {
                let shown = all ? part.children : Array(part.children.prefix(3))
                VStack(alignment: .leading, spacing: 0) {
                    Text("Biggest folders inside").font(.caption).foregroundStyle(.secondary).padding(.bottom, 2)
                    ForEach(shown) { c in
                        ChildRow(part: c)
                        if c != shown.last { Divider() }
                    }
                    if part.children.count > 3 {
                        Button(all ? "Show fewer" : "Show \(part.children.count - 3) more") { all.toggle() }
                            .buttonStyle(.link).font(.callout).padding(.top, 4)
                    }
                }
                .padding(.leading, 46)
            }
        }
        .card()
    }

    @ViewBuilder private var handling: some View {
        switch part.handling {
        case .clearHere:
            Label(clearable.isEmpty ? "Nothing to clear here now" : "SpaceSmith can clear some of it", systemImage: clearable.isEmpty ? "checkmark.circle" : "checkmark.seal")
                .font(.callout).foregroundStyle(clearable.isEmpty ? Color.secondary : Color.green)
        case .insideApp:
            Label(clearable.isEmpty ? "Clear it inside the app it belongs to" : "The rest can only be cleared inside its app", systemImage: "arrow.up.forward.app")
                .font(.callout).foregroundStyle(.secondary)
        case .macOS:
            Label("macOS looks after this", systemImage: "gearshape").font(.callout).foregroundStyle(.secondary)
        }
    }
}

struct ChildRow: View {
    @EnvironmentObject var model: AppModel
    var part: SystemPart
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(model.appName(part.id).map { "\($0) (\(part.title))" } ?? part.title).lineLimit(1).truncationMode(.middle)
                }
                Spacer(minLength: 8)
                Text(sizeText(part.bytes)).monospacedDigit().foregroundStyle(.secondary)
                Button { model.show(part.id) } label: { Image(systemName: "magnifyingglass") }
                    .buttonStyle(.borderless).help("Show in Finder")
                if Adviser.problem == nil && model.opinions[part.id] == nil {
                    Button("What is this?") { model.describe(part) }.controlSize(.small)
                }
            }
            switch model.opinions[part.id] {
            case .thinking:
                HStack(spacing: 6) { ProgressView().controlSize(.mini); Text("Thinking").font(.caption).foregroundStyle(.secondary) }
            case .note(let s):
                Text(s + " (On-device AI, from the name only. It can be wrong.)").font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            case .failed(let why):
                Text(why).font(.caption).foregroundStyle(.secondary)
            default: EmptyView()
            }
        }
        .padding(.vertical, 6)
    }
}

struct ActionBar: View {
    @EnvironmentObject var model: AppModel
    @State private var sure = false
    var body: some View {
        Divider()
        HStack(spacing: 14) {
            if let w = model.working {
                ProgressView().controlSize(.small)
                Text(w)
            } else {
                Text("\(model.tickedItems.count) ticked, \(sizeText(model.tickedBytes))").monospacedDigit()
            }
            Spacer()
            Button("Untick all") { model.ticked = [] }
            Button("Move to Trash") { sure = true }.buttonStyle(.borderedProminent)
        }
        .disabled(model.working != nil || model.scanning)
        .padding(.horizontal, 20).padding(.vertical, 12).background(.bar)
        .confirmationDialog("Move \(count(model.tickedItems.count)) (\(sizeText(model.tickedBytes))) to the Trash?",
                            isPresented: $sure) {
            Button("Move to Trash") { model.moveTicked() }
            Button("Cancel", role: .cancel) {}
        } message: { Text(details) }
    }

    private var details: String {
        var s = "Look through what is ticked first. SpaceSmith's labels and the AI's notes are only suggestions and can be wrong; "
            + "what you delete is your decision. Things go to the Trash, and you can put them back from Trash history."
        let careful = model.tickedItems.filter { $0.safety == .careful }.count
        let cloud = model.tickedItems.filter(\.inCloud).count
        if careful > 0 { s += " \(careful) marked Be careful." }
        if cloud > 0 { s += " \(cloud) also in iCloud, so \(cloud == 1 ? "it goes" : "they go") from your other devices too." }
        return s
    }
}

// MARK: History

struct HistoryPage: View {
    @EnvironmentObject var model: AppModel
    @State private var doomed: [Moved] = []
    @State private var sure = false

    var body: some View {
        VStack(spacing: 0) {
            if model.history.isEmpty {
                ContentUnavailableView("Nothing cleared yet", systemImage: "trash",
                                       description: Text("Things you move to the Trash are listed here, so you can put them back or delete them for good."))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                top
                Divider()
                List(model.history.reversed()) { m in row(m) }.listStyle(.inset)
            }
        }
        .navigationTitle("Trash history")
        .onAppear { model.refreshHistory() }
        .confirmationDialog("Delete \(count(doomed.count)) (\(sizeText(doomed.reduce(0) { $0 + $1.item.bytes }))) for good?", isPresented: $sure) {
            Button("Delete for good", role: .destructive) { model.deleteForGood(doomed) }
            Button("Cancel", role: .cancel) {}
        } message: { Text("This cannot be undone. Look through the list first: SpaceSmith's labels are only suggestions, and what you delete is your decision. Other things in your Trash are not touched.") }
    }

    private var top: some View {
        HStack(spacing: 16) {
            VStack(alignment: .leading, spacing: 2) {
                Text(model.inTrash.isEmpty ? "Nothing is waiting in the Trash" : "\(sizeText(model.inTrashBytes)) waiting in the Trash").fontWeight(.medium)
                Text(model.inTrash.isEmpty ? "This is what SpaceSmith has cleared so far." : "The space comes back once it is deleted for good.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if let w = model.working {
                ProgressView().controlSize(.small)
                Text(w)
            } else if !model.inTrash.isEmpty {
                Button("Delete all for good") { ask(model.inTrash) }.buttonStyle(.borderedProminent)
            }
        }
        .padding(.horizontal, 20).padding(.vertical, 12).frame(minHeight: 60)
    }

    private func ask(_ items: [Moved]) {
        doomed = items
        sure = true
    }

    private func row(_ m: Moved) -> some View {
        HStack(spacing: 12) {
            Image(systemName: m.item.kind.symbol).foregroundStyle(m.item.kind.color).frame(width: 24)
            VStack(alignment: .leading, spacing: 1) {
                Text(model.title(m.item)).lineLimit(1).truncationMode(.middle)
                Text(model.whereabouts(m.item)).font(.callout).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            }
            Spacer(minLength: 12)
            VStack(alignment: .trailing, spacing: 1) {
                Text(sizeText(m.item.bytes)).monospacedDigit()
                Text(m.when.formatted(date: .abbreviated, time: .shortened) + (m.byItself ? ", daily check" : ""))
                    .font(.caption).foregroundStyle(.secondary)
            }
            Group {
                switch m.state {
                case .inTrash:
                    HStack {
                        Button("Put back") { model.putBack(m) }
                        Button("Delete") { ask([m]) }
                    }
                    .disabled(model.working != nil)
                case .putBack: Text("Back in its place").foregroundStyle(.secondary)
                case .deleted: Text("Deleted for good").foregroundStyle(.secondary)
                case .gone: Text("No longer in the Trash").foregroundStyle(.secondary)
                }
            }
            .frame(width: 165, alignment: .trailing)
        }
        .padding(.vertical, 5)
    }
}

// MARK: Settings

struct SettingsView: View {
    @EnvironmentObject var model: AppModel

    private func bind<T>(_ key: WritableKeyPath<Preferences, T>) -> Binding<T> {
        Binding(get: { model.settings[keyPath: key] }, set: { var s = model.settings; s[keyPath: key] = $0; model.saveSettings(s) })
    }

    var body: some View {
        Form {
            Section("Upkeep") {
                Toggle("Check once a day", isOn: bind(\.dailyCheck))
                Toggle(isOn: bind(\.autoClean)) {
                    Text("Clear old caches by itself")
                    Text("Only safe caches that nothing has used for 14 days. They wait in the Trash for 7 days, then are deleted for good.")
                }
                .disabled(!model.settings.dailyCheck)
            }
            Section("Menu bar") {
                Toggle(isOn: bind(\.menuBar)) {
                    Text("Show free space in the menu bar")
                    Text("Look through what is likely safe and clear it from there. Closing the window keeps it there.")
                }
                Toggle("Start in the menu bar when you log in", isOn: bind(\.openAtLogin)).disabled(!model.settings.menuBar)
                Picker("Warn me when free space is under", selection: bind(\.lowSpaceGB)) {
                    ForEach([5, 10, 15, 25, 50], id: \.self) { Text("\($0) GB").tag($0) }
                }
                .disabled(!model.settings.menuBar && !model.settings.dailyCheck)
            }
            Section("What to look for") {
                Picker("Big files are over", selection: bind(\.bigMB)) {
                    ForEach([10, 50, 100, 250, 500, 1000], id: \.self) { Text($0 < 1000 ? "\($0) MB" : "1 GB").tag($0) }
                }
                Picker("Not used means", selection: bind(\.unusedDays)) {
                    ForEach([30, 90, 180, 365, 730], id: \.self) { Text("\($0) days").tag($0) }
                }
                Picker("A project is quiet after", selection: bind(\.leftoverDays)) {
                    ForEach([14, 30, 60, 120, 365], id: \.self) { Text("\($0) days").tag($0) }
                }
            }
            Section("Folders to leave alone") {
                ForEach(model.settings.skip, id: \.self) { p in
                    line(p) { var s = model.settings; s.skip.removeAll { $0 == p }; model.saveSettings(s) }
                }
                Button("Add a folder") { addFolder() }
            }
            if !model.kept.isEmpty {
                Section("Things you always keep") {
                    ForEach(model.kept, id: \.self) { p in line(p) { model.unkeep(p) } }
                }
            }
            Section("What it has learned") {
                LabeledContent("Choices learned from", value: "\(model.store.brain.lessons)")
                Button("Forget what it learned") { model.forgetLearning() }.disabled(model.store.brain.lessons == 0)
            }
        }
        .formStyle(.grouped).frame(width: 520, height: 640)
    }

    private func line(_ p: String, remove: @escaping () -> Void) -> some View {
        HStack {
            Text(model.place.short(p)).lineLimit(1).truncationMode(.middle)
            Spacer()
            Button("Remove", action: remove)
        }
    }

    private func addFolder() {
        let o = NSOpenPanel()
        o.canChooseDirectories = true
        o.canChooseFiles = false
        o.prompt = "Leave alone"
        guard o.runModal() == .OK, let p = o.url?.path, !model.settings.skip.contains(p) else { return }
        var s = model.settings
        s.skip.append(p)
        model.saveSettings(s)
    }
}
