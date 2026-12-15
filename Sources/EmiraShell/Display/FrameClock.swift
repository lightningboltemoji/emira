import Foundation
import EmiraCore

// Only the protocol, so the `Runtime` can gate the clock without importing AppKit.

/// `start` and `stop` are idempotent. `dt` is the time since the previous delivered tick, and `start`
/// resets it: a first tick carrying the idle seconds would teleport every spring to its target.
@MainActor
public protocol FrameClock: AnyObject {
    func start(sink: EventSink)

    func stop()
}
