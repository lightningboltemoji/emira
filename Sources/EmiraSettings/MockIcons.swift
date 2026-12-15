import AppKit

// A scene names roles, and each resolves to an app installed here for its icon alone: the preview never
// shows what happens to be open, and `icon(forFile:)` needs no grant.

enum MockIcons {

    /// Most wanted first. Bundle ids rather than paths, so an app installed anywhere still answers.
    static let candidates: [MockRole: [String]] = [
        .editor: ["com.microsoft.VSCode", "com.apple.dt.Xcode", "dev.zed.Zed",
                  "com.sublimetext.4", "com.apple.TextEdit"],
        .browser: ["com.apple.Safari", "com.google.Chrome", "org.mozilla.firefox",
                   "company.thebrowser.Browser"],
        .terminal: ["com.apple.Terminal", "com.googlecode.iterm2", "net.kovidgoyal.kitty",
                    "com.mitchellh.ghostty"],
        .chat: ["com.tinyspeck.slackmacgap", "com.hnc.Discord", "com.apple.MobileSMS"],
        .notes: ["com.apple.Notes", "md.obsidian", "notion.id"],
        .music: ["com.apple.Music", "com.spotify.client"],
    ]

    /// Above the largest a pane draws, so a layer only ever scales an icon down, which stays sharp.
    static let rasterSide = 512

    /// Rasterized, not the `NSImage`: `icon(forFile:)` answers an image 32 points in `size`, and
    /// `CALayer.contents` resolves an `NSImage` at that size, so a pane would scale up a 64 px bitmap.
    @MainActor
    static func icon(for role: MockRole) -> CGImage? {
        if let cached = cache[role] { return cached }
        let image = rasterize(resolve(role) ?? generic, side: rasterSide)
        cache[role] = image
        return image
    }

    /// Square artwork only, such as an app icon.
    @MainActor
    static func rasterize(_ image: NSImage, side: Int) -> CGImage? {
        rasterize(image, pixels: CGSize(width: side, height: side))
    }

    /// At the image's own aspect ratio: `draw(in:)` fills the rect it's given, and an SF Symbol drawn
    /// into a square bitmap is squashed for good.
    @MainActor
    static func rasterize(_ image: NSImage, height: Int) -> CGImage? {
        let aspect = image.size.height > 0 ? image.size.width / image.size.height : 1
        let width = max(1, Int((CGFloat(height) * aspect).rounded()))
        return rasterize(image, pixels: CGSize(width: width, height: height))
    }

    /// `draw(in:)` picks the representation for the rect, which reaches past a 32-point `size` to the
    /// full-size artwork.
    @MainActor
    private static func rasterize(_ image: NSImage, pixels: CGSize) -> CGImage? {
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil,
                                         pixelsWide: Int(pixels.width), pixelsHigh: Int(pixels.height),
                                         bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                         isPlanar: false, colorSpaceName: .deviceRGB,
                                         bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
        rep.size = pixels
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        image.draw(in: CGRect(origin: .zero, size: pixels),
                   from: .zero, operation: .sourceOver, fraction: 1)
        return rep.cgImage
    }

    @MainActor private static var cache: [MockRole: CGImage?] = [:]

    @MainActor
    private static func resolve(_ role: MockRole) -> NSImage? {
        for id in candidates[role] ?? [] {
            guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) else {
                continue
            }
            return NSWorkspace.shared.icon(forFile: url.path)
        }
        return nil
    }

    @MainActor
    private static var generic: NSImage {
        NSWorkspace.shared.icon(for: .application)
    }
}
