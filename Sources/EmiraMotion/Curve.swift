import Foundation

public struct SpringParams: Sendable, Equatable, Codable {
    /// Unit mass, so `ω = √k`.
    public var stiffness: Double
    public var damping: Double

    public init(stiffness: Double, damping: Double) {
        self.stiffness = stiffness
        self.damping = damping
    }

    public init(stiffness: Double, dampingRatio zeta: Double) {
        self.stiffness = stiffness
        self.damping = 2 * zeta * stiffness.squareRoot()
    }

    /// SwiftUI's spelling.
    public init(response: Double, dampingRatio zeta: Double) {
        let omega = 2 * Double.pi / response
        self.stiffness = omega * omega
        self.damping = 2 * zeta * omega
    }

    public var naturalFrequency: Double { stiffness.squareRoot() }

    public var dampingRatio: Double {
        let denom = 2 * stiffness.squareRoot()
        return denom > 0 ? damping / denom : 0
    }

    public static func critical(frequency omega: Double) -> SpringParams {
        SpringParams(stiffness: omega * omega, damping: 2 * omega)
    }

    /// Not `critical(frequency: √800)`, the same spring, whose `k` comes back through the square root
    /// as 800.0000000000001 and would print so as the default in `config.example.toml`.
    public static let smooth = SpringParams(stiffness: 800, dampingRatio: 1)
    /// For tests, which need few-frame settles and an underdamped spring. Nothing structural takes it:
    /// two columns trading places would overshoot through each other.
    public static let snappy = SpringParams(response: 0.25, dampingRatio: 0.85)
}

/// For fixed-length fades, which nothing interrupts; window motion is springs.
public enum Easing: Sendable {
    case linear
    case easeIn
    case easeOut
    case easeInOut

    public func callAsFunction(_ t: Double) -> Double {
        let t = min(max(t, 0), 1)
        switch self {
        case .linear:    return t
        case .easeIn:    return t * t * t
        case .easeOut:   return 1 - pow(1 - t, 3)
        case .easeInOut: return t < 0.5 ? 4 * t * t * t : 1 - pow(-2 * t + 2, 3) / 2
        }
    }
}
