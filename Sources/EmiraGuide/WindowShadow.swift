import AppKit
import QuartzCore

// A window's picture doesn't carry its shadow, so whatever stands in for one casts its own.

public struct WindowShadow: Sendable, Equatable {

    public let opacity: Float
    /// σ of the Gaussian, in points, which is exactly what `CALayer.shadowRadius` is.
    public let radius: Double
    /// Down is positive.
    public let drop: Double

    public init(opacity: Float, radius: Double, drop: Double) {
        self.opacity = opacity
        self.radius = radius
        self.drop = drop
    }

    public static let focused = WindowShadow(opacity: 0.71, radius: 20, drop: 17.5)
    public static let unfocused = WindowShadow(opacity: 0.46, radius: 8, drop: 6.5)

    public static func of(focused: Bool) -> WindowShadow { focused ? .focused : .unfocused }

    public func scaled(by k: Double) -> WindowShadow {
        WindowShadow(opacity: opacity, radius: radius * k, drop: drop * k)
    }

    /// The caller owns the silhouette: a layer that paints nothing must set its own `shadowPath`.
    @MainActor public func apply(to layer: CALayer) {
        layer.shadowColor = NSColor.black.cgColor
        layer.shadowOpacity = opacity
        layer.shadowRadius = radius
        layer.shadowOffset = CGSize(width: 0, height: -drop)
    }

    public var reach: Double { radius * 3 + drop }

    public static let maxReach = max(focused.reach, unfocused.reach)
}
