import Dispatch
import Foundation

/// Each item runs at most once, in schedule order when delays are equal. No cancellation: a retry that
/// has become pointless finds out when it runs.
@MainActor
public protocol DelayScheduler: AnyObject {
    func schedule(after seconds: TimeInterval, _ work: @escaping @MainActor () -> Void)
}

@MainActor
public final class DispatchScheduler: DelayScheduler {

    public init() {}

    public func schedule(after seconds: TimeInterval, _ work: @escaping @MainActor () -> Void) {
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) {
            MainActor.assumeIsolated { work() }
        }
    }
}

/// Apart from `DelayScheduler` because it never ends, which a test's "run everything pending" loop could
/// never drain. `start` replaces any tick already running, `stop` is idempotent, and a tick after `stop`
/// is a bug: teardown has decided the desktop is no longer ours.
@MainActor
public protocol Heartbeat: AnyObject {
    func start(every seconds: TimeInterval, _ tick: @escaping @MainActor () -> Void)
    func stop()
}

/// A timer rather than a self-rescheduling `asyncAfter` chain, so cancellation is synchronous and total.
@MainActor
public final class DispatchHeartbeat: Heartbeat {

    private var timer: (any DispatchSourceTimer)?

    public init() {}

    public func start(every seconds: TimeInterval, _ tick: @escaping @MainActor () -> Void) {
        stop()
        let timer = DispatchSource.makeTimerSource(queue: .main)
        // In proportion to the period: a fixed second of slack would swallow a sub-second poll whole.
        timer.schedule(deadline: .now() + seconds, repeating: seconds,
                       leeway: .milliseconds(Int(seconds * 1000 / 3)))
        timer.setEventHandler {
            MainActor.assumeIsolated { tick() }
        }
        timer.resume()
        self.timer = timer
    }

    public func stop() {
        timer?.cancel()
        timer = nil
    }
}
