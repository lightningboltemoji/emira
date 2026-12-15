import EmiraCore

/// One window as a cover draws it this frame, for `watch presentation`.
public struct DrawnWindow: Sendable, Equatable {
    public let window: WindowId
    /// In core coordinates, after its displacement and the cover's scale.
    public let frame: Rect
    /// `0` for a window the cover hides (dissolved, or never filmed) while the real one is behind it.
    public let opacity: Double
    /// Whether its stand-in casts the key window's shadow.
    public let focused: Bool
    public let cornerRadius: Double

    public init(window: WindowId, frame: Rect, opacity: Double, focused: Bool, cornerRadius: Double) {
        self.window = window
        self.frame = frame
        self.opacity = opacity
        self.focused = focused
        self.cornerRadius = cornerRadius
    }
}

extension Rect {
    func scaled(by factor: Double, about center: Point) -> Rect {
        Rect(x: center.x + (minX - center.x) * factor, y: center.y + (minY - center.y) * factor,
             width: width * factor, height: height * factor)
    }
}
