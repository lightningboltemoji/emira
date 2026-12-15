import AppKit
import QuartzCore
import EmiraCore

@MainActor
public protocol ScrimSurface: AnyObject {
    /// An empty list takes the scrim off the glass.
    func setVeils(_ veils: [ScrimVeil], change: ScrimChange)
    /// A scrim with no photograph shows nothing.
    func setDesktop(_ image: CGImage?)
    func retire()
    /// The window server's own word that the desktop is back, which comes as macOS finishes bringing
    /// it back.
    var isOnActiveSpace: Bool { get }
}

/// `shape` is the window's silhouette with every other window on the glass taken out, in the surface's
/// own coordinates.
public struct ScrimVeil: Equatable {
    public let window: WindowId
    public let shape: CGPath
    public let veil: Double

    public init(window: WindowId, shape: CGPath, veil: Double) {
        self.window = window
        self.shape = shape
        self.veil = veil
    }
}

@MainActor
public final class ScrimWindow: NSObject, ScrimSurface {

    /// Under the cover, which must hide it outright; over `.normal`, since a foreign window's pixels
    /// can only be changed by drawing over them.
    public nonisolated static let level = NSWindow.Level(rawValue: NSWindow.Level.floating.rawValue - 1)

    /// Long enough not to read as flicker on every focus change, short enough to be over before the
    /// eye has finished moving.
    public static let fadeDuration: TimeInterval = 0.12

    private let geometry: ScreenGeometry
    private let displayFrame: Rect
    private let window: NSWindow
    private let host: CALayer
    private let cut: CALayer
    /// `opacity` is that window's veil.
    private(set) var veils: [WindowId: CAShapeLayer] = [:]
    private let scale: CGFloat

    private var desktop: CGImage?
    private var isShowing = false

    public init(display: Rect, scale: CGFloat, geometry: ScreenGeometry) {
        self.geometry = geometry
        self.displayFrame = display
        self.scale = scale

        let frame = geometry.cocoa(displayFrame)
        window = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = false
        window.level = ScrimWindow.level
        // `.stationary`, so it doesn't slide with a Spaces switch. Neither `.canJoinAllSpaces` nor
        // `.fullScreenAuxiliary`, for `HoistPanel`'s reason.
        window.collectionBehavior = [.stationary, .ignoresCycle]
        window.animationBehavior = .none
        window.alphaValue = 0
        window.isReleasedWhenClosed = false
        window.ignoresMouseEvents = true

        let view = NSView(frame: CGRect(origin: .zero, size: frame.size))
        view.wantsLayer = true
        host = view.layer ?? CALayer()
        host.contentsScale = scale
        host.contentsGravity = .resize

        cut = CALayer()
        cut.frame = CGRect(origin: .zero, size: frame.size)
        cut.contentsScale = scale
        host.mask = cut

        super.init()
        window.contentView = view
        // Ordered in now and left in forever, or the system's show-animation pops the first time it is on.
        window.orderFrontRegardless()
    }

    public func setDesktop(_ image: CGImage?) {
        desktop = image
        host.contents = image
        isShowing = image != nil && veils.values.contains { $0.opacity > 0 }
        window.alphaValue = isShowing ? 1 : 0
    }

    public func setVeils(_ veils: [ScrimVeil], change: ScrimChange) {
        let named = Set(veils.map(\.window))
        let wanted = desktop != nil && veils.contains { $0.veil > 0 }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for veil in veils {
            let layer = self.veils[veil.window] ?? adopt(veil.window)
            // Compared, not assigned: an equal path is a new object, and writing it makes the render
            // server redraw the shape. Most re-sends are equal.
            if layer.path != veil.shape { layer.path = veil.shape }
            set(layer, to: Float(min(max(veil.veil, 0), 1)), change: change)
        }
        for (window, layer) in self.veils where !named.contains(window) {
            // Kept until the fade lands, so a window coming back inside it finds its shape; one already
            // on its way out is the landing's to drop.
            set(layer, to: 0, change: change)
            if change == .cut, layer.animation(forKey: "veil") == nil { drop(window) }
        }
        // The window's alpha is only a gate: AppKit steps a window's alpha fade on the main thread at
        // 60 Hz, where a shape's opacity is the render server's to draw.
        isShowing = wanted
        if wanted { window.alphaValue = 1 }
        if !wanted, change == .cut { window.alphaValue = 0 }
        CATransaction.setCompletionBlock { MainActor.assumeIsolated { self.settled(keeping: named) } }
        CATransaction.commit()
    }

    /// Reads the live state, not the set that scheduled it, so a set landing inside a fade decides.
    private func settled(keeping named: Set<WindowId>) {
        for (window, layer) in veils
        where !named.contains(window) && layer.opacity == 0 && layer.animation(forKey: "veil") == nil {
            drop(window)
        }
        if !isShowing { window.alphaValue = 0 }
    }

    private func drop(_ window: WindowId) {
        veils[window]?.removeFromSuperlayer()
        veils[window] = nil
    }

    public func retire() {
        isShowing = false
        window.orderOut(nil)
    }

    public var isOnActiveSpace: Bool { window.isOnActiveSpace }

    /// Minted at nothing, so a dissolve fades it up.
    private func adopt(_ window: WindowId) -> CAShapeLayer {
        let layer = CAShapeLayer()
        layer.frame = cut.bounds
        layer.contentsScale = scale
        layer.fillColor = CGColor(gray: 1, alpha: 1)
        layer.opacity = 0
        cut.addSublayer(layer)
        veils[window] = layer
        return layer
    }

    /// A dissolve starts from wherever the shape has got to. A cut to the veil a fade is already bound
    /// for leaves the fade alone: most cuts only move shapes.
    private func set(_ layer: CAShapeLayer, to opacity: Float, change: ScrimChange) {
        switch change {
        case .cut:
            guard layer.opacity != opacity else { return }
            layer.removeAnimation(forKey: "veil")
            layer.opacity = opacity
        case .dissolve:
            let from = layer.presentation()?.opacity ?? layer.opacity
            layer.opacity = opacity
            guard abs(from - opacity) > 0.001 else { return }
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = from
            fade.duration = Self.fadeDuration
            layer.add(fade, forKey: "veil")
        }
    }

}
