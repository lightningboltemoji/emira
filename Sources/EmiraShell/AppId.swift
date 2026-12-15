import AppKit

extension NSRunningApplication {

    /// The core's `WindowState.bundleId`, and what `app-id` in a window rule matches. A bundle
    /// identifier admits no `/`, so it never collides with a path.
    var appId: String? { bundleIdentifier ?? executableURL?.path }
}

enum AppId {

    static func location(of appId: String) -> URL? {
        appId.hasPrefix("/") ? URL(fileURLWithPath: appId)
            : NSWorkspace.shared.urlForApplication(withBundleIdentifier: appId)
    }
}
