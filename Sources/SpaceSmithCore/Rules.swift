import Foundation

/// Fixed knowledge about folders that tools can make again.
public enum Rules {
    struct Leftover {
        var folder: String
        /// The folder only counts when one of these sits next to it.
        var beside: [String]
        /// With one of these, the same contents can be rebuilt. Empty: always rebuilt by the tool.
        var locks: [String] = []
        var what: String
        var getBack: String
        var atBest: Safety = .safe
    }

    static let leftovers: [Leftover] = [
        .init(folder: "node_modules", beside: ["package.json"],
              locks: ["package-lock.json", "yarn.lock", "pnpm-lock.yaml", "bun.lockb", "bun.lock", "npm-shrinkwrap.json"],
              what: "Downloaded JavaScript packages", getBack: "Run the project's install command, such as npm install. This needs internet."),
        .init(folder: ".next", beside: ["package.json"], what: "Next.js build output", getBack: "Made again the next time the project runs."),
        .init(folder: ".nuxt", beside: ["package.json"], what: "Nuxt build output", getBack: "Made again the next time the project runs."),
        .init(folder: ".svelte-kit", beside: ["package.json"], what: "SvelteKit build output", getBack: "Made again the next time the project runs."),
        .init(folder: ".turbo", beside: ["package.json"], what: "Turborepo cache", getBack: "Made again the next time the project builds."),
        .init(folder: ".parcel-cache", beside: ["package.json"], what: "Parcel cache", getBack: "Made again the next time the project builds."),
        .init(folder: ".angular", beside: ["package.json"], what: "Angular cache", getBack: "Made again the next time the project builds."),
        .init(folder: "target", beside: ["Cargo.toml"], what: "Rust build output", getBack: "Run cargo build."),
        .init(folder: "target", beside: ["pom.xml"], what: "Maven build output", getBack: "Run mvn package."),
        .init(folder: ".build", beside: ["Package.swift"], what: "Swift build output", getBack: "Run swift build."),
        .init(folder: "Pods", beside: ["Podfile"], locks: ["Podfile.lock"], what: "Downloaded CocoaPods packages",
              getBack: "Run pod install. This needs internet."),
        .init(folder: ".gradle", beside: ["build.gradle", "build.gradle.kts", "settings.gradle", "settings.gradle.kts"],
              what: "Gradle project cache", getBack: "Made again the next time the project builds."),
        .init(folder: "build", beside: ["build.gradle", "build.gradle.kts", "pubspec.yaml"], what: "Build output",
              getBack: "Build the project again. Check first that there is no finished app in here you still want.", atBest: .review),
        .init(folder: ".dart_tool", beside: ["pubspec.yaml"], what: "Dart tool cache", getBack: "Run flutter pub get."),
        .init(folder: "Library", beside: ["ProjectSettings"], what: "Unity's imported copy of your assets",
              getBack: "Unity imports everything again when you open the project. A big project can take an hour.", atBest: .review),
    ]

    static let pythonLocks = ["requirements.txt", "uv.lock", "poetry.lock", "Pipfile.lock", "pyproject.toml", "environment.yml"]

    /// Files that mark a folder as a coding project.
    static let projectMarkers: Set<String> = [
        ".git", "package.json", "Cargo.toml", "pyproject.toml", "requirements.txt", "go.mod", "pom.xml", "build.gradle",
        "build.gradle.kts", "Package.swift", "Podfile", "pubspec.yaml", "CMakeLists.txt", "Makefile", "ProjectSettings",
        "composer.json", "Gemfile",
    ]

    static func leftover(named name: String, beside siblings: Set<String>) -> Leftover? {
        leftovers.first { r in
            r.folder == name && r.beside.contains(where: siblings.contains)
                && (name != "Library" || siblings.contains("Assets"))
        }
    }

    static func isPythonEnv(_ path: String) -> Bool { Files.info(path + "/pyvenv.cfg") != nil }

    /// Check again, from the disk, that a folder really is project leftovers.
    static func isLeftover(_ path: String) -> Bool {
        let parent = (path as NSString).deletingLastPathComponent
        let names = Set(Files.list(parent).map(\.name))
        return leftover(named: (path as NSString).lastPathComponent, beside: names) != nil || isPythonEnv(path)
    }

    struct CacheNote {
        var why: String
        var getBack = "Made or downloaded again when it is needed."
        var safety: Safety = .safe
        /// Fine to clear even if it was used today.
        var anytime = false
    }

    /// What is known about a folder in ~/Library/Caches or ~/.cache.
    static func cacheNote(_ name: String) -> CacheNote {
        switch name {
        case "Homebrew": .init(why: "Downloads that Homebrew has already installed", anytime: true)
        case "pip", "uv", "Yarn", "yarn", "pnpm", "node-gyp", "typescript", "CocoaPods", "go-build", "pre-commit", "electron",
             "electron-builder", "composer", "deno":
            .init(why: "Packages \(name) has already downloaded or built",
                  getBack: "\(name) downloads them again when needed. This needs internet.", anytime: true)
        case "ms-playwright", "ms-playwright-go", "puppeteer", "Cypress":
            .init(why: "Browsers downloaded for automated tests",
                  getBack: "Your browser tests stop working until you install the browsers again, for example with npx playwright install.",
                  safety: .review)
        case "huggingface", "torch", "whisper", "lm-studio", "modelscope":
            .init(why: "AI models downloaded by \(name)",
                  getBack: "Anything that uses these models has to download them again. They are often several GB each.", safety: .careful)
        default: .init(why: "Cache kept by \(name)")
        }
    }

    static let hiddenNotes: [String: CacheNote] = [
        ".npm/_cacache": .init(why: "Packages npm has already downloaded", getBack: "npm downloads them again when needed. This needs internet.", anytime: true),
        ".npm/_npx": .init(why: "Tools that npx ran once", getBack: "npx downloads them again when needed.", safety: .review),
        ".gradle/caches": .init(why: "Packages Gradle has already downloaded", getBack: "Gradle downloads them again on the next build."),
        ".gradle/wrapper/dists": .init(why: "Gradle versions used by your projects", getBack: "Each project downloads its version again.", safety: .review),
        ".m2/repository": .init(why: "Packages Maven has already downloaded", getBack: "Maven downloads them again, except packages you installed there yourself.", safety: .review),
        ".cargo/registry/cache": .init(why: "Packages Cargo has already downloaded", getBack: "Cargo downloads them again when needed.", anytime: true),
        ".cargo/registry/src": .init(why: "Unpacked Cargo packages", getBack: "Cargo unpacks them again when needed.", anytime: true),
        ".bun/install/cache": .init(why: "Packages Bun has already downloaded", getBack: "Bun downloads them again when needed.", anytime: true),
        ".nuget/packages": .init(why: "Packages NuGet has already downloaded", getBack: "NuGet downloads them again on the next build.", safety: .review),
        ".pub-cache": .init(why: "Packages Dart has already downloaded", getBack: "Run flutter pub get in each project. Tools you added with pub global need installing again.", safety: .review),
        ".pnpm-store": .init(why: "pnpm's shared package store", getBack: "pnpm downloads them again when needed.", safety: .review),
        ".yarn/cache": .init(why: "Packages Yarn has already downloaded", getBack: "Yarn downloads them again when needed."),
        ".yarn/berry/cache": .init(why: "Packages Yarn has already downloaded", getBack: "Yarn downloads them again when needed."),
        ".ollama/models": .init(why: "AI models downloaded by Ollama", getBack: "Run ollama pull for each model. They are often several GB each.", safety: .careful),
        ".lmstudio/models": .init(why: "AI models downloaded by LM Studio", getBack: "Download each model again in LM Studio.", safety: .careful),
        ".gradle/daemon": .init(why: "Logs from Gradle's background helper", getBack: "New logs are written as they are needed.", anytime: true),
        ".cargo/git/checkouts": .init(why: "Cargo packages fetched straight from git", getBack: "Cargo fetches them again when needed."),
        ".cargo/git/db": .init(why: "Copies of git sources Cargo has fetched", getBack: "Cargo fetches them again when needed."),
        ".cocoapods/repos": .init(why: "CocoaPods' list of available packages", getBack: "pod install downloads it again. That takes a while.", safety: .review),
        ".android/cache": .init(why: "Android tools' download cache", getBack: "Downloaded again when needed."),
    ]

    static let installerTypes: Set<String> = ["dmg", "pkg", "mpkg", "xip", "iso"]
    static let archiveTypes: Set<String> = ["zip", "tar", "gz", "tgz", "xz", "bz2", "7z", "rar"]

    /// "report (1).pdf", "report copy 2.pdf"
    public static func looksLikeCopy(_ name: String) -> Bool {
        let stem = (name as NSString).deletingPathExtension.lowercased()
        return stem.range(of: #"( copy( \d+)?|\s?\(\d+\))$"#, options: .regularExpression) != nil
    }
}
