import AppKit
import Foundation

// Kept for the daemon's life, as `GuideIcons` are: an app's name doesn't change while it runs.

@MainActor
public final class GuideNames {

    private var names: [String: String] = [:]

    public init() {}

    public func name(for bundleId: String) -> String {
        if let known = names[bundleId] { return known }
        let name = Self.resolve(bundleId) ?? Self.fallback(bundleId)
        names[bundleId] = name
        return name
    }

    /// For tests; the daemon never calls it.
    public func removeAll() { names.removeAll() }

    private static func resolve(_ bundleId: String) -> String? {
        guard let url = AppId.location(of: bundleId) else { return nil }
        return FileManager.default.displayName(atPath: url.path)
            .replacingOccurrences(of: ".app", with: "")
    }

    static func fallback(_ bundleId: String) -> String {
        String(bundleId.split(separator: ".").last ?? Substring(bundleId))
    }
}
