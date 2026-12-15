import AppKit
import QuartzCore
import EmiraCore

/// One instance per style per host. The renderer owns the inside of the panel; the host owns where the
/// panel goes.
@MainActor public protocol GuideRenderer: AnyObject {
    var style: GuideStyle { get }

    /// The panel itself: the host frames it, and the renderer draws in its bounds.
    var layer: CALayer { get }

    /// Draws inside a `CATransaction` with actions disabled: the core animates the geometry frame by
    /// frame, and an implicit animation would lag it.
    func draw(_ drawing: GuideDrawing, settings: GuideSettings, scale: Double, palette: GuidePalette,
              sources: GuideSources)
}

extension GuideStyle {
    @MainActor public func renderer(contentsScale: CGFloat) -> any GuideRenderer {
        switch self {
        case .preview: return PreviewGuideRenderer(contentsScale: contentsScale)
        case .names:   return NamesGuideRenderer(contentsScale: contentsScale)
        }
    }

    /// In `allCases` order, which is the drawing order: the minimap first and the names over it.
    @MainActor public static func renderers(contentsScale: CGFloat) -> [any GuideRenderer] {
        allCases.map { $0.renderer(contentsScale: contentsScale) }
    }
}

/// Up at once, since any rise answers *where am I* late; down gently, since nothing is hidden behind it.
public enum GuideFade {
    public static let up: TimeInterval = 0
    public static let down: TimeInterval = 0.35
}

/// Keeps `NSWorkspace` out of this module, and lets the settings window's mock supply its own.
@MainActor public struct GuideSources {
    public var still: (WindowId) -> CGImage?
    public var icon: (String) -> CGImage?
    /// The word for an app, from its bundle id.
    public var name: (String) -> String

    public init(still: @escaping (WindowId) -> CGImage? = { _ in nil },
                icon: @escaping (String) -> CGImage? = { _ in nil },
                name: @escaping (String) -> String = { $0 }) {
        self.still = still
        self.icon = icon
        self.name = name
    }
}

/// Chosen by the host: over a mock wallpaper at a quarter of the size, a guide has to carry further.
public struct GuidePalette: Equatable {
    public var panelFill: CGColor
    public var panelEdge: CGColor
    public var tileFill: CGColor
    public var separator: CGColor
    public var viewportEdge: CGColor
    public var ring: CGColor
    /// The names guide's three: a word, a word on the focus chip, and the chip itself.
    public var label: CGColor
    public var labelFocused: CGColor
    public var focusFill: CGColor

    public init(panelFill: CGColor, panelEdge: CGColor, tileFill: CGColor, separator: CGColor,
                viewportEdge: CGColor, ring: CGColor,
                label: CGColor, labelFocused: CGColor, focusFill: CGColor) {
        self.panelFill = panelFill
        self.panelEdge = panelEdge
        self.tileFill = tileFill
        self.separator = separator
        self.viewportEdge = viewportEdge
        self.ring = ring
        self.label = label
        self.labelFocused = labelFocused
        self.focusFill = focusFill
    }

    /// Resolved on each read, so light and dark follow the next frame with nothing watching for a change.
    @MainActor public static var system: GuidePalette {
        GuidePalette(panelFill: NSColor.windowBackgroundColor.withAlphaComponent(0.72).cgColor,
                     panelEdge: NSColor.separatorColor.withAlphaComponent(0.6).cgColor,
                     tileFill: NSColor.controlBackgroundColor.withAlphaComponent(0.9).cgColor,
                     separator: NSColor.separatorColor.withAlphaComponent(0.8).cgColor,
                     viewportEdge: NSColor.secondaryLabelColor.withAlphaComponent(0.35).cgColor,
                     ring: NSColor.controlAccentColor.cgColor,
                     label: NSColor.secondaryLabelColor.cgColor,
                     labelFocused: NSColor.white.cgColor,
                     focusFill: NSColor.controlAccentColor.cgColor)
    }
}

extension Corners {
    func scaled(by k: Double) -> Corners {
        Corners(topLeft: topLeft * k, topRight: topRight * k,
                bottomRight: bottomRight * k, bottomLeft: bottomLeft * k)
    }
}
