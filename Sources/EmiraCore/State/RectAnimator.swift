import Foundation
import EmiraMotion

// Here rather than in `EmiraMotion`, which is scalar in and scalar out, because `Rect` is.

/// A displacement heading to zero, never a position: before and after a structural edit are two
/// layouts with no shared number to interpolate. Seeded with `before − after`, so the first frame is
/// the old layout exactly.
public struct RectAnimator: Sendable, Equatable, Codable {
    public private(set) var x: Animator
    public private(set) var y: Animator
    public private(set) var width: Animator
    public private(set) var height: Animator

    public init(displacement delta: Rect, params: SpringParams = .smooth) {
        func component(_ value: Double) -> Animator {
            var animator = Animator(value: value, params: params)
            animator.retarget(to: 0)
            return animator
        }
        self.x = component(delta.minX)
        self.y = component(delta.minY)
        self.width = component(delta.width)
        self.height = component(delta.height)
    }

    public var current: Rect {
        Rect(x: x.current, y: y.current, width: width.current, height: height.current)
    }

    public mutating func advance(by dt: Double) {
        x.advance(by: dt)
        y.advance(by: dt)
        width.advance(by: dt)
        height.advance(by: dt)
    }

    public mutating func nudge(by delta: Rect) {
        x.nudge(by: delta.minX)
        y.nudge(by: delta.minY)
        width.nudge(by: delta.width)
        height.nudge(by: delta.height)
    }

    public func isSettled(epsilon: Double, velocityEpsilon: Double) -> Bool {
        x.isSettled(epsilon: epsilon, velocityEpsilon: velocityEpsilon)
            && y.isSettled(epsilon: epsilon, velocityEpsilon: velocityEpsilon)
            && width.isSettled(epsilon: epsilon, velocityEpsilon: velocityEpsilon)
            && height.isSettled(epsilon: epsilon, velocityEpsilon: velocityEpsilon)
    }
}
