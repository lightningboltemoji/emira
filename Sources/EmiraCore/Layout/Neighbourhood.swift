import Foundation

/// Rides in `LayoutMetrics`, so no query builds its own and gives a second opinion on where a
/// window shows.
public struct Neighbourhood: Sendable, Equatable {
    /// Full bounds, menu bar and Dock included: a window is drawn there too.
    public let frame: Rect
    /// A mirror reports this display's own frame, so it's left out.
    public let others: [Rect]

    public init(frame: Rect, others: [Rect] = []) {
        self.frame = frame
        self.others = others.filter { $0 != frame }
    }

    /// Strictly more of it here than anywhere else: a tie is macOS's to break.
    public func draws(_ window: Rect) -> Bool {
        let here = window.overlapArea(with: frame)
        return here > 0 && others.allSatisfy { window.overlapArea(with: $0) < here }
    }
}
