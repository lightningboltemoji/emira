import EmiraCore
import EmiraMotion

public struct PreviewSprings: Sendable, Equatable {
    public var scroll: SpringParams
    public var resize: SpringParams
    public var movement: SpringParams
    public var glide: SpringParams
    public var pinch: PinchSettings

    public init(scroll: SpringParams, resize: SpringParams, movement: SpringParams,
                glide: SpringParams, pinch: PinchSettings = PinchSettings()) {
        self.scroll = scroll
        self.resize = resize
        self.movement = movement
        self.glide = glide
        self.pinch = pinch
    }

    public init(_ config: Config) {
        self.init(scroll: config.scrollSpring, resize: config.resizeSpring,
                  movement: config.moveSpring, glide: config.glideSpring, pinch: config.pinch)
    }
}

public struct PreviewMotion: Sendable, Equatable {

    /// Displacements heading to zero; a window with none is where the layout says.
    public private(set) var windows: [WindowId: RectAnimator] = [:]

    private var placed: [WindowId: Rect] = [:]

    private var placedOffset: Double?

    /// Only `animation.transition = off` puts a window here: with no cover, each waits and then jumps.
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

    public init() {}

    public mutating func snap(to state: PreviewState) {
        windows = [:]
        pending = [:]
        panels = [:]
        pinch = nil
        placed = state.frames
        placedPanels = state.panels
        placedOffset = state.scrollOffset
    }

    /// Keeps whatever is in flight. `mode` decides the shape of every arrival: `smooth` springs, `snap`
    /// cuts and `off` staggers. `head` is a pause before anything moves, as `animation.cover = exact`
    /// pays a capture round trip.
    public mutating func retarget(to state: PreviewState, springs: PreviewSprings,
                                  mode: TransitionMode = .smooth, head: Double = 0) {
        guard state.travel != .hand else { return snap(to: state) }

        guard mode != .snap else { return snap(to: state) }

        if mode == .off {
            return stagger(to: state, head: head)
        }

        let scrolled = placedOffset.map { $0 != state.scrollOffset } ?? false
        // A glide doesn't pinch, as on the desktop.
        if scrolled, state.travel == .springs, let was = placedOffset {
            let travel = abs(state.scrollOffset - was)
            if springs.pinch.scrollDepth > 0 || pinch != nil {
                pinch = Pinch(scrolling: travel, settings: springs.pinch, under: springs.scroll,
                              width: state.workingArea.width, interrupting: pinch)
            }
        }
        for (id, after) in state.frames {
            guard let before = placed[id] else { continue }
            let delta = before.delta(from: after)
            guard delta != .zero else { continue }
            let params = springs.spring(for: delta, scrolled: scrolled, travel: state.travel)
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
                panels[style] = RectAnimator(displacement: delta, params: springs.movement)
            }
        }
        panels = panels.filter { after[$0.key] != nil }
        placedPanels = after
        placedOffset = state.scrollOffset
    }

    private mutating func stagger(to state: PreviewState, head: Double) {
        let moved = state.frames
            .compactMap { id, after -> (WindowId, Rect, Double)? in
                guard let before = placed[id] else { return nil }
                let delta = before.delta(from: after)
                guard delta != .zero else { return nil }
                return (id, delta, after.size.area)
            }
            .sorted { ($0.2, $0.0.raw) < ($1.2, $1.0.raw) }

        for (rank, entry) in moved.enumerated() {
            let wait = head + Self.stagger[min(rank, Self.stagger.count - 1)]
            pending[entry.0] = Arrival(wait: wait, displacement: entry.1)
        }
        windows = [:]
        pending = pending.filter { state.frames[$0.key] != nil }
        placed = state.frames
        placedOffset = state.scrollOffset
    }

    public mutating func advance(by dt: Double) {
        for id in windows.keys {
            windows[id]?.advance(by: dt)
        }
        for id in pending.keys {
            pending[id]?.wait -= dt
            if pending[id]!.wait <= 0 { pending.removeValue(forKey: id) }
        }
        for style in panels.keys { panels[style]?.advance(by: dt) }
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
        pending.isEmpty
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

extension PreviewSprings {
    /// An approximation: a beat that scrolls and rearranges in one frame gives both to the scroll, since
    /// splitting one layer's travel across two springs would animate no real quantity.
    func spring(for delta: Rect, scrolled: Bool, travel: Travel) -> SpringParams {
        if travel == .glide { return glide }
        if delta.width != 0 || delta.height != 0 { return resize }
        return scrolled ? scroll : movement
    }
}
