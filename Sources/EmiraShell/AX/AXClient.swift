import ApplicationServices
import Dispatch
import EmiraCore
import Foundation

@MainActor
public final class AXClient {

    /// About 20× the slowest measured landing (14 ms, slow Chrome included), and well inside the ~1 s
    /// hold timeout that would otherwise be the only thing to notice a hung app.
    public static let defaultTimeout: Float = 0.25

    /// For a call that always outlasts `defaultTimeout`, so asking again would never answer it. It holds
    /// its app's lane as long, with that app's writes queued behind it.
    nonisolated public static let patientTimeout: Float = 1.5

    private struct Lane {
        let application: AXApplication
        let queue: DispatchQueue
    }

    private var lanes: [pid_t: Lane] = [:]

    /// A timeout set on an application element stops there, and a window element obtained through it
    /// waits the system's 1.5 s.
    public init(timeout: Float = AXClient.defaultTimeout) {
        AXUIElementSetMessagingTimeout(AXUIElementCreateSystemWide(), timeout)
    }

    public func perform<T: Sendable>(
        app pid: pid_t,
        _ work: @escaping @Sendable (AXApplication) -> T,
        then completion: @escaping @MainActor @Sendable (T) -> Void
    ) {
        let lane = lane(for: pid)
        lane.queue.async {
            let result = work(lane.application)
            Task { @MainActor in completion(result) }
        }
    }

    public func application(for pid: pid_t) -> AXApplication {
        lane(for: pid).application
    }

    /// Only once the app has quit: dropping a lane for less leaves its queued work running beside a
    /// new one.
    public func forget(app pid: pid_t) {
        lanes[pid] = nil
    }

    public var laneCount: Int { lanes.count }

    private func lane(for pid: pid_t) -> Lane {
        if let existing = lanes[pid] { return existing }
        let lane = Lane(
            application: AXApplication(pid: pid),
            queue: DispatchQueue(label: "xyz.emira.ax.\(pid)", qos: .userInitiated))
        lanes[pid] = lane
        return lane
    }
}
