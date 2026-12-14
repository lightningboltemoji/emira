import Foundation
import EmiraMotion

// A workspace switch drawn as a pinch (`[animation] workspace = "pinch"`): the strip shrinks toward the
// display's centre, the workspace left fades out before the arriving one fades in, and the strip pops back.
// One display's, carried by its `TransitionSession`, so it ends with the cover.

/// One display's pinch in flight. Every workspace the cover draws has a **presence**, `0…1`, which is what
/// its windows are drawn at; a window moving between the two workspaces is drawn whole.
public struct Pinch: Sendable, Equatable, Codable {
    /// The workspace coming on screen.
    public let arriving: WorkspaceName
    /// Its presence when this pinch began — `0`, unless a switch back caught it on its way out.
    private let arrivingFrom: Double
    /// Every other workspace still visible when this pinch began, at the presence it had then.
    private let outgoing: [WorkspaceName: Double]
    /// Windows the edit moved from the workspace being left onto the one arriving. They travel under
    /// their own displacement rather than dissolving with either.
    public let movers: Set<WindowId>
    /// Half the display's width — how far the edge moves per unit of scale.
    private let halfWidth: Double
    private var elapsed: Double = 0
    /// The strip's scale about the display's centre: down to the floor, then back to `1`.
    public private(set) var scale: Animator
    private var popped = false

    /// How far each side edge travels in at the bottom of the pinch, in points.
    static let inset = 80.0
    static let shrink = SpringParams(response: 0.24, dampingRatio: 1)
    /// When the strip is let go, and the underdamped spring that takes it back — the pop.
    static let popAt = 0.16
    static let pop = SpringParams(response: 0.38, dampingRatio: 0.62)
    /// The fade out ends where the fade in begins: the two workspaces are never on screen together.
    static let fadeOut = (start: 0.04, duration: 0.10)
    static let fadeIn = (start: 0.14, duration: 0.12)

    /// Begin a pinch from `leaving` to `arriving` on a display `width` points wide. A switch landing on a
    /// pinch already in flight carries it on — every workspace from the presence it has now, the scale
    /// from where it is at the speed it is going — so a quick 1→2→3, or 1→2→1, never jumps.
    init(from leaving: WorkspaceName, to arriving: WorkspaceName, movers: Set<WindowId>,
         width: Double, interrupting previous: Pinch?) {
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
        var scale = previous?.scale ?? Animator(value: 1)
        scale.params = Self.shrink
        scale.retarget(to: max(0.5, 1 - 2 * Self.inset / max(width, 1)))
        self.scale = scale
    }

    mutating func advance(by dt: Double) {
        elapsed += dt
        if !popped, elapsed >= Self.popAt {
            popped = true
            scale.params = Self.pop
            scale.retarget(to: 1)
        }
        scale.advance(by: dt)
    }

    /// What `name`'s windows are drawn at now.
    public func presence(of name: WorkspaceName) -> Double {
        if name == arriving {
            return arrivingFrom + (1 - arrivingFrom) * Self.ramp(elapsed, Self.fadeIn)
        }
        guard let from = outgoing[name] else { return 0 }
        return from * (1 - Self.ramp(elapsed, Self.fadeOut))
    }

    /// Popped, both fades over, and back at full size to within half a point at the display's edge.
    var isSettled: Bool {
        popped && elapsed >= Self.fadeIn.start + Self.fadeIn.duration
            && elapsed >= Self.fadeOut.start + Self.fadeOut.duration
            && abs(scale.current - 1) * halfWidth <= Motion.settleEpsilon
            && abs(scale.velocity) * halfWidth <= Motion.settleVelocityEpsilon
    }

    /// A smoothstep from `0` to `1` over `window`.
    private static func ramp(_ t: Double, _ window: (start: Double, duration: Double)) -> Double {
        let x = min(max((t - window.start) / window.duration, 0), 1)
        return x * x * (3 - 2 * x)
    }
}
