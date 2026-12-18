import Foundation
import EmiraMotion

// One display's, carried by its `TransitionSession`, so it ends with the cover. A workspace switch is a
// pinch and a dissolve together; a scroll is a pinch alone.

/// What both pinches have. Copied into a pinch as it begins, so a reload shapes the next one, never the
/// one on screen.
public protocol PinchTable: Sendable {
    /// How far each side edge travels in at the bottom, in points.
    var depth: Double { get set }
    /// The pop's ζ: `1` settles without overshoot, less overshoots.
    var dampingRatio: Double { get set }
}

/// A window trip's, under `slide-pinch`. Its timeline follows the spring's period, so retuning the
/// spring carries the pop along with it.
public struct WindowPinch: PinchTable, Equatable, Codable {
    /// Reached at a working area's width of travel, and less for shorter.
    public var depth: Double
    public var dampingRatio: Double

    public init(depth: Double = 80, dampingRatio: Double = 0.62) {
        self.depth = depth
        self.dampingRatio = dampingRatio
    }
}

/// A workspace switch's, under `pinch`.
public struct WorkspacePinch: PinchTable, Equatable, Codable {
    /// `0` dissolves in place.
    public var depth: Double
    public var dampingRatio: Double
    /// Every phase of a switch scales by `duration / referenceDuration`. It's start to settle only at the
    /// default depth and damping: a deeper pinch or a looser pop takes longer.
    public var duration: Double
    /// `0…1`: at `0` the leaving workspace is gone before the other appears, at `1` it goes only once
    /// the other is in. Clamped in the reducer.
    public var overlap: Double

    public init(depth: Double = 80, dampingRatio: Double = 0.62, duration: Double = Pinch.referenceDuration,
                overlap: Double = 1) {
        self.depth = depth
        self.dampingRatio = dampingRatio
        self.duration = duration
        self.overlap = overlap
    }
}

/// The cover's scale about the display's centre: in toward a floor, then the pop back past full size.
public struct Pinch: Sendable, Equatable, Codable {
    private let halfWidth: Double
    let timeline: Timeline
    private var elapsed: Double = 0
    public private(set) var scale: Animator
    private var popped = false

    /// Declared rather than derived, and `PinchTests` holds the default timeline to it, so an edit
    /// that moves the settle has to move this too.
    public static let referenceDuration = 0.55
    /// A window trip's timeline at the default spring: the workspace switch's shape, compressed until a
    /// pinch up to 96 pt deep settles no later than the scroll it rides, since a cover shows stills
    /// until both have. `PinchTests` holds it to that.
    public static let scrollDuration = 0.28

    static let shrinkResponse = 0.24
    static let popAt = 0.16
    static let popResponse = 0.38

    struct Timeline: Sendable, Equatable, Codable {
        let floor: Double
        let shrink: SpringParams
        let popAt: Double
        let pop: SpringParams

        init(depth: Double, duration: Double, dampingRatio: Double, width: Double) {
            let k = duration / Pinch.referenceDuration
            floor = max(0.5, 1 - 2 * depth / max(width, 1))
            shrink = SpringParams(response: Pinch.shrinkResponse * k, dampingRatio: 1)
            popAt = Pinch.popAt * k
            pop = SpringParams(response: Pinch.popResponse * k, dampingRatio: dampingRatio)
        }
    }

    /// One landing on a pinch in flight carries the scale on, position and speed, so a second press
    /// never jumps.
    init(_ timeline: Timeline, width: Double, interrupting previous: Pinch?) {
        self.halfWidth = width / 2
        self.timeline = timeline
        var scale = previous?.scale ?? Animator(value: 1)
        scale.params = timeline.shrink
        scale.retarget(to: timeline.floor)
        self.scale = scale
    }

    /// A workspace switch's.
    public init(switching settings: WorkspacePinch, width: Double, interrupting previous: Pinch?) {
        self.init(Timeline(depth: settings.depth, duration: settings.duration,
                           dampingRatio: settings.dampingRatio, width: width),
                  width: width, interrupting: previous)
    }

    /// A scroll's. Full depth needs a working area's width of `travel`, so a reveal that nudges the
    /// strip a few points barely pulls back.
    public init(scrolling travel: Double, settings: WindowPinch, under spring: SpringParams,
                width: Double, interrupting previous: Pinch?) {
        let depth = settings.depth * min(abs(travel) / max(width, 1), 1)
        let period = SpringParams.smooth.naturalFrequency / max(spring.naturalFrequency, 1e-6)
        self.init(Timeline(depth: depth, duration: Pinch.scrollDuration * period,
                           dampingRatio: settings.dampingRatio, width: width),
                  width: width, interrupting: previous)
    }

    public mutating func advance(by dt: Double) {
        elapsed += dt
        if !popped, elapsed >= timeline.popAt {
            popped = true
            scale.params = timeline.pop
            scale.retarget(to: 1)
        }
        scale.advance(by: dt)
    }

    public var isSettled: Bool {
        popped
            && abs(scale.current - 1) * halfWidth <= Motion.settleEpsilon
            && abs(scale.velocity) * halfWidth <= Motion.settleVelocityEpsilon
    }
}

/// A workspace switch's cross-fade, run beside its pinch. Every workspace the cover draws has a
/// **presence**, `0…1`, which is what its windows are drawn at; a window moving between the two
/// workspaces is drawn whole.
public struct Dissolve: Sendable, Equatable, Codable {
    public let arriving: WorkspaceName
    /// `0`, unless a switch back caught it on its way out.
    private let arrivingFrom: Double
    private let outgoing: [WorkspaceName: Double]
    /// Windows the edit moved from the workspace being left onto the one arriving. They travel under
    /// their own displacement rather than dissolving with either.
    public let movers: Set<WindowId>
    let fadeOut: Span
    let fadeIn: Span
    private var elapsed: Double = 0

    static let fadeStart = 0.04
    static let fadeOutLength = 0.10
    static let fadeInLength = 0.12

    struct Span: Sendable, Equatable, Codable {
        let start: Double
        let length: Double
        var end: Double { start + length }

        func ramp(at t: Double) -> Double {
            let x = min(max((t - start) / length, 0), 1)
            return x * x * (3 - 2 * x)
        }
    }

    /// One landing on a dissolve in flight carries every presence on, so 1→2→3 or 1→2→1 never jumps.
    init(from leaving: WorkspaceName, to arriving: WorkspaceName, movers: Set<WindowId>,
         settings: WorkspacePinch, interrupting previous: Dissolve?) {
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
        // **`overlap` moves the fade out and never the fade in**: from ending where the fade in starts
        // to starting where it ends, so the arriving workspace enters the same way at every overlap.
        let k = settings.duration / Pinch.referenceDuration
        let overlap = min(max(settings.overlap, 0), 1)
        fadeIn = Span(start: (Self.fadeStart + Self.fadeOutLength) * k, length: Self.fadeInLength * k)
        fadeOut = Span(start: (Self.fadeStart + (Self.fadeOutLength + Self.fadeInLength) * overlap) * k,
                       length: Self.fadeOutLength * k)
    }

    mutating func advance(by dt: Double) { elapsed += dt }

    public func presence(of name: WorkspaceName) -> Double {
        if name == arriving {
            return arrivingFrom + (1 - arrivingFrom) * fadeIn.ramp(at: elapsed)
        }
        guard let from = outgoing[name] else { return 0 }
        return from * (1 - fadeOut.ramp(at: elapsed))
    }

    var isSettled: Bool { elapsed >= max(fadeIn.end, fadeOut.end) }
}
