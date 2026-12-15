public struct Animator: Sendable, Equatable, Codable {
    public private(set) var current: Double
    public private(set) var velocity: Double
    public private(set) var target: Double
    public var params: SpringParams

    public init(value: Double, params: SpringParams = .smooth) {
        self.current = value
        self.velocity = 0
        self.target = value
        self.params = params
    }

    public mutating func advance(by dt: Double) {
        let next = Spring.step(current: current, velocity: velocity,
                               target: target, params: params, dt: dt)
        current = next.current
        velocity = next.velocity
    }

    public mutating func retarget(to newTarget: Double) {
        target = newTarget
    }

    /// The partner of `retarget(to:)` for a quantity whose origin moved under a fixed destination.
    public mutating func nudge(by delta: Double) {
        current += delta
    }

    /// Hands a quantity driven from outside back to the spring at the velocity it had.
    public mutating func launch(_ velocity: Double) {
        self.velocity = velocity
    }

    public mutating func snap(to value: Double) {
        current = value
        target = value
        velocity = 0
    }

    public func isSettled(epsilon: Double = 1e-3, velocityEpsilon: Double = 1e-3) -> Bool {
        abs(current - target) <= epsilon && abs(velocity) <= velocityEpsilon
    }
}
