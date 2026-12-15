import Foundation
import EmiraMotion

// One display's, carried by its `TransitionSession`, so it ends with the cover.

/// Copied into a pinch as it begins, so a reload shapes the next one, never the one on screen.
public struct PinchSettings: Sendable, Equatable, Codable {
    /// How far each side edge travels in at the bottom of the pinch, in points. `0` dissolves in place.
    public var depth: Double
    /// Every phase scales by `duration / referenceDuration`. It's start to settle only at the default
    /// depth and damping: a deeper pinch or a looser pop takes longer.
    public var duration: Double
    /// `0…1`: at `0` the leaving workspace is gone before the other appears, at `1` it goes only once
    /// the other is in. Clamped in the reducer.
    public var overlap: Double
    /// The pop's ζ: `1` settles without overshoot, less overshoots.
    public var dampingRatio: Double

    public init(depth: Double = 80, duration: Double = Pinch.referenceDuration, overlap: Double = 0,
                dampingRatio: Double = 0.62) {
        self.depth = depth
        self.duration = duration
        self.overlap = overlap
        self.dampingRatio = dampingRatio
    }
}

/// One display's pinch in flight. Every workspace the cover draws has a **presence**, `0…1`, which is what
/// its windows are drawn at; a window moving between the two workspaces is drawn whole.
public struct Pinch: Sendable, Equatable, Codable {
    public let arriving: WorkspaceName
    /// `0`, unless a switch back caught it on its way out.
    private let arrivingFrom: Double
    private let outgoing: [WorkspaceName: Double]
    /// Windows the edit moved from the workspace being left onto the one arriving. They travel under
    /// their own displacement rather than dissolving with either.
    public let movers: Set<WindowId>
    private let halfWidth: Double
    let timeline: Timeline
    private var elapsed: Double = 0
    public private(set) var scale: Animator
    private var popped = false

    /// Declared rather than derived, and `PinchTests` holds the default timeline to it, so an edit
    /// that moves the settle has to move this too.
    public static let referenceDuration = 0.55

    static let shrinkResponse = 0.24
    static let popAt = 0.16
    static let popResponse = 0.38
    static let fadeStart = 0.04
    static let fadeOutLength = 0.10
    static let fadeInLength = 0.12

    struct Timeline: Sendable, Equatable, Codable {
        let floor: Double
        let shrink: SpringParams
        let popAt: Double
        let pop: SpringParams
        let fadeOut: Span
        let fadeIn: Span

        /// **`overlap` moves the fade out and never the fade in**: from ending where the fade in starts to
        /// starting where it ends, so the arriving workspace enters the same way at every overlap.
        init(_ settings: PinchSettings, width: Double) {
            let k = settings.duration / Pinch.referenceDuration
            let overlap = min(max(settings.overlap, 0), 1)
            floor = max(0.5, 1 - 2 * settings.depth / max(width, 1))
            shrink = SpringParams(response: Pinch.shrinkResponse * k, dampingRatio: 1)
            popAt = Pinch.popAt * k
            pop = SpringParams(response: Pinch.popResponse * k, dampingRatio: settings.dampingRatio)
            fadeIn = Span(start: (Pinch.fadeStart + Pinch.fadeOutLength) * k,
                          length: Pinch.fadeInLength * k)
            fadeOut = Span(start: (Pinch.fadeStart + (Pinch.fadeOutLength + Pinch.fadeInLength) * overlap) * k,
                           length: Pinch.fadeOutLength * k)
        }
    }

    struct Span: Sendable, Equatable, Codable {
        let start: Double
        let length: Double
        var end: Double { start + length }

        func ramp(at t: Double) -> Double {
            let x = min(max((t - start) / length, 0), 1)
            return x * x * (3 - 2 * x)
        }
    }

    /// One landing on a pinch in flight carries every presence and the scale on, so 1→2→3 or 1→2→1
    /// never jumps.
    init(from leaving: WorkspaceName, to arriving: WorkspaceName, movers: Set<WindowId>,
         width: Double, settings: PinchSettings, interrupting previous: Pinch?) {
        let presence = { (name: WorkspaceName) -> Double in
            previous?.presence(of: name) ?? (name == leaving ? 1 : 0)
        }
        let present = Set([leaving]).union(previous.map { [$0.arriving] + $0.outgoing.keys } ?? [])
        var outgoing: [WorkspaceName: Double] = [:]
        for name in present where name != arriving {
            let from = presence(name)
            if from > 0 { outgoing[name] = from }
        }
        self.arriving = arriving
        self.arrivingFrom = presence(arriving)
        self.outgoing = outgoing
        self.movers = movers
        self.halfWidth = width / 2
        self.timeline = Timeline(settings, width: width)
        var scale = previous?.scale ?? Animator(value: 1)
        scale.params = timeline.shrink
        scale.retarget(to: timeline.floor)
        self.scale = scale
    }

    mutating func advance(by dt: Double) {
        elapsed += dt
        if !popped, elapsed >= timeline.popAt {
            popped = true
            scale.params = timeline.pop
            scale.retarget(to: 1)
        }
        scale.advance(by: dt)
    }

    public func presence(of name: WorkspaceName) -> Double {
        if name == arriving {
            return arrivingFrom + (1 - arrivingFrom) * timeline.fadeIn.ramp(at: elapsed)
        }
        guard let from = outgoing[name] else { return 0 }
        return from * (1 - timeline.fadeOut.ramp(at: elapsed))
    }

    var isSettled: Bool {
        popped && elapsed >= max(timeline.fadeIn.end, timeline.fadeOut.end)
            && abs(scale.current - 1) * halfWidth <= Motion.settleEpsilon
            && abs(scale.velocity) * halfWidth <= Motion.settleVelocityEpsilon
    }
}
