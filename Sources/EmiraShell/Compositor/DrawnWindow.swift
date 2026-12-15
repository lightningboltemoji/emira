import EmiraCore

/// One window as a cover draws it this frame: what `watch presentation` publishes, before the window
/// server's number is put to it. During a transition this is the only true answer to where a window
/// is, because the real one has already teleported behind the cover.
public struct DrawnWindow: Sendable, Equatable {
    public let window: WindowId
    /// Where it is drawn, in core coordinates, after its displacement and the cover's scale.
    public let frame: Rect
    /// How much of it shows, `0…1`. `0` for a window the cover stands in for and shows nowhere — hidden,
    /// dissolved, or never filmed — while the real one is somewhere behind it.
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
    /// Where a layer placed at this rect lands when the layer holding it is scaled by `factor` about
    /// `center` — a pinch's strip, scaled about the display's centre.
    func scaled(by factor: Double, about center: Point) -> Rect {
        Rect(x: center.x + (minX - center.x) * factor, y: center.y + (minY - center.y) * factor,
             width: width * factor, height: height * factor)
    }
}
