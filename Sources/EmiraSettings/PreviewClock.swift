import AppKit
import QuartzCore

// The link is paused rather than invalidated between runs, so the next drag starts on the following
// refresh instead of building one.

@MainActor
final class PreviewClock: NSObject {

    /// So a stall advances a spring by one clamped step rather than past its target.
    static let maxFrameStep: Double = 0.1

    private var screen: NSScreen
    private var link: CADisplayLink?
    private var lastTimestamp: CFTimeInterval?
    private let onFrame: @MainActor (Double) -> Void

    private(set) var isRunning = false

    init(screen: NSScreen, onFrame: @escaping @MainActor (Double) -> Void) {
        self.screen = screen
        self.onFrame = onFrame
        super.init()
    }

    func start() {
        guard !isRunning else { return }
        isRunning = true
        lastTimestamp = nil
        let link = self.link ?? makeLink()
        self.link = link
        link.isPaused = false
    }

    func stop() {
        guard isRunning else { return }
        isRunning = false
        link?.isPaused = true
    }

    func move(to screen: NSScreen) {
        guard screen != self.screen else { return }
        self.screen = screen
        link?.invalidate()
        link = nil
        guard isRunning else { return }
        let link = makeLink()
        self.link = link
        link.isPaused = false
    }

    func invalidate() {
        link?.invalidate()
        link = nil
        isRunning = false
    }

    private func makeLink() -> CADisplayLink {
        let link = screen.displayLink(target: self, selector: #selector(tick))
        link.add(to: .main, forMode: .common)
        return link
    }

    @objc private func tick(_ link: CADisplayLink) {
        let now = link.timestamp
        defer { lastTimestamp = now }
        guard let last = lastTimestamp else { return }
        onFrame(min(now - last, Self.maxFrameStep))
    }
}
