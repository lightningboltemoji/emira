import Dispatch
import EmiraCore
import Foundation

/// One deadline per display. `arm` replaces that display's pending one, or a transition redirected
/// mid-flight would be closed by its first deadline; `cancel` is idempotent. A late deadline is harmless:
/// the reducer ignores `holdTimeout` with no session open on that display.
@MainActor
public protocol HoldTimer: AnyObject {
    func arm(after seconds: TimeInterval, on monitor: MonitorId, sink: EventSink)

    func cancel(on monitor: MonitorId)
}

/// A `DispatchWorkItem` rather than a `Task`, because cancellation must be synchronous: a cancelled
/// `Task` still has to reach a suspension point to notice.
@MainActor
public final class DispatchHoldTimer: HoldTimer {

    private var pending: [MonitorId: DispatchWorkItem] = [:]

    public init() {}

    public func arm(after seconds: TimeInterval, on monitor: MonitorId, sink: EventSink) {
        cancel(on: monitor)
        let item = DispatchWorkItem { [weak self] in
            // The main queue *is* the main actor's executor: an assertion, not a hop.
            MainActor.assumeIsolated {
                self?.pending[monitor] = nil
                sink(.holdTimeout(monitor))
            }
        }
        pending[monitor] = item
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: item)
    }

    public func cancel(on monitor: MonitorId) {
        pending.removeValue(forKey: monitor)?.cancel()
    }
}
