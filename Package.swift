// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "Emira",
    platforms: [.macOS("26.0")],
    products: [
        .executable(name: "emira-daemon", targets: ["emira-daemon"]),
        .executable(name: "emira", targets: ["emira"]),
    ],
    targets: [
        .target(name: "EmiraMotion"),
        .target(name: "EmiraCore", dependencies: ["EmiraMotion"]),
        .target(name: "EmiraProtocol", dependencies: ["EmiraCore"]),
        // A target rather than a folder in EmiraCore, so the settings window can have the config
        // without the reducer.
        .target(name: "EmiraConfig", dependencies: ["EmiraCore"]),
        .target(name: "EmiraGuide", dependencies: ["EmiraCore", "EmiraMotion"]),
        // EmiraConfig pulls in EmiraCore, so the graph alone doesn't keep the reducer out of the
        // settings window: `ImportFenceTests` does.
        .target(name: "EmiraSettings",
                dependencies: ["EmiraCore", "EmiraConfig", "EmiraMotion", "EmiraGuide"]),
        .target(name: "EmiraShell",
                dependencies: ["EmiraCore", "EmiraConfig", "EmiraProtocol", "EmiraSettings",
                               "EmiraGuide"]),
        // `EmiraConfig` for the layer `config override` lays over the file.
        .executableTarget(name: "emira-daemon", dependencies: ["EmiraShell", "EmiraConfig"]),
        // No EmiraShell and no frameworks, so nothing slows its launch. EmiraConfig is `emira config`:
        // the file, and the schema an override is checked against before it's sent.
        .executableTarget(name: "emira", dependencies: ["EmiraProtocol", "EmiraCore", "EmiraConfig"]),
        .testTarget(name: "EmiraMotionTests", dependencies: ["EmiraMotion"]),
        .testTarget(name: "EmiraCoreTests", dependencies: ["EmiraCore"]),
        .testTarget(name: "EmiraConfigTests", dependencies: ["EmiraConfig", "EmiraCore"]),
        .testTarget(name: "EmiraProtocolTests", dependencies: ["EmiraProtocol", "EmiraCore"]),
        .testTarget(name: "EmiraGuideTests", dependencies: ["EmiraGuide", "EmiraCore"]),
        .testTarget(name: "EmiraSettingsTests",
                    dependencies: ["EmiraSettings", "EmiraCore", "EmiraConfig"]),
        .testTarget(name: "EmiraShellTests",
                    dependencies: ["EmiraShell", "EmiraCore", "EmiraProtocol"]),
    ]
)

for target in package.targets {
    target.swiftSettings = (target.swiftSettings ?? []) + [.treatAllWarnings(as: .error)]
}
