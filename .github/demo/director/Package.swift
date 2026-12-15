// swift-tools-version: 6.0

import PackageDescription

let package = Package(
    name: "Director",
    platforms: [.macOS("26.0")],
    targets: [
        // CGVirtualDisplay is private CoreGraphics, declared here because Swift can't see it otherwise.
        .target(name: "VirtualDisplay", linkerSettings: [.linkedFramework("CoreGraphics")]),
        .executableTarget(
            name: "director", dependencies: ["VirtualDisplay"], swiftSettings: [.swiftLanguageMode(.v5)]),
        .executableTarget(name: "standin", swiftSettings: [.swiftLanguageMode(.v5)]),
    ]
)
