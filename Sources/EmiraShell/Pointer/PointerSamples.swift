import EmiraCore
import Foundation

/// Holds the order in which `PointerFocus` and `PointerWake` see a sample.
@MainActor
public final class PointerSamples {

    private let focus: PointerFocus
    private let wake: PointerWake

    public init(focus: PointerFocus, wake: PointerWake) {
        self.focus = focus
        self.wake = wake
    }

    /// Focus before wake: focus tells the waking sample by `State.pointer.isCursorHidden`, which the wake
    /// is about to clear.
    public func pointerMoved(to point: Point) {
        focus.pointerMoved(to: point)
        wake.pointerMoved(to: point)
    }

    public func pointerWarped(to point: Point) {
        focus.pointerWarped(to: point)
        wake.reanchor()
    }
}
