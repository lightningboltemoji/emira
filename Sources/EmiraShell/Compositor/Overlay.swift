import AppKit
import QuartzCore
import EmiraCore

// The cover's substrate: one borderless, click-through `NSWindow` per display, hosting the layers
// `Reconstruction` builds. Three things are load-bearing. `animationBehavior = .none` with the window
// permanently ordered-in at `alpha 0` — a window ordered front for the first time gets a system
// show-animation, so a raise must be a pure alpha flip. Opacity — any transparency the eye can reach
// is a hole in the guarantee that nothing behind shows while the real windows teleport, so a raise
// stops one 8-bit level short of it and no further (`raisedAlpha`). And the cover is the **display**,
// not the working area: a window's shadow reaches past its own edge, so a cover that stopped at the
// strut would cut every top row's shadow off along the menu bar's lower edge — and show, in the band
// above it, the real windows' shadows from wherever they have already teleported to.
//
// Covering the chrome is safe because nothing of ours is *in* the base there to double with the live
// menu bar: `SurfaceCapturer` drops every window that composites above `level` from the base, so the
// band holds wallpaper and shadow and the real menu bar and Dock draw over it, as they draw over a
// real window's shadow.
//
// A raise is not done when it returns: it is on the glass a refresh later, and `raise(onScreen:)` is
// what says so.

/// One pinned window as a cover has to see it: the box it stands in and the rounding its own corners
/// cut out of that box, both in the overlay's own coordinates. The rounding is a measurement off the
/// window's pixels, so only `Reconstruction` — which holds the plane that films them — can fill it in.
public struct PinSilhouette: Sendable, Equatable {
    public let box: CGRect
    public let radius: CGFloat

    public init(box: CGRect, radius: CGFloat) {
        self.box = box
        self.radius = radius
    }
}

/// A borderless click-through overlay window covering one display, with a layer host for the
/// reconstruction. Created once at launch — a transition raises and fades it, never builds it.
@MainActor
public final class Overlay: NSObject {

    /// The whole display in core (top-left) coordinates — what this overlay covers, and where the
    /// desktop *base* capture is placed.
    public let displayFrame: Rect

    /// Stamped onto every layer so the reconstruction rasterizes at native resolution.
    public let backingScale: CGFloat

    /// The cover's window level. Everything above it composites on top of the cover rather than being
    /// hidden by it — the menu bar (`.mainMenu`) and the Dock — which is the one reader for what
    /// `SurfaceCapturer` must leave out of the base.
    public nonisolated static let level: NSWindow.Level = .floating

    private let screen: NSScreen
    private let geometry: ScreenGeometry
    private let window: NSWindow
    /// The content view's own layer, holding the base, the strip, and — over a pin — the mask that
    /// cuts the pins back out of both (`setClearing`). Clipped to the display.
    private let host: CALayer
    /// The bottom-most layer: the display captured *excluding* the windows this transition animates,
    /// so it carries every window that is not moving, with holes where the moving ones were.
    private let base: CALayer
    /// Everything above the base — the one container `addLayer` fills, so minting and dropping a
    /// transition's stand-ins never touches the photograph under them. Clipped, so a layer sliding off
    /// the strip's end is cut at the screen boundary.
    private let strip: CALayer

    /// The pins this cover is held clear of, so they stay live on top of it (`Effect.setCoverClearing`).
    /// Empty is flush with the display.
    private var clearing: [PinSilhouette] = []

    /// The mask that takes them out, minted on the first pin and kept. A cover clearing nothing has no
    /// mask at all rather than one that passes everything: that is the difference this costs.
    private var cut: CAShapeLayer?

    public private(set) var isRaised = false

    /// Bumped by every raise and every fade, so a fade's completion can tell whether it is still the
    /// current one — otherwise a transition opening mid-fade loses its fresh layers to the old one.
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
        // The window *is* the display, so the base fills it. Any other rect slides the wallpaper.
        base.frame = CGRect(origin: .zero, size: frame.size)
        base.contentsGravity = .resize
        base.contentsScale = screen.backingScaleFactor
        // A fallback, not a look: reaching it means the desktop capture failed.
        base.backgroundColor = NSColor.black.cgColor
        host.addSublayer(base)

        strip = CALayer()
        strip.frame = CGRect(origin: .zero, size: frame.size)
        strip.masksToBounds = true
        strip.contentsScale = screen.backingScaleFactor
        host.addSublayer(strip)

        super.init()

        window.contentView = view
        // Ordered in now and left in forever, or the system's show-animation pops on the first raise.
        orderToFront()
    }

    /// Add a reconstruction layer above the base. Call order is z-order, bottom→top.
    public func addLayer(_ layer: CALayer) {
        strip.addSublayer(layer)
    }

    /// Hold the cover clear of these pins, so each stays live underneath it. **A mask**, because a pin
    /// is a silhouette and not a rectangle: an offscreen pass priced by the cover's bounds and not by
    /// the notch it removes, for as long as one is up on a display with a pin. And the window stops
    /// being opaque, an opaque one being a claim that every pixel of it is ours.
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

    /// What the cover may draw in: the display with every pin's silhouette taken back out of it, as one
    /// even-odd path. `nil` where nothing is pinned, which is a cover with no mask rather than a mask
    /// that lets everything through.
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

    /// Scale the window layers about the display's centre — a pinch. The base holds still: the desktop
    /// is what the strip shrinks away from. Called inside a frame's transaction, so nothing animates it.
    public func setScale(_ scale: CGFloat) {
        strip.transform = CATransform3DMakeScale(scale, scale, 1)
    }

    /// Put this transition's captured desktop behind the window layers, or `nil` for the black fill.
    /// Set at every raise, not once — an out-of-scope window may have moved or closed meanwhile.
    public func setBase(_ image: CGImage?) {
        base.contents = image
    }

    /// A core (top-left, global) rect in the overlay's local layer coordinates.
    public func localRect(_ rect: Rect) -> CGRect {
        geometry.local(rect, in: window.frame)
    }

    /// A core rect in the local coordinates of a *layer* whose frame is the core rect `parent` — what
    /// a nested layer needs (`WindowAnimation.crop`'s still inside its window layer).
    public func localRect(_ rect: Rect, within parent: Rect) -> CGRect {
        geometry.local(rect, within: parent)
    }

    /// What a raised cover holds: one 8-bit level short of opaque. An alpha that rounds to 255 is opaque to
    /// the window server, which stops compositing what is beneath it — a dissolve from there fades through
    /// black, and a video under it comes back dark.
    private static let raisedAlpha: CGFloat = 254.0 / 255.0

    /// Show the cover; `onScreen` fires a refresh later, when the display has shown it. Written through
    /// the animator at zero duration, not as a bare assignment: a direct one would be overwritten by the
    /// next frame of a cross-fade still in flight, where a zero-duration animation replaces that fade
    /// outright. `onScreen` fires at most once, and not at all for a cover replaced or faded first.
    ///
    /// A pure alpha flip and nothing else: an ordering call here is deferred by the window server for
    /// the length of any close animation in flight, and every commit behind it with it.
    public func raise(onScreen: @escaping @MainActor () -> Void) {
        generation &+= 1
        isRaised = true
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0
            window.animator().alphaValue = Self.raisedAlpha
        }
        armFence(onScreen)
    }

    /// Re-take the top of the overlay's level, at the two moments nothing is waiting on the window
    /// server: the build, and every cover that finishes coming down. Never during a raise (`raise`).
    private func orderToFront() {
        window.orderFrontRegardless()
    }

    //
    // The fence has two halves, because each answers a question the other cannot.
    //
    // **Has a frame been shown since the raise?** Nothing in AppKit or Core Animation reports a commit
    // reaching the glass, so the display is asked. `CADisplayLink.targetTimestamp` is when the frame
    // being composed at this callback will be shown, and a commit made before the callback is in that
    // frame or an earlier one — so a frame has been shown once the clock passes it. Two callbacks, one
    // refresh.
    //
    // **Was ours in it?** The display refreshes whether or not the window server is showing what this
    // process commits, and there are stretches where it is not: while an app closes a window, a raise
    // and the layer frames behind it can go untaken for hundreds of milliseconds and then be published
    // in one frame. The display link cannot see that, so the server is asked (`confirmPublished`).

    /// How long the second half may go on asking before the cover is treated as up regardless — the
    /// backstop for a server that answers "not yet" forever. It does **not** bound the ordinary wait:
    /// the read does not return until the raise has been taken, so a deferral is absorbed inside one
    /// asking however long it runs. Inside `[animation] hold-timeout`, which bounds the transition
    /// itself if no answer ever comes.
    private static let publishGrace: CFTimeInterval = 0.75

    /// Fired at most once per raise, then cleared. Non-`nil` ⇒ a fence is armed.
    private var fence: (@MainActor () -> Void)?

    /// When the armed fence stops waiting for the window server and fires anyway.
    private var fenceExpiry: CFTimeInterval = 0

    /// The one question `confirmPublished` asks, off the main thread: the wait is another app's
    /// animation, and its length is not ours to block for. Serial and per display — two answers about
    /// one overlay have no reason to overlap.
    private let inspector = DispatchQueue(label: "xyz.emira.cover.published", qos: .userInteractive)

    /// When the frame carrying the raise reaches the display, latched at the first callback after it.
    /// `nil` while the fence is armed but that callback has yet to arrive.
    private var presentedBy: CFTimeInterval?

    /// Paused between fences, never invalidated — same reasoning as the pump's clock.
    private var fenceLink: CADisplayLink?

    private func armFence(_ onScreen: @escaping @MainActor () -> Void) {
        fence = onScreen
        presentedBy = nil
        fenceExpiry = CACurrentMediaTime() + Self.publishGrace
        let link = fenceLink ?? {
            let made = screen.displayLink(target: self, selector: #selector(fenceStep(_:)))
            // `.common` for the same reason the pump's clock uses it: a transition begun during event
            // tracking must not stall until the tracking ends.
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
        // A frame has been shown since the raise; whether ours was in it is the window server's to say,
        // and the link has nothing left to answer. Paused rather than cancelled: the fence is still
        // armed, and a second half that comes back short of the glass re-arms it.
        link.isPaused = true
        confirmPublished()
    }

    /// Whether the window server has *published* the raise, as opposed to having been told about it.
    /// `CGWindowListCopyWindowInfo` opens by synchronizing this process's pending Core Animation commit,
    /// so it cannot answer before the raise is taken, and the alpha it then reports is what the server
    /// is showing rather than what we last set.
    ///
    /// Off the main thread: the wait is another app's animation and its length is not ours to block for.
    /// Sound here where it is not in `WorldWatcher.reconcile` because nothing is painted while a cover
    /// is `.raising`, so the read contends with no frame commit of ours.
    private func confirmPublished() {
        let mine = generation
        let number = CGWindowID(window.windowNumber)
        // Unreadable is not "not up": the answer is gone, not negative, and stalling the transition on
        // it would trade a cover raised early for one never raised at all.
        let unreadable = Double(Self.raisedAlpha)
        inspector.async { [weak self] in
            let list = CGWindowListCopyWindowInfo([.optionIncludingWindow], number) as? [[String: Any]]
            let published = list?.first?[kCGWindowAlpha as String] as? Double ?? unreadable
            Task { @MainActor in
                self?.publishedAlphaAnswered(published, generation: mine)
            }
        }
    }

    /// One answer from the window server, back on the main actor. A raise superseded while the question
    /// was out owns nothing here — `generation` is what says so, exactly as it does for a fade.
    private func publishedAlphaAnswered(_ alpha: Double, generation asked: Int) {
        guard generation == asked, let fence else { return }
        // At the server's precision: it keeps alpha as a `Float`, and reports back what it rounded to.
        if Float(alpha) < Float(Self.raisedAlpha), CACurrentMediaTime() < fenceExpiry {
            // Taken but not shown. Wait out another refresh before asking again, so a server that
            // answers instantly cannot turn the fence into a spin.
            presentedBy = nil
            fenceLink?.isPaused = false
            return
        }
        cancelFence()
        fence()
    }

    /// Take this overlay off the screen for good — the display it covers has gone, or its geometry
    /// changed and a replacement has been built. The fence link is **invalidated** rather than paused:
    /// it belongs to a screen that may no longer exist, and a paused link keeps this object alive
    /// through its own target.
    public func retire() {
        cancelFence()
        fenceLink?.invalidate()
        fenceLink = nil
        isRaised = false
        generation &+= 1        // a fade still in flight owns nothing now
        window.orderOut(nil)
    }

    /// Cross-fade the cover away over `duration`, which must be positive — `completion` releases the
    /// stills and tears down the layer tree, and that must not ride on whether AppKit schedules a handler
    /// for an animation with no work to do. It runs exactly once per call, always: it acks
    /// `Event.crossfadeDone` back into the pump, so a fade with nothing raised resolves immediately.
    /// `completed == false` means a newer transition raised the overlay mid-fade and owns the layer tree
    /// now — the caller must **not** tear it down.
    public func fadeOut(duration: TimeInterval,
                        completion: @escaping @MainActor (_ completed: Bool) -> Void) {
        // A cover on its way down has nothing left to report having arrived. Dropping the fence rather
        // than firing it keeps `coverOnScreen` a fact about a live cover; the core tolerates either.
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
                // Invisible at alpha 0, so the ordering costs nothing anybody is waiting for.
                self.orderToFront()
                completion(true)
            }
        })
    }
}
