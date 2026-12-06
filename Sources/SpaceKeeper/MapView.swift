import SwiftUI
import SpaceKeeperCore

/// How the boxes are coloured.
enum MapColors: String, CaseIterable, Identifiable {
    case type = "By type", verdict = "AI verdict", age = "By age"
    var id: String { rawValue }
}

/// Colours from the data-viz reference palette: the categorical order for kinds, the fixed status
/// colours for verdicts, and one blue ramp for age. Each has its own steps for dark mode.
enum Palette {
    static func hex(_ v: UInt32) -> Color { Color(red: Double(v >> 16 & 255) / 255, green: Double(v >> 8 & 255) / 255, blue: Double(v & 255) / 255) }
    static func light(_ v: UInt32) -> Bool {
        let r = Double(v >> 16 & 255) / 255, g = Double(v >> 8 & 255) / 255, b = Double(v & 255) / 255
        return 0.2126 * r + 0.7152 * g + 0.0722 * b > 0.55
    }

    static func kind(_ k: FileKind, dark: Bool) -> UInt32 {
        switch k {
        case .video: dark ? 0x338ced : 0x257de0
        case .apps: dark ? 0xe76624 : 0xf47230
        case .photos: dark ? 0x00a888 : 0x00b894
        case .rebuildable: dark ? 0xd28e05 : 0xf2a600
        case .audio: dark ? 0xe24d8b : 0xee7fac
        case .documents: dark ? 0x0aac23 : 0x008a17
        case .code: dark ? 0x9887ef : 0x6a4ce2
        case .archives: dark ? 0xeb6263 : 0xec4647
        case .other: dark ? 0x5e5e5e : 0xb4b4b4
        case .system: dark ? 0x454545 : 0x8a8a8a
        case .free: dark ? 0x2a2a2a : 0xeeeeee
        }
    }

    static func verdict(_ v: AppModel.Verdict, dark: Bool) -> UInt32 {
        switch v {
        case .safe: 0x0aac23
        case .review: 0xfbb315
        case .careful: 0xdc3c3d
        case .none: dark ? 0x4a4a4a : 0xcfcfcf
        case .system: dark ? 0x333333 : 0x9a9a9a
        }
    }

    static let ages: [(days: Int, title: String)] = [(30, "Changed this month"), (182, "In the last 6 months"), (365, "In the last year"),
                                                      (1095, "1 to 3 years ago"), (.max, "Over 3 years ago")]
    static func age(_ bucket: Int, dark: Bool) -> UInt32 {
        (dark ? [0x1757ac, 0x2370cd, 0x338ced, 0x6aabf1, 0x9dc8f7] : [0x84b9f3, 0x519ced, 0x257de0, 0x1b64be, 0x0f4a96])[bucket]
    }
    static func bucket(_ n: MapNode, now: Double) -> Int {
        let days = Int((now - n.newest) / 86400)
        return ages.firstIndex { days < $0.days } ?? 4
    }
}

struct SpaceMapPage: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.colorScheme) private var scheme
    /// The boxes as last drawn, for pointing and clicking. Filled while drawing, so it always matches the picture.
    @State private var drawn = Drawn()
    final class Drawn { var cells: [MapCell] = [] }
    @State private var hovered: MapNode?
    @State private var point = CGPoint.zero
    @State private var spotlight: AnyHashable?
    @State private var question = ""

    private var dark: Bool { scheme == .dark }
    private var colors: MapColors { model.mapColors }
    private let now = Date().timeIntervalSince1970

    var body: some View {
        Group {
            if let root = model.mapRoot {
                HStack(spacing: 0) {
                    VStack(spacing: 0) {
                        topBar(root)
                        if model.scanning { scanStrip }
                        askBar
                        Divider()
                        canvas(root).padding(8)
                        legend(root)
                    }
                    Divider()
                    MapInspector(node: model.mapPick ?? root).frame(width: 290)
                }
            } else if model.scanning {
                ScanProgress().frame(maxWidth: 420).padding(20).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ContentUnavailableView {
                    Label("Space map", systemImage: "square.grid.3x3.square")
                } description: {
                    Text("A map of everything on this Mac, drawn as boxes sized by the space they take. Scan to draw it.")
                } actions: {
                    Button("Scan this Mac") { model.scan() }.buttonStyle(.borderedProminent)
                }
            }
        }
        .navigationTitle("Space map")
    }

    // MARK: Bars

    private func topBar(_ root: MapNode) -> some View {
        HStack(spacing: 4) {
            Button { model.zoom(root.parent) } label: { Image(systemName: "chevron.up") }
                .disabled(root.parent == nil).help("Up one folder").keyboardShortcut(.upArrow, modifiers: .command)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 2) {
                    ForEach(root.trail) { n in
                        if n !== root.trail.first { Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.tertiary) }
                        Button(n.name) { model.zoom(n) }.buttonStyle(.borderless).fontWeight(n === root ? .semibold : .regular)
                            .foregroundStyle(n === root ? .primary : .secondary)
                    }
                }
            }
            .layoutPriority(1)
            Text(sizeText(root.bytes)).monospacedDigit().foregroundStyle(.secondary).fixedSize()
            ViewThatFits(in: .horizontal) {
                Picker("Colour", selection: $model.mapColors) {
                    ForEach(MapColors.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented).labelsHidden().fixedSize()
                Picker("Colour", selection: $model.mapColors) {
                    ForEach(MapColors.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.menu).labelsHidden().fixedSize()
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
    }

    /// While a scan runs, the map fills in as folders are measured.
    private var scanStrip: some View {
        HStack(spacing: 10) {
            ProgressView().controlSize(.small)
            Text(model.progress.stage).lineLimit(1)
            Text("\(model.progress.files.formatted()) files").monospacedDigit().foregroundStyle(.secondary).lineLimit(1)
            Spacer(minLength: 8)
            Text("The map fills in as it goes").font(.callout).foregroundStyle(.secondary).lineLimit(1)
            Button("Stop") { model.stop() }.controlSize(.small)
        }
        .padding(.horizontal, 12).padding(.vertical, 6).background(.quaternary.opacity(0.5))
    }

    private var askBar: some View {
        HStack(spacing: 8) {
            Image(systemName: "sparkle.magnifyingglass").foregroundStyle(.secondary)
            TextField("Ask the on-device AI, such as: old videos over 1 GB", text: $question)
                .textFieldStyle(.plain).onSubmit { model.askMap(question) }
            if model.asking {
                ProgressView().controlSize(.small)
            } else if !model.mapQuery.isEmpty || model.askNote != nil {
                Button("Clear") { question = ""; model.clearQuery() }.controlSize(.small)
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 7)
        .background(.quaternary.opacity(0.35))
        .overlay(alignment: .bottomLeading) { EmptyView() }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if let note = model.askNote {
                Text(note).font(.caption).foregroundStyle(.secondary).padding(.horizontal, 12).padding(.vertical, 5)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else if !model.mapQuery.isEmpty {
                let total = model.mapMatches.reduce(0) { $0 + $1.bytes }
                Text("Showing \(model.mapQuery.words): \(count(model.mapMatches.count)), \(sizeText(total)). Everything else is faded.")
                    .font(.caption).foregroundStyle(.secondary).padding(.horizontal, 12).padding(.vertical, 5)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    // MARK: The map

    private func fill(_ n: MapNode) -> UInt32 {
        switch colors {
        case .type: Palette.kind(n.kind, dark: dark)
        case .verdict: Palette.verdict(model.verdict(n), dark: dark)
        case .age: n.kind == .system || n.kind == .free ? Palette.kind(n.kind, dark: dark) : Palette.age(Palette.bucket(n, now: now), dark: dark)
        }
    }

    private func key(_ n: MapNode) -> AnyHashable {
        switch colors {
        case .type: AnyHashable(n.kind)
        case .verdict: AnyHashable("\(model.verdict(n))")
        case .age: AnyHashable(n.kind == .system || n.kind == .free ? 99 : Palette.bucket(n, now: now))
        }
    }

    private func faded(_ n: MapNode) -> Bool {
        if !model.mapQuery.isEmpty && !model.mapMatches.contains(where: { $0 === n }) { return true }
        if let s = spotlight, key(n) != s { return true }
        return false
    }

    private func canvas(_ root: MapNode) -> some View {
        GeometryReader { g in
            Canvas { ctx, size in
                let cells = MapLayout.cells(root, in: CGRect(origin: .zero, size: size))
                drawn.cells = cells
                for cell in cells {
                    let shape = Path(roundedRect: cell.rect, cornerRadius: cell.frame ? 4 : 3)
                    if cell.frame {
                        ctx.fill(shape, with: .color(dark ? .white.opacity(0.05 + 0.03 * Double(cell.depth)) : .black.opacity(0.04 + 0.025 * Double(cell.depth))))
                        if cell.rect.width > 70 {
                            let head = CGRect(x: cell.rect.minX + 5, y: cell.rect.minY + 2, width: cell.rect.width - 10, height: MapLayout.header - 3)
                            ctx.draw(Text("\(cell.node.name)  \(sizeText(cell.node.bytes))").font(.system(size: 10.5, weight: .medium)).foregroundColor(.primary.opacity(0.75)),
                                     in: head)
                        }
                    } else {
                        let v = fill(cell.node)
                        ctx.fill(shape, with: .color(Palette.hex(v).opacity(faded(cell.node) ? 0.16 : 1)))
                        if cell.rect.width > 56 && cell.rect.height > 30 && !faded(cell.node) {
                            let ink: Color = Palette.light(v) ? .black.opacity(0.85) : .white
                            ctx.draw(Text("\(cell.node.name)\n\(sizeText(cell.node.bytes))").font(.system(size: 10.5)).foregroundColor(ink),
                                     in: cell.rect.insetBy(dx: 5, dy: 4))
                        }
                    }
                    if cell.node === model.mapPick {
                        ctx.stroke(shape, with: .color(.accentColor), lineWidth: 3)
                    } else if cell.node === hovered {
                        ctx.stroke(shape, with: .color(.primary.opacity(0.8)), lineWidth: 2)
                    }
                }
            }
            .contentShape(Rectangle())
            .onContinuousHover { phase in
                if case .active(let p) = phase {
                    point = p
                    hovered = MapLayout.hit(drawn.cells, p)?.node
                } else { hovered = nil }
            }
            .gesture(SpatialTapGesture(count: 2).onEnded { e in
                if let n = MapLayout.hit(drawn.cells, e.location)?.node { model.zoom(n) }
            }.exclusively(before: SpatialTapGesture().onEnded { e in
                model.mapPick = MapLayout.hit(drawn.cells, e.location)?.node
            }))
            .contextMenu { if let n = hovered { MapMenu(node: n) } }
            .overlay(alignment: .topLeading) { tooltip(in: g.size) }
        }
        .accessibilityElement()
        .accessibilityLabel("Space map of \(root.name), \(sizeText(root.bytes)). The panel on the right lists the biggest items.")
    }


    @ViewBuilder private func tooltip(in size: CGSize) -> some View {
        if let n = hovered {
            let f = model.finding(for: n)
            VStack(alignment: .leading, spacing: 3) {
                Text(n.name).fontWeight(.semibold).lineLimit(1)
                Text("\(sizeText(n.bytes)) · \(n.kind.title)" + (n.files > 1 ? " · \(n.files.formatted()) files" : "")).monospacedDigit()
                if n.newest > 0 { Text("Last changed \(idleText(Int((now - n.newest) / 86400)))").foregroundStyle(.secondary) }
                if let f {
                    Label("\(f.safety.title): \(f.kind.title)", systemImage: f.safety.symbol).foregroundStyle(f.safety.color)
                } else if model.clearableBytes(n) > 0 {
                    Text("SpaceKeeper can clear \(sizeText(model.clearableBytes(n))) in here").foregroundStyle(.secondary)
                }
                if n.canOpen { Text("Double-click to open").font(.caption).foregroundStyle(.tertiary) }
            }
            .font(.callout).padding(8).frame(maxWidth: 280, alignment: .leading)
            .background(.regularMaterial, in: .rect(cornerRadius: 8))
            .shadow(radius: 4, y: 2)
            .offset(x: min(point.x + 16, max(size.width - 290, 0)), y: min(point.y + 16, max(size.height - 120, 0)))
            .allowsHitTesting(false)
        }
    }

    // MARK: Legend

    private func legend(_ root: MapNode) -> some View {
        let items: [(key: AnyHashable, color: UInt32, title: String, bytes: Int64?)] = {
            var mix: [AnyHashable: Int64] = [:]
            func leaves(_ x: MapNode) { if x.children.isEmpty { mix[key(x), default: 0] += x.bytes } else { x.children.forEach(leaves) } }
            leaves(root)
            switch colors {
            case .type:
                return FileKind.allCases.filter { mix[AnyHashable($0)] != nil && $0 != .free }.map { (AnyHashable($0), Palette.kind($0, dark: dark), $0.title, mix[AnyHashable($0)]) }
            case .verdict:
                let all: [(AppModel.Verdict, String)] = [(.safe, "Safe to clear"), (.review, "Check first"), (.careful, "Be careful"), (.none, "Not suggested"), (.system, "macOS and free")]
                return all.map { (AnyHashable("\($0.0)"), Palette.verdict($0.0, dark: dark), $0.1, mix[AnyHashable("\($0.0)")]) }
            case .age:
                return Palette.ages.indices.map { (AnyHashable($0), Palette.age($0, dark: dark), Palette.ages[$0].title, mix[AnyHashable($0)]) }
            }
        }()
        return Flow(spacing: 14, rowSpacing: 6) {
                ForEach(items, id: \.key) { i in
                    HStack(spacing: 5) {
                        RoundedRectangle(cornerRadius: 3).fill(Palette.hex(i.color)).frame(width: 11, height: 11)
                        Text(i.title)
                        if let b = i.bytes { Text(sizeText(b)).foregroundStyle(.secondary).monospacedDigit() }
                    }
                    .font(.caption)
                    .opacity(spotlight == nil || spotlight == i.key ? 1 : 0.4)
                    .onHover { spotlight = $0 ? i.key : nil }
                }
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
        .help("Point at a colour to show only those boxes")
    }
}

struct MapMenu: View {
    @EnvironmentObject var model: AppModel
    let node: MapNode
    var body: some View {
        if node.canOpen { Button("Open") { model.zoom(node) } }
        if let p = node.path { Button("Show in Finder") { model.show(p) } }
        if node.path != nil && Adviser.problem == nil { Button("What is this?") { model.mapPick = node; model.explain(node) } }
        if node.canOpen { Button("Summarise with AI") { model.mapPick = node; model.summarize(node) } }
        if let f = model.finding(for: node), f.safety != .lookOnly {
            Divider()
            Button(model.ticked.contains(f.id) ? "Untick \(model.title(f))" : "Tick \(model.title(f)) to clear") { model.tick([f], !model.ticked.contains(f.id)) }
        }
    }
}

// MARK: The panel beside the map

struct MapInspector: View {
    @EnvironmentObject var model: AppModel
    let node: MapNode
    private let now = Date().timeIntervalSince1970

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                head
                if !model.mapMatches.isEmpty { matches }
                if let f = model.finding(for: node) { found(f) } else { inside }
                ai
                biggest
                if let p = node.path {
                    HStack {
                        Button("Show in Finder") { model.show(p) }
                        if node.canOpen && node !== model.mapRoot { Button("Open") { model.zoom(node) } }
                    }
                }
            }
            .padding(18).frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var head: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top, spacing: 10) {
                if let p = node.path {
                    Image(nsImage: model.isPicture(p) ? (model.thumb(p) ?? NSWorkspace.shared.icon(forFile: p)) : NSWorkspace.shared.icon(forFile: p))
                        .resizable().frame(width: 36, height: 36)
                } else {
                    Image(systemName: node.kind == .free ? "circle.dashed" : node.kind == .system ? "apple.logo" : "square.grid.2x2")
                        .font(.title2).foregroundStyle(.secondary).frame(width: 36, height: 36)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(node.name).font(.headline).lineLimit(2)
                    if let p = node.path { Text(model.place.short(p)).font(.caption).foregroundStyle(.secondary).lineLimit(2).truncationMode(.middle) }
                }
            }
            Text("\(sizeText(node.bytes))" + (node.files > 1 ? " in \(node.files.formatted()) files" : "")).monospacedDigit()
            HStack(spacing: 6) {
                RoundedRectangle(cornerRadius: 3).fill(Palette.hex(Palette.kind(node.kind, dark: false))).frame(width: 10, height: 10)
                Text(node.canOpen ? "Folder, mostly \(node.kind.title.lowercased())" : node.kind.title)
                if node.newest > 0 { Text("· changed \(idleText(Int((now - node.newest) / 86400)))").foregroundStyle(.secondary) }
            }
            .font(.callout)
            if !node.note.isEmpty { Text(node.note).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
        }
    }

    private var matches: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Matches for your question").font(.callout).fontWeight(.medium)
            ForEach(model.mapMatches.prefix(8)) { m in
                Button { model.zoom(m.parent); model.mapPick = m } label: {
                    HStack {
                        Text(m.name).lineLimit(1).truncationMode(.middle)
                        Spacer()
                        Text(sizeText(m.bytes)).monospacedDigit().foregroundStyle(.secondary)
                    }
                    .font(.callout).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            if model.mapMatches.count > 8 { Text("and \(model.mapMatches.count - 8) more").font(.caption).foregroundStyle(.secondary) }
        }
    }

    private func found(_ f: Finding) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            SafetyLabel(safety: f.safety)
            Text(model.title(f)).fontWeight(.medium)
            Text(f.why).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                Toggle("Tick to clear", isOn: Binding(get: { model.ticked.contains(f.id) }, set: { model.tick([f], $0) }))
                    .toggleStyle(.checkbox)
                Spacer()
                Button("Open its page") { model.page = .kind(f.kind); model.focused = f.id }.buttonStyle(.link)
            }
        }
        .padding(12).background(.quaternary.opacity(0.4), in: .rect(cornerRadius: 10))
    }

    @ViewBuilder private var inside: some View {
        let list = node.isDir ? model.findingsInside(node) : []
        if !list.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                Text("SpaceKeeper can clear \(sizeText(list.reduce(0) { $0 + $1.bytes })) in here").font(.callout).fontWeight(.medium)
                ForEach(list.prefix(6)) { f in
                    HStack(spacing: 6) {
                        Toggle(model.title(f), isOn: Binding(get: { model.ticked.contains(f.id) }, set: { model.tick([f], $0) }))
                            .toggleStyle(.checkbox).labelsHidden()
                        Image(systemName: f.safety.symbol).foregroundStyle(f.safety.color).help(f.safety.title)
                        Text(model.title(f)).lineLimit(1).truncationMode(.middle)
                        Spacer()
                        Text(sizeText(f.bytes)).monospacedDigit().foregroundStyle(.secondary)
                    }
                    .font(.callout)
                }
                if list.count > 6 { Text("and \(list.count - 6) more on the pages in the sidebar").font(.caption).foregroundStyle(.secondary) }
            }
        }
    }

    @ViewBuilder private var ai: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("On-device AI").font(.callout).fontWeight(.medium)
            if node.canOpen {
                if let s = model.summaries[node.id] {
                    if let g = s.guess {
                        Text(g).font(.callout).fixedSize(horizontal: false, vertical: true)
                        Text("The on-device AI's guess, from the names inside.").font(.caption).foregroundStyle(.secondary)
                    } else if !s.done {
                        HStack(spacing: 6) { ProgressView().controlSize(.small); Text("Thinking").font(.callout).foregroundStyle(.secondary) }
                    }
                    Text(s.text).font(.callout).fixedSize(horizontal: false, vertical: true)
                    Text("Measured by SpaceKeeper.").font(.caption).foregroundStyle(.secondary)
                } else {
                    Button("Summarise this folder") { model.summarize(node) }
                }
            }
            if let p = node.path {
                switch model.opinions[p] {
                case nil:
                    if let why = Adviser.problem { Text(why).font(.callout).foregroundStyle(.secondary) } else { Button("What is this?") { model.explain(node) } }
                case .thinking:
                    HStack(spacing: 6) { ProgressView().controlSize(.small); Text("Thinking").font(.callout).foregroundStyle(.secondary) }
                case .note(let s):
                    Text(s).font(.callout).fixedSize(horizontal: false, vertical: true)
                    Text("From the name only. It can be wrong.").font(.caption).foregroundStyle(.secondary)
                case .said(let o):
                    Text(o.what).font(.callout).fixedSize(horizontal: false, vertical: true)
                    Text("From the name only. It can be wrong.").font(.caption).foregroundStyle(.secondary)
                case .failed(let why):
                    Text(why).font(.callout).foregroundStyle(.secondary)
                }
            }
        }
    }

    @ViewBuilder private var biggest: some View {
        if !node.children.isEmpty {
            VStack(alignment: .leading, spacing: 5) {
                Text("Biggest inside").font(.callout).fontWeight(.medium)
                ForEach(node.children.prefix(8)) { c in
                    Button { c.canOpen ? model.zoom(c) : (model.mapPick = c) } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            HStack {
                                Text(c.name).lineLimit(1).truncationMode(.middle)
                                Spacer()
                                Text(sizeText(c.bytes)).monospacedDigit().foregroundStyle(.secondary)
                            }
                            GeometryReader { g in
                                RoundedRectangle(cornerRadius: 2).fill(Palette.hex(Palette.kind(c.kind, dark: false)).opacity(0.8))
                                    .frame(width: max(2, g.size.width * CGFloat(c.bytes) / CGFloat(max(node.bytes, 1))))
                            }
                            .frame(height: 4)
                        }
                        .font(.callout).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }
}

/// Lays its pieces out in rows, starting a new row when one is full.
struct Flow: Layout {
    var spacing: CGFloat = 8, rowSpacing: CGFloat = 6
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? .infinity
        var x: CGFloat = 0, y: CGFloat = 0, row: CGFloat = 0, widest: CGFloat = 0
        for v in subviews {
            let s = v.sizeThatFits(.unspecified)
            if x > 0 && x + s.width > width { y += row + rowSpacing; x = 0; row = 0 }
            x += s.width + spacing
            row = max(row, s.height)
            widest = max(widest, x - spacing)
        }
        return CGSize(width: min(widest, width), height: y + row)
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, row: CGFloat = 0
        for v in subviews {
            let s = v.sizeThatFits(.unspecified)
            if x > bounds.minX && x + s.width > bounds.maxX { y += row + rowSpacing; x = bounds.minX; row = 0 }
            v.place(at: CGPoint(x: x, y: y), proposal: .unspecified)
            x += s.width + spacing
            row = max(row, s.height)
        }
    }
}
