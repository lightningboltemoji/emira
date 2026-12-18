import EmiraCore
import EmiraMotion

public struct PreviewSprings: Sendable, Equatable {
    public var spring: SpringParams
    public var glide: SpringParams
    /// `nil` unless the window style pinches.
    public var pinch: WindowPinch?

    public init(spring: SpringParams, glide: SpringParams, pinch: WindowPinch? = nil) {
        self.spring = spring
        self.glide = glide
        self.pinch = pinch
    }

    public init(_ config: Config) {
        self.init(spring: config.spring, glide: config.glideSpring,
                  pinch: config.pinches(.window) ? config.windowPinch : nil)
    }
}

/// How the mock's windows arrive. The mock is one workspace with no drawer, so the window trip's style
/// and the cover are the whole of it.
public enum PreviewLanding: Sendable, Equatable {
    case springs
    case cuts
    /// No cover: each window waits on its app, then jumps.
    case staggers

    public init(_ config: Config) {
        if !config.coverMode.covers {
            self = .staggers
        } else {
            self = config.animates(.window) ? .springs : .cuts
        }
    }
}

public struct PreviewMotion: Sendable, Equatable {

    /// Displacements heading to zero; a window with none is where the layout says.
    public private(set) var windows: [WindowId: RectAnimator] = [:]

    private var placed: [WindowId: Rect] = [:]

    private var placedOffset: Double?

    /// A window that waits and then jumps: each on its app with no cover, or all together on a capture
    /// under one that cuts.
    private var pending: [WindowId: Arrival] = [:]

    private struct Arrival: Sendable, Equatable {
        var wait: Double
        let displacement: Rect
    }

    /// Largest window last, and the same every loop: latency that reshuffles reads as noise.
    public static let stagger: [Double] = [0, 0.06, 0.14, 0.21]

    /// One per style: a guide enabled while another is moving mustn't inherit its travel.
    public private(set) var panels: [GuideStyle: RectAnimator] = [:]
    private var placedPanels: [GuideStyle: Rect] = [:]

    /// A scroll's, the daemon's own. Its travel is the beat's, since a take's beats land at rest.
    public private(set) var pinch: Pinch?

    /// The strip's, about the display's centre.
    public var scale: Double { pinch?.scale.current ?? 1 }

    /// What's left of a capture round trip under springs: the cover holds the old picture until it's
    /// paid.
    private var holding: Double = 0

    public init() {}

    public mutating func snap(to state: PreviewState) {
        windows = [:]
        pending = [:]
        holding = 0
        panels = [:]
        pinch = nil
        placed = state.frames
        placedPanels = state.panels
        placedOffset = state.scrollOffset
    }

    /// Keeps whatever is in flight. `head` is a pause before anything moves, as `animation.cover = exact`
    /// pays a capture round trip.
    public mutating func retarget(to state: PreviewState, springs: PreviewSprings,
                                  landing: PreviewLanding = .springs, head: Double = 0) {
        guard state.travel != .hand else { return snap(to: state) }

        switch landing {
        case .cuts:     return head > 0 ? stagger(to: state, head: head, spread: [0]) : snap(to: state)
        case .staggers: return stagger(to: state, head: head)
        case .springs:  break
        }

        let scrolled = placedOffset.map { $0 != state.scrollOffset } ?? false
        // A glide doesn't pinch, as on the desktop.
        if scrolled, state.travel == .springs, let was = placedOffset, let settings = springs.pinch,
           settings.depth > 0 || pinch != nil {
            pinch = Pinch(scrolling: abs(state.scrollOffset - was), settings: settings,
                          under: springs.spring, width: state.workingArea.width, interrupting: pinch)
        }
        for (id, after) in state.frames {
            guard let before = placed[id] else { continue }
            let delta = before.delta(from: after)
            guard delta != .zero else { continue }
            if head > 0 { holding = head }
            let params = state.travel == .glide ? springs.glide : springs.spring
            if windows[id] != nil {
                // Nudged, keeping its speed and its spring. A glide begins from rest, the hand having
                // snapped every frame before it, so it never needs a new spring on an existing animator.
                windows[id]?.nudge(by: delta)
            } else {
                windows[id] = RectAnimator(displacement: delta, params: params)
            }
        }
        windows = windows.filter { state.frames[$0.key] != nil }
        placed = state.frames

        let after = state.panels
        for (style, moved) in after {
            guard let before = placedPanels[style], before != moved else { continue }
            let delta = before.delta(from: moved)
            if panels[style] != nil {
                panels[style]?.nudge(by: delta)
            } else {
                panels[style] = RectAnimator(displacement: delta, params: springs.spring)
            }
        }
        panels = panels.filter { after[$0.key] != nil }
        placedPanels = after
        placedOffset = state.scrollOffset
    }

    private mutating func stagger(to state: PreviewState, head: Double,
                                  spread: [Double] = PreviewMotion.stagger) {
        let moved = state.frames
            .compactMap { id, after -> (WindowId, Rect, Double)? in
                guard let before = placed[id] else { return nil }
                let delta = before.delta(from: after)
                guard delta != .zero else { return nil }
                return (id, delta, after.size.area)
            }
            .sorted { ($0.2, $0.0.raw) < ($1.2, $1.0.raw) }

        for (rank, entry) in moved.enumerated() {
            let wait = head + spread[min(rank, spread.count - 1)]
            pending[entry.0] = Arrival(wait: wait, displacement: entry.1)
        }
        windows = [:]
        pending = pending.filter { state.frames[$0.key] != nil }
        placed = state.frames
        placedOffset = state.scrollOffset
    }

    /// A guide isn't under the cover, so it travels through a head.
    public mutating func advance(by dt: Double) {
        for style in panels.keys { panels[style]?.advance(by: dt) }
        guard holding <= 0 else {
            holding -= dt
            return
        }
        for id in windows.keys {
            windows[id]?.advance(by: dt)
        }
        for id in pending.keys {
            pending[id]?.wait -= dt
            if pending[id]!.wait <= 0 { pending.removeValue(forKey: id) }
        }
        pinch?.advance(by: dt)
    }

    public func guides(of state: PreviewState) -> [GuideFrame] {
        state.guides.map { guide in
            guard let travel = panels[guide.style]?.current else { return guide }
            return guide.on(panel: guide.panel.displaced(by: travel))
        }
    }

    public func frames(of state: PreviewState) -> [WindowId: Rect] {
        state.frames.reduce(into: [:]) { result, entry in
            let (id, frame) = entry
            if let waiting = pending[id] { return result[id] = frame.displaced(by: waiting.displacement) }
            result[id] = windows[id].map { frame.displaced(by: $0.current) } ?? frame
        }
    }

    public func isSettled(epsilon: Double = 0.5, velocityEpsilon: Double = 0.5) -> Bool {
        holding <= 0 && pending.isEmpty
            && windows.values.allSatisfy { $0.isSettled(epsilon: epsilon,
                                                        velocityEpsilon: velocityEpsilon) }
            && panels.values.allSatisfy { $0.isSettled(epsilon: epsilon,
                                                      velocityEpsilon: velocityEpsilon) }
            && pinch?.isSettled ?? true
    }

    public mutating func prune(epsilon: Double = 0.5, velocityEpsilon: Double = 0.5) {
        windows = windows.filter {
            !$0.value.isSettled(epsilon: epsilon, velocityEpsilon: velocityEpsilon)
        }
        if pinch?.isSettled == true { pinch = nil }
    }
}
