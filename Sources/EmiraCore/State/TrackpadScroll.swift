import Foundation

/// No `gliding` case: after the lift the offset is a spring's, and every question about it answers
/// as for a keyboard scroll. The display is latched at the start from `State.acting()`, since the
/// fingers aren't on any screen.
public enum TrackpadScroll: Sendable, Equatable, Codable {
    case idle
    case dragging(MonitorId)

    public var monitor: MonitorId? {
        guard case .dragging(let id) = self else { return nil }
        return id
    }

    public func holds(_ id: MonitorId?) -> Bool {
        guard case .dragging(let held) = self, let id else { return false }
        return held == id
    }
}
