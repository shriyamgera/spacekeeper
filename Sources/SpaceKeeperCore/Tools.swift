import Foundation

/// Older versions of developer tools. The default version, the newest one, any version a
/// project on this Mac asks for, and anything changed lately always stay.
public enum Tools {
    /// "v18.19.0" → [18, 19, 0]
    static func numbers(_ s: String) -> [Int] {
        s.split(whereSeparator: { !$0.isNumber }).prefix(4).compactMap { Int($0) }
    }
    static func older(_ a: String, _ b: String) -> Bool { numbers(a).lexicographicallyPrecedes(numbers(b)) }

    /// Does version `v` satisfy a wish such as "18", "v18.19", "18.19.0"?
    static func matches(_ v: String, _ wish: String) -> Bool {
        let w = numbers(wish)
        return !w.isEmpty && Array(numbers(v).prefix(w.count)) == w
    }

    public static func title(_ path: String) -> String {
        let name = (path as NSString).lastPathComponent
        let bare = name.hasPrefix("v") ? String(name.dropFirst()) : name
        switch true {
        case path.contains("/node-versions/"), path.contains("/.nvm/"), path.contains("/.volta/"): return "Node \(bare)"
        case path.contains("/.pyenv/"): return "Python \(name)"
        case path.contains("/.rbenv/"): return "Ruby \(name)"
        case path.contains("/.rustup/"): return "Rust \(name.replacingOccurrences(of: "-aarch64-apple-darwin", with: "").replacingOccurrences(of: "-x86_64-apple-darwin", with: ""))"
        case path.contains("/system-images/"): return "Android emulator image, API \(numbers(name).first.map(String.init) ?? name)"
        case path.contains("/envs/"): return "conda environment \(name)"
        default: return name
        }
    }

    /// Files in projects that ask for a version, by tool.
    static let pinFiles: [String: String] = [
        ".nvmrc": "node", ".node-version": "node", ".python-version": "python", ".ruby-version": "ruby",
        "rust-toolchain": "rust", "rust-toolchain.toml": "rust",
    ]

    static func firstLine(_ path: String) -> String {
        guard let d = FileManager.default.contents(atPath: path), d.count < 4096, let s = String(data: d, encoding: .utf8) else { return "" }
        return s.split(whereSeparator: \.isNewline).first.map { $0.trimmingCharacters(in: .whitespaces) } ?? ""
    }
}

extension Scanner {
    /// Called by the walk for each file a project uses to ask for a tool version.
    func notePin(_ path: String, tool: String) {
        guard let d = FileManager.default.contents(atPath: path), d.count < 4096, let s = String(data: d, encoding: .utf8) else { return }
        for line in s.split(whereSeparator: \.isNewline) {
            var w = line.trimmingCharacters(in: .whitespaces)
            if tool == "rust", let r = w.range(of: #"channel\s*=\s*""#, options: .regularExpression) {
                w = String(w[r.upperBound...].prefix { $0 != "\"" })
            }
            if !w.isEmpty && !w.hasPrefix("#") && !w.hasPrefix("[") { pins[tool, default: []].insert(w) }
        }
    }

    func scanTools() {
        let h = place.home
        stage("Looking at tool versions")
        // Node: nvm, fnm and Volta
        versions(h + "/.nvm/versions/node", tool: "node", wish: [Tools.firstLine(h + "/.nvm/alias/default")],
                 again: { "Install it again with nvm install \(Tools.numbers($0).first ?? 0) if a project needs it. Packages you installed globally for this version go with it." })
        let fnmDefault = (try? FileManager.default.destinationOfSymbolicLink(atPath: h + "/.local/share/fnm/aliases/default")).map { ($0 as NSString).lastPathComponent }
        for dir in [h + "/.local/share/fnm/node-versions", h + "/Library/Application Support/fnm/node-versions"] {
            versions(dir, tool: "node", wish: [fnmDefault ?? ""], again: { "Install it again with fnm install \(Tools.numbers($0).first ?? 0) if a project needs it." })
        }
        var voltaDefault = ""
        if let d = FileManager.default.contents(atPath: h + "/.volta/tools/user/platform.json"),
           let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any], let n = j["node"] as? [String: Any] {
            voltaDefault = n["runtime"] as? String ?? ""
        }
        versions(h + "/.volta/tools/image/node", tool: "node", wish: [voltaDefault], again: { "Install it again with volta install node@\($0) if a project needs it." })
        // Python and Ruby
        versions(h + "/.pyenv/versions", tool: "python", wish: Tools.firstLine(h + "/.pyenv/version").split(separator: " ").map(String.init),
                 again: { "Install it again with pyenv install \($0). Packages installed into this version go with it." })
        versions(h + "/.rbenv/versions", tool: "ruby", wish: [Tools.firstLine(h + "/.rbenv/version")],
                 again: { "Install it again with rbenv install \($0). Gems installed into this version go with it." })
        rust()
        androidImages()
        conda()
    }

    /// One folder per version. Offers the old ones nobody asks for.
    private func versions(_ dir: String, tool: String, wish: [String], again: (String) -> String) {
        let all = Files.list(dir).filter { $0.isDir && $0.name.first.map { $0.isNumber || $0 == "v" } == true && !Tools.numbers($0.name).isEmpty }
        guard all.count > 1 else { return }
        let names = all.map(\.name)
        let newest = names.max(by: Tools.older)!
        let wishes = wish.filter { !$0.isEmpty } + (pins[tool] ?? [])
        // "lts/*", "node", "system" and names we cannot read: keep the newest, and keep everything if unsure.
        if wishes.contains(where: { Tools.numbers($0).isEmpty && !["system", "node", "stable", "latest", "lts/*"].contains($0) }) { return }
        var keep: Set<String> = [newest]
        // Node's long-term versions have even numbers.
        if wishes.contains(where: { $0.hasPrefix("lts") }), let lts = names.filter({ (Tools.numbers($0).first ?? 1) % 2 == 0 }).max(by: Tools.older) {
            keep.insert(lts)
        }
        for w in wishes where !Tools.numbers(w).isEmpty {
            if let best = names.filter({ Tools.matches($0, w) }).max(by: Tools.older) { keep.insert(best) }
        }
        let defaultName = wish.first { !$0.isEmpty }
        for v in all where !keep.contains(v.name) {
            offer(dir + "/" + v.name, why: "An older \(tool == "node" ? "Node" : tool.capitalized) version."
                    + (defaultName.map { " Your default is \($0)," } ?? "") + " the newest here is \(newest), and no project on this Mac asks for this one.",
                  getBack: again(v.name))
        }
    }

    private func rust() {
        let dir = place.home + "/.rustup/toolchains"
        let all = Files.list(dir).filter(\.isDir).map(\.name)
        guard all.count > 1 else { return }
        var keep = Set(all.filter { $0.hasPrefix("stable") || $0.hasPrefix("beta") })
        if let line = (try? String(contentsOfFile: place.home + "/.rustup/settings.toml", encoding: .utf8))?
            .split(whereSeparator: \.isNewline).first(where: { $0.hasPrefix("default_toolchain") }),
           let q = line.split(separator: "\"").dropFirst().first { keep.insert(String(q)) }
        if let nightly = all.filter({ $0.hasPrefix("nightly") }).max() { keep.insert(nightly) }
        for p in pins["rust"] ?? [] { keep.formUnion(all.filter { $0.hasPrefix(p) }) }
        for t in all where !keep.contains(t) {
            offer(dir + "/" + t, why: "An older Rust toolchain. Your default and newest toolchains stay, and no project on this Mac asks for this one.",
                  getBack: "Install it again with rustup toolchain install \(t).")
        }
    }

    /// Android emulator images. Images an emulator uses and the newest one stay.
    private func androidImages() {
        let dir = place.home + "/Library/Android/sdk/system-images"
        let all = Files.list(dir).filter { $0.isDir && $0.name.hasPrefix("android-") }.map(\.name)
        guard all.count > 1 else { return }
        var used = Set<String>()
        for avd in Files.list(place.home + "/.android/avd") where avd.isDir {
            let ini = (try? String(contentsOfFile: place.home + "/.android/avd/\(avd.name)/config.ini", encoding: .utf8)) ?? ""
            for line in ini.split(whereSeparator: \.isNewline) where line.hasPrefix("image.sysdir") {
                if let r = line.range(of: #"system-images/([^/]+)"#, options: .regularExpression) {
                    used.insert(String(line[r].dropFirst("system-images/".count)))
                }
            }
        }
        let newest = all.max { (Tools.numbers($0).first ?? 0) < (Tools.numbers($1).first ?? 0) }!
        for img in all where img != newest && !used.contains(img) {
            offer(dir + "/" + img, why: "No Android emulator on this Mac uses this image, and a newer one is installed.",
                  getBack: "Download it again in Android Studio's SDK Manager.")
        }
    }

    private func conda() {
        for root in Guard.condaRoots {
            let base = place.home + "/" + root
            guard Files.info(base) != nil else { continue }
            // Environments keep their own links to the files they use, so only unused downloads come back.
            let pkgs = base + "/pkgs"
            if Files.info(pkgs) != nil, !isSkipped(pkgs) {
                let m = Files.measure(pkgs, unsharedOnly: true, stop: stop)
                tick(m.files)
                if m.bytes >= Int64(settings.cacheMinMB) * 1_000_000 {
                    add(pkgs, .cache, .review, bytes: m.bytes, lastUsed: Date(timeIntervalSince1970: m.newest),
                        why: "Packages conda downloaded. Your environments keep the files they use, so only the unused part is counted.",
                        getBack: "conda downloads them again when an environment needs them. This needs internet.")
                }
            }
            for env in Files.list(base + "/envs") where env.isDir {
                let path = base + "/envs/" + env.name
                let m = Files.measure(path, stop: stop)
                tick(m.files)
                let changed = Date(timeIntervalSince1970: m.newest)
                guard idle(changed) >= settings.unusedDays, m.bytes >= Int64(settings.cacheMinMB) * 1_000_000 else { continue }
                add(path, .tools, .careful, bytes: m.bytes, lastUsed: changed,
                    why: "Nothing in this conda environment has changed for \(idle(changed)) days. SpaceKeeper cannot tell when you last used it.",
                    getBack: "Make it again from its environment file, if you have one. conda env export makes one.")
            }
        }
    }

    private func offer(_ path: String, why: String, getBack: String) {
        guard !stop(), !isSkipped(path) else { return }
        let m = Files.measure(path, stop: stop)
        tick(m.files)
        let changed = Date(timeIntervalSince1970: m.newest)
        guard m.bytes >= Int64(settings.cacheMinMB) * 1_000_000, idle(changed) >= settings.leftoverDays else { return }
        add(path, .tools, .review, bytes: m.bytes, lastUsed: changed, why: why, getBack: getBack)
    }

    /// Disks of Docker and other virtual machines. Clearing them here would lose every image and
    /// volume at once, so SpaceKeeper only shows them.
    func scanMachines() {
        let h = place.home
        let min = Int64(settings.cacheMinMB) * 1_000_000
        lookOnly(h + "/Library/Containers/com.docker.docker/Data/vms/0/data/Docker.raw",
                 "Docker's disk. It holds all your images, containers and volumes. Clear unused ones with docker system prune, or in Docker Desktop's settings.", min: min)
        lookOnly(h + "/Library/Group Containers/HUAQ24HBR6.dev.orbstack/data",
                 "OrbStack's disk. Clear unused images and machines inside OrbStack.", min: min)
        lookOnly(h + "/.colima", "Disks of colima virtual machines. Remove old ones with colima delete.", min: min)
        lookOnly(h + "/.lima", "Disks of lima virtual machines. Remove old ones with limactl delete.", min: min)
    }
}
