import Foundation

/// AX reports that a window resized, never who resized it, and our own writes look the same, so a
/// frame change is the user's only while their hand is on it: latched while the button is down, and
/// only the first window to move, so a stackmate's clamp doesn't read as a second resize.
public enum Drag: Sendable, Equatable, Codable {
    case idle

    case armed

    /// `from` is where it stood when the hand took it, which tells a resize from a carry.
    case subject(WindowId, from: Rect)

    public var subject: WindowId? {
        guard case .subject(let id, _) = self else { return nil }
        return id
    }

    public var grabbedAt: Rect? {
        guard case .subject(_, let frame) = self else { return nil }
        return frame
    }

    /// False once a subject is latched: a second window moving under one press is being pushed, not
    /// dragged.
    public var isArmed: Bool { self == .armed }
}
