import AppKit
import QuartzCore
import EmiraCore

@MainActor
public final class PeekPanel: PeekSurface {

    public let window: WindowId

    private let geometry: ScreenGeometry
    private let panel: NSWindow
    private let host: CALayer
    private let onClick: @MainActor (WindowId) -> Void

    /// A panel with no picture never shows: an empty window is a hole in the desktop.
    private var hasImage = false

    public private(set) var slice: Rect = .zero
    private var whole: Rect = .zero

    public var number: CGWindowID { CGWindowID(panel.windowNumber) }

    public var isShowing: Bool { hasImage }

    public init(window: WindowId, scale: CGFloat, geometry: ScreenGeometry,
                onClick: @escaping @MainActor (WindowId) -> Void) {
        self.window = window
        self.geometry = geometry
        self.onClick = onClick

        panel = clickablePanel(.zero)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        // Cast from the photograph's alpha.
        panel.hasShadow = true
        panel.level = .normal
        // Neither `.canJoinAllSpaces` nor `.fullScreenAuxiliary`, for `HoistPanel`'s reason.
        panel.collectionBehavior = [.stationary, .ignoresCycle]
        panel.animationBehavior = .none
        panel.alphaValue = 0
        panel.isReleasedWhenClosed = false
        panel.ignoresMouseEvents = true

        let view = PeekClickView(frame: .zero)
        view.wantsLayer = true
        host = view.layer ?? CALayer()
        host.contentsScale = scale
        host.contentsGravity = .resize
        host.masksToBounds = true

        view.onClick = { [weak self] in
            guard let self, self.hasImage else { return }
            self.onClick(self.window)
        }
        panel.contentView = view
        // Behind every window of its level, and left there: nothing of ours ever raises it.
        panel.orderBack(nil)
    }

    /// Cut to `slice`, the part of `frame` its display shows: a window of ours at the whole frame would
    /// be drawn whole on the neighbouring display too.
    public func place(slice: Rect, of frame: Rect) {
        guard slice != self.slice || frame != whole else { return }
        self.slice = slice
        whole = frame
        let cocoa = geometry.cocoa(slice)
        panel.setFrame(cocoa, display: false)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        host.frame = CGRect(origin: .zero, size: cocoa.size)
        host.contentsRect = Self.contentsRect(of: slice, in: frame)
        CATransaction.commit()
        panel.invalidateShadow()
    }

    public func setImage(_ image: CGImage) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        host.contents = image
        CATransaction.commit()
        panel.invalidateShadow()
        guard !hasImage else { return }
        hasImage = true
        panel.ignoresMouseEvents = false
        setAlpha(1)
    }

    public func retire() {
        hasImage = false
        panel.ignoresMouseEvents = true
        setAlpha(0)
        panel.orderOut(nil)
    }

    /// Measured from the bottom-left, as a non-flipped layer measures it.
    static func contentsRect(of slice: Rect, in frame: Rect) -> CGRect {
        guard frame.width > 0, frame.height > 0 else { return CGRect(x: 0, y: 0, width: 1, height: 1) }
        return CGRect(x: (slice.minX - frame.minX) / frame.width,
                      y: (frame.maxY - slice.maxY) / frame.height,
                      width: slice.width / frame.width,
                      height: slice.height / frame.height)
    }

    /// `HoistPanel.setAlpha`'s write, for its reason.
    private func setAlpha(_ alpha: CGFloat) {
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0
            panel.animator().alphaValue = alpha
        }
    }
}

/// On the press, for `HoistPanel`'s reason.
private final class PeekClickView: NSView {
    var onClick: (@MainActor () -> Void)?

    override func mouseDown(with event: NSEvent) {
        MainActor.assumeIsolated { onClick?() }
    }
}
