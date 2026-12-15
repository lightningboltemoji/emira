import EmiraCore
import Foundation

// A threshold, because a mouse on a desk jitters and a resting trackpad finger jitters more: unhiding on
// a single sample would make the feature look broken.

@MainActor
public final class PointerWake {

    /// Measured from the anchor rather than summed along the path: jitter in place would sum to a wake
    /// given enough seconds.
    public static let distance: Double = 4

    private let sink: EventSink

    /// `nil` until the first sample after a hide.
    private var anchor: Point?

    private var isArmed = false

    public init(sink: EventSink) {
        self.sink = sink
    }

    public func setArmed(_ armed: Bool) {
        isArmed = armed
        reanchor()
    }

    /// After a warp, or the next jitter would measure hundreds of points and unhide at once. Doesn't arm:
    /// a warp with nothing hidden mustn't start the watching.
    public func reanchor() {
        anchor = nil
    }

    /// Reported once, then disarmed, or a drag would go through the pump at the refresh rate.
    public func pointerMoved(to point: Point) {
        guard isArmed else { return }
        guard let anchor else {
            self.anchor = point
            return
        }
        guard point.distance(to: anchor) > Self.distance else { return }
        setArmed(false)
        sink(.pointerWoke)
    }
}
