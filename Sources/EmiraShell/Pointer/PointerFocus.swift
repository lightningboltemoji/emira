import EmiraCore
import Foundation

/// Holds a `() -> State` reader rather than living in `WorldWatcher`, which holds no core state.
@MainActor
public final class PointerFocus {

    private let state: @MainActor () -> State
    private let sink: EventSink

    /// Kept here rather than read off `State`: copying a `State` per sample to find the setting off is
    /// the very cost being avoided.
    public var isEnabled = false

    private var current: WindowId?

    public init(state: @escaping @MainActor () -> State, sink: EventSink) {
        self.state = state
        self.sink = sink
    }

    public func pointerMoved(to point: Point) {
        guard isEnabled else { return }
        let state = state()
        let hit = state.world.window(at: point)
        // Tracked before either refusal below, so a suspended interval leaves the baseline current.
        defer { current = hit }
        // Asked of the display under the hand: a cover on another screen says nothing about this one.
        guard !state.motion.isCovered(on: state.world.monitor(at: point)) else { return }
        // The strip may have scrolled under a hidden pointer, so the motion that ends a hide only wakes.
        guard !state.pointer.isCursorHidden else { return }
        guard let hit, hit != current else { return }
        sink(.pointerEntered(hit))
    }

    /// `World.window(at:)` prefers a float to the tiled window beneath it, so without a rebase a float
    /// over the target's centre would take the focus the warp delivered.
    public func pointerWarped(to point: Point) {
        guard isEnabled else { return }
        current = state().world.window(at: point)
    }
}
