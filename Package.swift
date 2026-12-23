// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "PagesTools",
    platforms: [.macOS(.v26)],
    targets: [
        .target(name: "PagesToolsCore", swiftSettings: [.swiftLanguageMode(.v5)]),
        .executableTarget(name: "PagesTools", dependencies: ["PagesToolsCore"], swiftSettings: [.swiftLanguageMode(.v5)]),
        .testTarget(name: "PagesToolsCoreTests", dependencies: ["PagesToolsCore", "PagesTools"], resources: [.copy("Fixtures")], swiftSettings: [.swiftLanguageMode(.v5)]),
    ]
)
