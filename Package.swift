// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "SpaceKeeper",
    platforms: [.macOS("26.0")],
    targets: [
        .target(name: "SpaceKeeperCore", swiftSettings: [.swiftLanguageMode(.v5)]),
        .executableTarget(name: "SpaceKeeper", dependencies: ["SpaceKeeperCore"],
                          swiftSettings: [.swiftLanguageMode(.v5)]),
        .executableTarget(name: "spacekeeper-check", dependencies: ["SpaceKeeperCore"],
                          swiftSettings: [.swiftLanguageMode(.v5)]),
    ]
)
