// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "SpaceSmith",
    platforms: [.macOS("15.0")],
    targets: [
        .target(name: "SpaceSmithCore", swiftSettings: [.swiftLanguageMode(.v5)]),
        .executableTarget(name: "SpaceSmith", dependencies: ["SpaceSmithCore"],
                          swiftSettings: [.swiftLanguageMode(.v5)]),
        .executableTarget(name: "spacesmith-check", dependencies: ["SpaceSmithCore"],
                          swiftSettings: [.swiftLanguageMode(.v5)]),
    ]
)
