import AppKit
import QuartzCore
import EmiraCore

/// In the overlay's own coordinates.
public struct PinSilhouette: Sendable, Equatable {
    public let box: CGRect
    public let radius: CGFloat

    public init(box: CGRect, radius: CGFloat) {
        self.box = box
        self.radius = radius
    }
}

@MainActor
public final class Overlay: NSObject {

    /// The whole display, not the working area: a window's shadow reaches past the strut, and a cover
    /// stopping there would cut it off.
    public let displayFrame: Rect
    public let backingScale: CGFloat
    public nonisolated static let level: NSWindow.Level = .floating

    private let screen: NSScreen
    private let geometry: ScreenGeometry
    private let window: NSWindow
    private let host: CALayer
    private let base: CALayer
    private let strip: CALayer

    private var clearing: [PinSilhouette] = []
    private var cut: CAShapeLayer?
    public private(set) var isRaised = false
    private var generation = 0

    public init(screen: NSScreen, geometry: ScreenGeometry) {
        self.screen = screen
        self.geometry = geometry
        self.displayFrame = geometry.core(screen.frame)
        self.backingScale = screen.backingScaleFactor

        let frame = geometry.cocoa(displayFrame)
        window = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.isOpaque = true
        window.backgroundColor = .black
        window.hasShadow = false
        window.level = Self.level
        window.ignoresMouseEvents = true
        window.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary]
        window.animationBehavior = .none
        window.alphaValue = 0
        window.isReleasedWhenClosed = false

        let view = NSView(frame: CGRect(origin: .zero, size: frame.size))
        view.wantsLayer = true
        host = view.layer ?? CALayer()
        host.masksToBounds = true
        host.contentsScale = screen.backingScaleFactor

        base = CALayer()
        base.frame = CGRect(origin: .zero, size: frame.size)
        base.contentsGravity = .resize
        base.contentsScale = screen.backingScaleFactor
        // A fallback, not a look: reaching it means the desktop capture failed.
        base.backgroundColor = NSColor.black.cgColor
        host.addSublayer(base)

        strip = CALayer()
        strip.frame = CGRect(origin: .zero, size: frame.size)
        // Unclipped: its bounds scale with a pinch, and what the pinch pulls in past the display's
        // edges is strip too. `host` clips to the display.
        strip.contentsScale = screen.backingScaleFactor
        host.addSublayer(strip)

        super.init()

        window.contentView = view
        // Ordered in now and left in forever, or the system's show-animation pops on the first raise.
        orderToFront()
    }

    /// Call order is z-order, bottom to top.
    public func addLayer(_ layer: CALayer) {
        strip.addSublayer(layer)
    }

    /// The window stops being opaque while it clears a pin: an opaque window tells the window server
    /// every pixel of it is ours.
    public func setClearing(_ pins: [PinSilhouette]) {
        guard pins != clearing else { return }
        clearing = pins
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if let path = Self.cut(of: pins, in: host.bounds) {
            let mask = cut ?? mintCut()
            mask.path = path
            host.mask = mask
        } else {
            host.mask = nil
        }
        window.isOpaque = pins.isEmpty
        window.backgroundColor = pins.isEmpty ? .black : .clear
        CATransaction.commit()
    }

    nonisolated static func cut(of pins: [PinSilhouette], in bounds: CGRect) -> CGPath? {
        guard !pins.isEmpty else { return nil }
        let path = CGMutablePath()
        path.addRect(bounds)
        for pin in pins {
            path.addPath(CGPath(roundedRect: pin.box, cornerWidth: pin.radius,
                                cornerHeight: pin.radius, transform: nil))
        }
        return path
    }

    private func mintCut() -> CAShapeLayer {
        let mask = CAShapeLayer()
        mask.frame = host.bounds
        mask.contentsScale = backingScale
        mask.fillRule = .evenOdd
        mask.fillColor = CGColor(gray: 1, alpha: 1)
        cut = mask
        return mask
    }

    public func setScale(_ scale: CGFloat) {
        strip.transform = CATransform3DMakeScale(scale, scale, 1)
    }

    public func setBase(_ image: CGImage?) {
        base.contents = image
    }

    public func localRect(_ rect: Rect) -> CGRect {
        geometry.local(rect, in: window.frame)
    }

    public func localRect(_ rect: Rect, within parent: Rect) -> CGRect {
        geometry.local(rect, within: parent)
    }

    /// An alpha that rounds to 255 stops the window server compositing what's beneath.
    private static let raisedAlpha: CGFloat = 254.0 / 255.0

    /// `onScreen` fires at most once, when the display has shown the cover, and not at all for a cover
    /// replaced or faded first. Through the animator at zero duration: a bare assignment would be
    /// overwritten by the next frame of a fade still in flight.
    public func raise(onScreen: @escaping @MainActor () -> Void) {
        generation &+= 1
        isRaised = true
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0
            window.animator().alphaValue = Self.raisedAlpha
        }
        armFence(onScreen)
    }

    private func orderToFront() {
        window.orderFrontRegardless()
    }

    // A commit made before a display-link callback is in the frame shown at its `targetTimestamp` or
    // an earlier one, so once the clock passes that, a frame has been shown since the raise. Whether
    // the raise was in it is the window server's to say: while an app closes a window, our commits can
    // go untaken for hundreds of milliseconds.

    /// A backstop for a server that answers "not yet" forever, not a bound on the ordinary wait: the
    /// read blocks until the raise is taken. Inside `[animation] hold-timeout`.
    private static let publishGrace: CFTimeInterval = 0.75

    private var fence: (@MainActor () -> Void)?
    private var fenceExpiry: CFTimeInterval = 0
    private let inspector = DispatchQueue(label: "xyz.emira.cover.published", qos: .userInteractive)
    private var presentedBy: CFTimeInterval?
    private var fenceLink: CADisplayLink?

    private func armFence(_ onScreen: @escaping @MainActor () -> Void) {
        fence = onScreen
        presentedBy = nil
        fenceExpiry = CACurrentMediaTime() + Self.publishGrace
        let link = fenceLink ?? {
            let made = screen.displayLink(target: self, selector: #selector(fenceStep(_:)))
            // `.common`, or a transition begun during event tracking stalls until the tracking ends.
            made.add(to: .main, forMode: .common)
            fenceLink = made
            return made
        }()
        link.isPaused = false
    }

    private func cancelFence() {
        fence = nil
        presentedBy = nil
        fenceLink?.isPaused = true
    }

    @objc private func fenceStep(_ link: CADisplayLink) {
        guard fence != nil else { return cancelFence() }     // paused between callbacks
        guard let deadline = presentedBy else {
            presentedBy = link.targetTimestamp
            return
        }
        guard link.timestamp >= deadline else { return }
        // Paused, not cancelled: the fence stays armed, and an answer short of the glass resumes it.
        link.isPaused = true
        confirmPublished()
    }

    /// `CGWindowListCopyWindowInfo` first synchronises this process's pending Core Animation commit,
    /// so it can't answer before the raise is taken, and the alpha it reports is what the server shows.
    /// Off the main thread because that wait is another app's animation; safe because nothing of ours
    /// is painted while a cover is `.raising`.
    private func confirmPublished() {
        let mine = generation
        let number = CGWindowID(window.windowNumber)
        // Unreadable counts as up: stalling on it would trade a cover raised early for one never raised.
        let unreadable = Double(Self.raisedAlpha)
        inspector.async { [weak self] in
            let list = CGWindowListCopyWindowInfo([.optionIncludingWindow], number) as? [[String: Any]]
            let published = list?.first?[kCGWindowAlpha as String] as? Double ?? unreadable
            Task { @MainActor in
                self?.publishedAlphaAnswered(published, generation: mine)
            }
        }
    }

    private func publishedAlphaAnswered(_ alpha: Double, generation asked: Int) {
        guard generation == asked, let fence else { return }
        // The server keeps alpha as a `Float` and reports what it rounded to.
        if Float(alpha) < Float(Self.raisedAlpha), CACurrentMediaTime() < fenceExpiry {
            // Wait a refresh before asking again, or a server that answers at once makes it a spin.
            presentedBy = nil
            fenceLink?.isPaused = false
            return
        }
        cancelFence()
        fence()
    }

    /// The fence link is invalidated, not paused: a paused link keeps this object alive through its
    /// target, and its screen may be gone.
    public func retire() {
        cancelFence()
        fenceLink?.invalidate()
        fenceLink = nil
        isRaised = false
        generation &+= 1        // a fade still in flight owns nothing now
        window.orderOut(nil)
    }

    /// `duration` must be positive: AppKit needn't call the handler of an animation with nothing to do,
    /// and `completion` runs exactly once per call. `false` means a newer raise owns the layer tree, so
    /// the caller mustn't tear it down.
    public func fadeOut(duration: TimeInterval,
                        completion: @escaping @MainActor (_ completed: Bool) -> Void) {
        // Dropped, not fired, so `coverOnScreen` is only ever about a live cover.
        cancelFence()
        guard isRaised else {
            orderToFront()
            return completion(true)
        }
        generation &+= 1
        let mine = generation
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = duration
            window.animator().alphaValue = 0
        }, completionHandler: {
            MainActor.assumeIsolated {
                guard self.generation == mine else { return completion(false) }
                self.isRaised = false
                self.orderToFront()
                completion(true)
            }
        })
    }
}
