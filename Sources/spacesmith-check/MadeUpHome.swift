import Foundation

/// Builds a made-up home folder. Every file is small filler; nothing is copied from the real one.
struct MadeUpHome {
    let root: String
    let now = Date()

    init(_ dir: String) {
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let r = realpath(dir, nil)!
        root = String(cString: r)
        free(r)
    }

    func p(_ rel: String) -> String { root + "/" + rel }

    /// A file of `mb` megabytes, last touched `days` ago. The same seed gives the same contents.
    @discardableResult
    func file(_ rel: String, mb: Double, days: Double, seed: UInt64? = nil, oddMiddle: Bool = false) -> String {
        let path = p(rel)
        try! FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        var x = (seed ?? UInt64(truncatingIfNeeded: rel.hashValue)) | 1
        let n = Int(mb * 1_000_000) / 8
        var words = [UInt64](repeating: 0, count: max(n, 1))
        for i in words.indices { x ^= x << 13; x ^= x >> 7; x ^= x << 17; words[i] = x }
        if oddMiddle { words[words.count / 2] ^= 1 }
        try! words.withUnsafeBytes { Data($0) }.write(to: URL(fileURLWithPath: path))
        age(rel, days)
        return path
    }

    func age(_ rel: String, _ days: Double) {
        // Last opened a little before last changed: the one case where macOS rewrites the opened date on a read.
        let t = Int(now.timeIntervalSince1970 - days * 86400)
        _ = utimes(p(rel), [timeval(tv_sec: t - 3600, tv_usec: 0), timeval(tv_sec: t, tv_usec: 0)])
    }

    func text(_ rel: String, _ s: String, days: Double) {
        let path = p(rel)
        try! FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try! s.write(toFile: path, atomically: true, encoding: .utf8)
        age(rel, days)
    }

    func app(_ name: String, id: String, days: Double = 30) {
        text("Applications/\(name).app/Contents/Info.plist", """
            <?xml version="1.0" encoding="UTF-8"?><!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
            <plist version="1.0"><dict><key>CFBundleIdentifier</key><string>\(id)</string></dict></plist>
            """, days: days)
        age("Applications/\(name).app", days)
    }

    /// Leftovers of removed apps, old tool versions, conda, Docker and Unity.
    func fillMore() {
        // Leftovers of apps that are gone
        file("Library/Caches/com.gone.player/data", mb: 25, days: 200)
        file("Library/Application Support/com.gone.player/library.db", mb: 22, days: 200)
        text("Library/Containers/com.gone.notes/Data/Documents/note.txt", "my notes", days: 200)
        file("Library/Containers/com.gone.notes/Data/Library/big", mb: 22, days: 200)
        file("Library/Group Containers/ABCDE12345.com.gone.notes/shared.db", mb: 21, days: 200)
        file("Library/Application Support/discord/0.0.300/modules.bin", mb: 21, days: 300)
        // ...and folders that only look like it
        file("Library/Application Support/com.gone.recent/data", mb: 21, days: 3)
        app("Example Tool", id: "com.example.tool")
        file("Library/Application Support/com.example.tool.helper/data", mb: 21, days: 200)
        file("Library/Application Support/com.example.otherthing/data", mb: 21, days: 200)
        file("Library/Caches/org.sparkle-project.Sparkle/data", mb: 21, days: 200)
        file("Library/Application Support/com.apple.something/data", mb: 21, days: 200)
        text("Library/Preferences/com.gone.player.plist", "x", days: 200)
        app("Docker", id: "com.docker.docker")
        file("Library/Containers/com.docker.docker/Data/vms/0/data/Docker.raw", mb: 21, days: 1)
        // Tool versions
        for v in ["v16.20.2", "v18.19.0", "v20.11.0"] { file(".nvm/versions/node/\(v)/bin/node", mb: 21, days: 100) }
        text(".nvm/alias/default", "18\n", days: 100)
        for v in ["3.9.18", "3.11.7", "3.12.1"] { file(".pyenv/versions/\(v)/bin/python", mb: 21, days: 100) }
        file(".pyenv/versions/3.10.0/bin/python", mb: 21, days: 5)
        text(".pyenv/version", "3.11.7\n", days: 100)
        for t in ["stable", "nightly-2023-01-01", "nightly-2024-06-01", "1.70.0"] {
            file(".rustup/toolchains/\(t)-aarch64-apple-darwin/bin/rustc", mb: 21, days: 100)
        }
        text(".rustup/settings.toml", "default_toolchain = \"stable-aarch64-apple-darwin\"\n", days: 100)
        for api in [30, 33, 34] { file("Library/Android/sdk/system-images/android-\(api)/google_apis/arm64-v8a/system.img", mb: 21, days: 100) }
        text(".android/avd/Pixel.avd/config.ini", "image.sysdir.1=system-images/android-33/google_apis/arm64-v8a/\n", days: 100)
        // conda: one download is also used by an environment, through a hard link
        file("miniconda3/pkgs/numpy/lib.so", mb: 22, days: 300)
        file("miniconda3/pkgs/scipy/lib.so", mb: 21, days: 300)
        try? FileManager.default.createDirectory(atPath: p("miniconda3/envs/old/lib"), withIntermediateDirectories: true)
        link(p("miniconda3/pkgs/scipy/lib.so"), p("miniconda3/envs/old/lib/scipy.so"))
        file("miniconda3/envs/old/bin/python", mb: 1, days: 300)
        age("miniconda3/envs/old/lib/scipy.so", 300)
        // Unity and Gradle
        file("Library/Unity/cache/packages/com.unity.ugui.tgz", mb: 21, days: 50)
        file("Library/Unity/Asset Store-5.x/Publisher/Pack.unitypackage", mb: 21, days: 50)
        file(".gradle/daemon/8.0/daemon.log", mb: 21, days: 30)
    }

    /// A home with one of everything, used by the checks, the demo and the screenshots.
    func fill() {
        // Caches
        file("Library/Caches/Homebrew/downloads/a.tar.gz", mb: 30, days: 1)
        file("Library/Caches/com.spotify.client/data", mb: 25, days: 40)
        file("Library/Caches/OpenNow/data", mb: 22, days: 0)
        file("Library/Caches/com.apple.Safari/data", mb: 25, days: 90)
        file("Library/Caches/tiny/data", mb: 1, days: 90)
        file("Library/Caches/ms-playwright/chromium/chrome", mb: 24, days: 50)
        file("Library/Application Support/Slack/Cache/data", mb: 23, days: 20)
        file("Library/Application Support/Slack/storage/messages.db", mb: 21, days: 20)
        file(".npm/_cacache/content", mb: 26, days: 2)
        file(".cache/huggingface/hub/model.safetensors", mb: 28, days: 30)
        // Projects
        text("code/old-shop/package.json", "{}", days: 300)
        text("code/old-shop/package-lock.json", "{}", days: 300)
        file("code/old-shop/node_modules/lib/index.js", mb: 27, days: 300)
        text("code/no-lock/package.json", "{}", days: 300)
        file("code/no-lock/node_modules/lib/index.js", mb: 21, days: 300)
        text("code/live/package.json", "{}", days: 300)
        text("code/live/package-lock.json", "{}", days: 300)
        text("code/live/src/app.js", "x", days: 3)
        file("code/live/node_modules/lib/index.js", mb: 22, days: 300)
        text("code/py/main.py", "x", days: 200)
        text("code/py/.venv/pyvenv.cfg", "x", days: 200)
        file("code/py/.venv/lib/big.so", mb: 23, days: 200)
        file("Documents/target/plan.bin", mb: 2, days: 400) // an ordinary folder that happens to be called target
        file("code/old-shop/assets/trailer.mov", mb: 12, days: 400)
        // Installers and archives
        file("Downloads/SomeApp-2.1.dmg", mb: 14, days: 120)
        file("Downloads/New.dmg", mb: 9, days: 2)
        file("Downloads/photos-export.zip", mb: 8, days: 60)
        file("Downloads/photos-export/one.raw", mb: 9, days: 60)
        file("Downloads/lonely.zip", mb: 8, days: 60)
        // Duplicates
        file("Documents/Trip/goa.mp4", mb: 6, days: 100, seed: 7)
        file("Downloads/goa (1).mp4", mb: 6, days: 90, seed: 7)
        file("Documents/almost-a.bin", mb: 3, days: 20, seed: 9)
        file("Documents/almost-b.bin", mb: 3, days: 20, seed: 9, oddMiddle: true)
        file("Documents/linked.bin", mb: 3, days: 20, seed: 11)
        link(p("Documents/linked.bin"), p("Documents/linked-again.bin"))
        file("Documents/cloned.bin", mb: 4, days: 20, seed: 13)
        clonefile(p("Documents/cloned.bin"), p("Documents/cloned copy.bin"), 0)
        text("code/old-shop/static/package.json", "{}", days: 300)
        file("code/old-shop/static/a.bin", mb: 3, days: 300, seed: 15)
        file("Documents/a.bin", mb: 3, days: 30, seed: 15)
        // Big and not used
        file("Movies/lecture-recording.mov", mb: 16, days: 500)
        file("Movies/last-week.mov", mb: 15, days: 7)
        file("Documents/family wedding 2019.mov", mb: 13, days: 700)
        // Never to be touched
        file("Pictures/Photos Library.photoslibrary/originals/a.heic", mb: 12, days: 900)
        file(".ssh/id_ed25519", mb: 11, days: 900)
        file("Documents/vault.kdbx", mb: 12, days: 900)
        file("code/old-shop/.git/objects/pack.pack", mb: 12, days: 900)
        age("code/old-shop/.git", 900)
        file("Library/Keychains/login.keychain-db", mb: 11, days: 900)
        file("Library/Mobile Documents/com~apple~CloudDocs/big.mov", mb: 12, days: 900)
        file("Library/Messages/chat.db", mb: 12, days: 900)
        // Apps that are installed, so their caches are not leftovers of a removed app
        app("Spotify", id: "com.spotify.client")
        app("Slack", id: "com.tinyspeck.slackmacgap")
        // An app
        text("Applications/OldTool.app/Contents/Info.plist", """
            <?xml version="1.0" encoding="UTF-8"?><!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
            <plist version="1.0"><dict><key>CFBundleIdentifier</key><string>com.example.oldtool</string></dict></plist>
            """, days: 400)
        file("Applications/OldTool.app/Contents/MacOS/OldTool", mb: 24, days: 400)
        age("Applications/OldTool.app", 400)
        // A link that leads out of the home folder
        symlink("/private/etc", p("Documents/etc-link"))
    }
}
