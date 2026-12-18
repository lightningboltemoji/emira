import Foundation
import EmiraCore

public struct EventSink: Sendable {
    private let send: @MainActor @Sendable (Event) -> Void

    public init(_ send: @escaping @MainActor @Sendable (Event) -> Void) {
        self.send = send
    }

    @MainActor public func callAsFunction(_ event: Event) { send(event) }
}

@MainActor
public protocol Executor: AnyObject {
    /// One event's worth of effects, in order and never empty, since a tick's layer blits must land in
    /// one `CATransaction` to reach the screen as one frame. Returns without blocking.
    func execute(_ effects: [Effect], feedback: EventSink)
}

/// `.simulate` acks every effect at once, inside `execute`, as an infinitely fast system would: the
/// harshest test of the pump's non-re-entrancy.
@MainActor
public final class MockExecutor: Executor {
    public enum Mode: Sendable, Equatable {
        case record
        case simulate
    }

    public let mode: Mode

    public private(set) var batches: [[Effect]] = []

    public init(mode: Mode = .record) {
        self.mode = mode
    }

    public var effects: [Effect] { batches.flatMap { $0 } }

    public func reset() { batches.removeAll() }

    public func execute(_ effects: [Effect], feedback: EventSink) {
        batches.append(effects)
        guard mode == .simulate else { return }
        for effect in effects { ack(effect, to: feedback) }
    }

    private func ack(_ effect: Effect, to feedback: EventSink) {
        switch effect {
        case .setFrame(let id, _), .park(let id, _):
            feedback(.axLanded(id))

        case .capture(_, let id, _):
            feedback(.captureReady(id))

        // `.ours`, as the live path marks it: an ack the policy could refuse would fight the core the
        // mock stands in for.
        case .focus(let id), .restoreFocus(let id):
            feedback(.focusChanged(id, origin: .ours))

        case .focusNothing:
            feedback(.appActivated)

        case .confirmFocus(let id, _, _):
            feedback(.focusChanged(id, origin: .ours))
            feedback(.focusConfirmed(id))

        case .beginTransition(let monitor, _):
            feedback(.coverOnScreen(monitor))

        case .endTransition(let monitor, _):
            feedback(.crossfadeDone(monitor))

        // No reply by contract: blits and the standing sets are writes the core is never told landed, a
        // close is the app's to refuse, a hide is answered only by the user moving the mouse, a warp
        // posts nothing, and `exec` must spawn nothing from a replayed log. An `override` comes back as
        // `configChanged` by its own path.
        case .extendCover, .elevateLayer, .setLayerFrame, .setLayerOpacity, .setCoverScale, .hideLayer,
             .refreshLayer, .setHoists,
             .setPeeks, .setScrims, .setTarp, .setDesktopShown, .setCoverClearing, .keepStills,
             .raise, .closeWindow, .setCursorHidden, .warpPointer, .exec, .override:
            break
        }
    }
}
