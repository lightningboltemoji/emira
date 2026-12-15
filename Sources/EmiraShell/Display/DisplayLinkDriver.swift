import AppKit
import QuartzCore
import EmiraCore

/// `NSObject` only because `NSScreen.displayLink(target:selector:)` is a target/action API.
@MainActor
public final class DisplayLinkDriver: NSObject, FrameClock {

    /// A longer stall finishes the animation late rather than jumping it.
    public static let maxFrameStep: Double = 0.1

    private var screen: NSScreen
    private var link: CADisplayLink?
    private var sink: EventSink?
    private var lastTimestamp: CFTimeInterval?

    /// Runs on the frame boundary, ahead of that frame's tick, for input sampled at another rate whose
    /// only consumer is the frame.
    public var onFrame: (@MainActor () -> Void)?

    public init(screen: NSScreen) {
        self.screen = screen
        super.init()
    }

    public func start(sink: EventSink) {
        self.sink = sink
        lastTimestamp = nil
        let link = self.link ?? makeLink()
        self.link = link
        link.isPaused = false
    }

    public func stop() {
        link?.isPaused = true
        sink = nil
    }

    /// The link is invalidated, not paused: one for a display that has gone never fires again.
    /// Unconditional, since AppKit hands out fresh `NSScreen`s on every reconfiguration.
    public func retarget(to screen: NSScreen) {
        link?.invalidate()
        link = nil
        lastTimestamp = nil
        self.screen = screen
        guard sink != nil else { return }        // not running; the next `start` builds it
        let link = makeLink()
        self.link = link
        link.isPaused = false
    }

    private func makeLink() -> CADisplayLink {
        let link = screen.displayLink(target: self, selector: #selector(step(_:)))
        // `.common` so ticks keep arriving during event tracking, when a scroll must not freeze.
        link.add(to: .main, forMode: .common)
        return link
    }

    @objc private func step(_ link: CADisplayLink) {
        guard let sink else { return }          // stopped between the link firing and this call
        onFrame?()
        let now = link.timestamp
        let dt = lastTimestamp.map { now - $0 } ?? link.duration
        lastTimestamp = now
        sink(.tick(dt: min(max(dt, 0), Self.maxFrameStep)))
    }
}
