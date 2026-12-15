import AppKit
import QuartzCore
import EmiraCore

@MainActor
public final class HoistPanel: HoistSurface {

    public let window: WindowId

    private let geometry: ScreenGeometry
    private let panel: NSWindow
    private let host: CALayer
    private let onClick: @MainActor (WindowId) -> Void

    public private(set) var isRevealed = false

    /// A panel with no picture never shows: an empty window with a shadow is a hole in the desktop.
    private var hasImage = false
    private var wantsReveal = false

    public var handle: Int { panel.windowNumber }

    public init(window: WindowId, frame: Rect, scale: CGFloat, geometry: ScreenGeometry,
                onClick: @escaping @MainActor (WindowId) -> Void) {
        self.window = window
        self.geometry = geometry
        self.onClick = onClick

        let cocoa = geometry.cocoa(frame)
        panel = clickablePanel(cocoa)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        // Cast from the photograph's alpha, which is transparent outside the window's rounded corners.
        panel.hasShadow = true
        panel.level = HoistPanel.level
        // Neither `.canJoinAllSpaces` nor `.fullScreenAuxiliary`, so it belongs to the Space it was
        // ordered in on and can't appear over another app's full-screen one.
        panel.collectionBehavior = [.stationary, .ignoresCycle]
        panel.animationBehavior = .none
        panel.alphaValue = 0
        panel.isReleasedWhenClosed = false
        panel.ignoresMouseEvents = true

        let view = ClickView(frame: CGRect(origin: .zero, size: cocoa.size))
        view.wantsLayer = true
        host = view.layer ?? CALayer()
        host.contentsScale = scale
        // An identity at rest, which keeps it sharp; a stretch only where the app resized after the
        // decision and before the film.
        host.contentsGravity = .resize

        view.onClick = { [weak self] in
            guard let self, self.isRevealed else { return }
            self.onClick(self.window)
        }
        panel.contentView = view
        self.frame = frame
        // Ordered in once, so revealing is an alpha flip: the window server can defer an ordering
        // change for as long as another app animates.
        panel.orderFrontRegardless()
    }

    public static let level = NSWindow.Level(rawValue: NSWindow.Level.floating.rawValue + 1)

    public private(set) var frame: Rect = .zero

    public func place(at frame: Rect) {
        self.frame = frame
        let cocoa = geometry.cocoa(frame)
        panel.setFrame(cocoa, display: false)
        host.frame = CGRect(origin: .zero, size: cocoa.size)
        // A shadow cast from the content's alpha doesn't recompute on a resize by itself.
        panel.invalidateShadow()
    }

    public func setImage(_ image: CGImage) {
        let replacing = hasImage && isRevealed
        host.contents = image
        hasImage = true
        panel.invalidateShadow()
        if replacing {
            // Cross-faded: the standby picture and the burial's differ by the window's focus styling
            // and whatever its app redrew between them.
            let fade = CABasicAnimation(keyPath: "contents")
            fade.duration = Self.refreshDuration
            host.add(fade, forKey: "refresh")
        }
        if wantsReveal { reveal() }
    }

    public func reveal() {
        wantsReveal = true
        generation &+= 1                            // a conceal in flight owns nothing now
        guard hasImage else { return }
        isRevealed = true
        panel.ignoresMouseEvents = false
        setAlpha(1)
    }

    /// Stops taking clicks but keeps the picture: what follows belongs to the real window coming
    /// forward underneath.
    public func release() {
        panel.ignoresMouseEvents = true
    }

    /// A fade, not a cut: the picture's focus styling differs from the window's it hands over to. The
    /// panel keeps its picture for the next burial. `completion` runs at once for a panel not revealed,
    /// and not at all for one revealed again mid-fade.
    public func conceal(over duration: TimeInterval, completion: @escaping @MainActor () -> Void) {
        wantsReveal = false
        guard isRevealed else { return completion() }
        generation &+= 1
        let mine = generation
        // At the start of the fade, or a second pass would start a second fade over the first.
        isRevealed = false
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = duration
            panel.animator().alphaValue = 0
        }, completionHandler: {
            MainActor.assumeIsolated {
                guard self.generation == mine else { return }    // revealed again mid-fade
                completion()
            }
        })
    }

    public static let concealDuration: TimeInterval = 0.12
    private static let refreshDuration: TimeInterval = 0.12

    public func order(above handle: Int) {
        panel.order(.above, relativeTo: handle)
    }

    public func retire() {
        generation &+= 1
        isRevealed = false
        wantsReveal = false
        panel.ignoresMouseEvents = true
        setAlpha(0)
        panel.orderOut(nil)
    }

    private var generation = 0

    /// Through the animator at zero duration: a bare assignment would be overwritten by the next frame
    /// of a fade still in flight.
    private func setAlpha(_ alpha: CGFloat) {
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0
            panel.animator().alphaValue = alpha
        }
    }
}

/// Takes a click without activating the daemon: any other window activates its app on a click, even
/// one that can't become key, and that lands after or instead of the activation the click asked for.
@MainActor
func clickablePanel(_ rect: CGRect) -> NSPanel {
    let panel = NSPanel(contentRect: rect, styleMask: [.borderless, .nonactivatingPanel],
                        backing: .buffered, defer: false)
    // A panel hides when its app deactivates, and the daemon is never meant to be the active app.
    panel.hidesOnDeactivate = false
    return panel
}

/// `mouseDown`, not `mouseUp`: a raise should feel like the click that caused it.
private final class ClickView: NSView {
    var onClick: (@MainActor () -> Void)?

    override func mouseDown(with event: NSEvent) {
        MainActor.assumeIsolated { onClick?() }
    }
}
