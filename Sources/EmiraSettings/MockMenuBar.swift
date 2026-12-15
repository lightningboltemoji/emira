import AppKit
import QuartzCore
import EmiraCore

// No background, as on a Mac: the whole bar flips between black and white on the wallpaper beneath it,
// since a tinted band of its own would stop looking like one.

@MainActor
final class MockMenuBar {

    static let appName = "emira"

    static let menus = ["File", "Edit", "View", "Window", "Help"]

    /// A real menu bar's, in true points.
    private enum Metric {
        static let fontSize: Double = 13
        static let leftInset: Double = 18
        static let rightInset: Double = 16
        static let gap: Double = 17
        /// Heights: a symbol's width follows from its own aspect.
        static let logoHeight: Double = 15
        static let glyphHeight: Double = 13
    }

    private struct Glyph {
        let layer: CALayer
        let aspect: CGFloat
    }

    /// Right to left.
    private static let statusGlyphs = ["wifi", "battery.75percent"]

    let layer = CALayer()
    private let logo = CALayer()
    private let logoAspect: CGFloat
    private let name = CATextLayer()
    private var titles: [CATextLayer] = []
    private var glyphs: [Glyph] = []
    private let clock = CATextLayer()

    private var scale: CGFloat
    private var foreground: NSColor = .white

    init(scale: CGFloat) {
        self.scale = scale
        layer.contentsScale = scale
        layer.backgroundColor = nil

        logoAspect = Self.aspect(of: Self.symbol("apple.logo", tinted: .white))
        logo.contentsScale = scale
        logo.contentsGravity = .resizeAspect
        logo.minificationFilter = .trilinear
        layer.addSublayer(logo)

        layer.addSublayer(name)
        for _ in Self.menus {
            let title = CATextLayer()
            titles.append(title)
            layer.addSublayer(title)
        }
        for name in Self.statusGlyphs {
            let icon = CALayer()
            icon.contentsScale = scale
            icon.contentsGravity = .resizeAspect
            icon.minificationFilter = .trilinear
            glyphs.append(Glyph(layer: icon, aspect: Self.aspect(of: Self.symbol(name, tinted: .white))))
            layer.addSublayer(icon)
        }
        layer.addSublayer(clock)
        tint(.white)
    }

    private func tint(_ color: NSColor) {
        foreground = color
        logo.contents = Self.symbol("apple.logo", tinted: color)
        for (glyph, name) in zip(glyphs, Self.statusGlyphs) {
            glyph.layer.contents = Self.symbol(name, tinted: color)
        }
    }

    func place(width: CGFloat, height: CGFloat, projection: Projection, luminance: Double) {
        let wanted: NSColor = luminance > SettingsStyle.inkFlip ? .black : .white
        if wanted != foreground { tint(wanted) }
        layer.frame = CGRect(x: 0, y: 0, width: width, height: height)

        let size = projection.mock(Metric.fontSize)
        let gap = projection.mock(Metric.gap)
        let mid = height / 2

        var x = projection.mock(Metric.leftInset)
        let logoHeight = projection.mock(Metric.logoHeight)
        let logoWidth = logoHeight * logoAspect
        logo.frame = CGRect(x: x, y: mid - logoHeight / 2, width: logoWidth, height: logoHeight)
        x += logoWidth + gap

        x += Self.set(name, Self.appName, size: size, weight: .bold, at: x, mid: mid, scale: scale, color: foreground)
        x += gap

        for (title, text) in zip(titles, Self.menus) {
            x += Self.set(title, text, size: size, weight: .regular, at: x, mid: mid, scale: scale, color: foreground)
            x += gap
        }
        // Menus that would run under the status glyphs are dropped.
        for title in titles {
            title.isHidden = title.frame.maxX > width * 0.62
        }

        var right = width - projection.mock(Metric.rightInset)
        let text = Self.timestamp()
        let clockWidth = Self.measure(text, size: size, weight: .regular)
        right -= clockWidth
        _ = Self.set(clock, text, size: size, weight: .regular, at: right, mid: mid, scale: scale, color: foreground)

        let glyphHeight = projection.mock(Metric.glyphHeight)
        for glyph in glyphs {
            let width = glyphHeight * glyph.aspect
            right -= width + gap * 0.6
            glyph.layer.frame = CGRect(x: right, y: mid - glyphHeight / 2,
                                       width: width, height: glyphHeight)
        }
    }

    func reproject(scale: CGFloat) {
        self.scale = scale
        layer.contentsScale = scale
    }

    @discardableResult
    private static func set(_ layer: CATextLayer, _ text: String, size: CGFloat,
                            weight: NSFont.Weight, at x: CGFloat, mid: CGFloat,
                            scale: CGFloat, color: NSColor) -> CGFloat {
        layer.contentsScale = scale
        layer.string = attributed(text, size: size, weight: weight, color: color)
        let width = measure(text, size: size, weight: weight)
        // A shade more than the line height, so a descender is never clipped.
        let height = size * 1.4
        layer.frame = CGRect(x: x, y: mid - height / 2, width: width, height: height)
        layer.isHidden = false
        return width
    }

    private static func attributed(_ text: String, size: CGFloat, weight: NSFont.Weight,
                                   color: NSColor = .white) -> NSAttributedString {
        NSAttributedString(string: text, attributes: [
            .font: NSFont.systemFont(ofSize: size, weight: weight),
            .foregroundColor: color,
        ])
    }

    private static func measure(_ text: String, size: CGFloat, weight: NSFont.Weight) -> CGFloat {
        ceil(attributed(text, size: size, weight: weight).size().width)
    }

    private static func timestamp() -> String {
        let format = DateFormatter()
        format.dateFormat = "EEE d MMM  h:mm a"
        // Fixed rather than the user's locale: the bar is a picture of a Mac, not a clock.
        format.locale = Locale(identifier: "en_US_POSIX")
        return format.string(from: Date())
    }

    private static func aspect(of image: CGImage?) -> CGFloat {
        guard let image, image.height > 0 else { return 1 }
        return CGFloat(image.width) / CGFloat(image.height)
    }

    private static func symbol(_ name: String, tinted color: NSColor) -> CGImage? {
        guard let image = NSImage(systemSymbolName: name, accessibilityDescription: nil) else {
            return nil
        }
        let configured = image.withSymbolConfiguration(
            .init(pointSize: 128, weight: .regular)) ?? image
        configured.isTemplate = false
        // Tinted into the pixels rather than through a layer mask, which would cost a layer per glyph.
        let tinted = NSImage(size: configured.size, flipped: false) { rect in
            color.set()
            rect.fill()
            configured.draw(in: rect, from: .zero, operation: .destinationIn, fraction: 1)
            return true
        }
        return MockIcons.rasterize(tinted, height: 128)
    }
}
