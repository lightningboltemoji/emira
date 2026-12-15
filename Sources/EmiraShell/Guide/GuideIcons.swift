import AppKit
import CoreGraphics

// Kept for the daemon's life: an app's icon doesn't change while it runs, and a stale one in a minimap
// isn't worth a file-system watch.

@MainActor
public final class GuideIcons {

    /// Above any tile the guide draws, so an icon is only ever scaled down.
    private static let side = 64

    /// `nil` is a cached answer, not a miss: the outer optional is "have we looked".
    private var icons: [String: CGImage?] = [:]

    public init() {}

    public func icon(for bundleId: String) -> CGImage? {
        if let known = icons[bundleId] { return known }
        let image = Self.rasterize(bundleId)
        icons[bundleId] = image
        return image
    }

    /// For tests; the daemon never calls it.
    public func removeAll() { icons.removeAll() }

    private static func rasterize(_ bundleId: String) -> CGImage? {
        guard let url = AppId.location(of: bundleId) else { return nil }
        let icon = NSWorkspace.shared.icon(forFile: url.path)
        // A rect, not `nil`: `NSImage` icons are multi-representation and `cgImage(forProposedRect:)`
        // picks the representation nearest the size asked for rather than the largest one.
        var rect = CGRect(x: 0, y: 0, width: side, height: side)
        return icon.cgImage(forProposedRect: &rect, context: nil, hints: nil)
    }
}
