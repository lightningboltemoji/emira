import Foundation
import EmiraCore

@MainActor
public final class PinFence {

    /// The share of `[animation] hold-timeout` the fence may wait before it answers anyway: a delay, not a
    /// veto. The rest is the teleport's, and a session that times out closes over reals still in flight,
    /// which is worse than a pin briefly under a window.
    public static let share = 0.5

    /// Roughly a refresh: the window server re-stacks on its own schedule, and asking faster only spends
    /// window-list reads on a queue that is already serialised.
    public static let interval: TimeInterval = 0.016

    private let probe: any StackProbe
    private let scheduler: any DelayScheduler
    private let interval: TimeInterval

    /// The transition's deadline, armed at the same moment as the fence's, and read per request so a
    /// reload applies to the next.
    public var holdTimeout: TimeInterval

    private struct Request {
        let generation: Int
        let over: Set<WindowId>
        let band: Rect
        let report: @MainActor () -> Void
        var isActivated = false
    }

    /// The newest per window: `Event.focusConfirmed` names only the window, so an older request's report
    /// would answer the new question with the old reading.
    private var requests: [WindowId: Request] = [:]
    private var generation = 0

    public init(probe: any StackProbe, scheduler: any DelayScheduler = DispatchScheduler(),
                holdTimeout: TimeInterval = Config().holdTimeout,
                interval: TimeInterval = PinFence.interval) {
        self.probe = probe
        self.scheduler = scheduler
        self.holdTimeout = holdTimeout
        self.interval = interval
    }

    /// Reports once `window` is above each of `over` and anything foreign over `band`, or once its `share`
    /// of `holdTimeout` runs out, counted from here so a superseded or refused activation is waited out.
    /// `over` is named because those windows are mostly still on their way into the band. Nothing is
    /// asked until `activated(window)`.
    public func confirm(_ window: WindowId, over: Set<WindowId>, within band: Rect,
                        then report: @escaping @MainActor () -> Void) {
        generation &+= 1
        let mine = generation
        requests[window] = Request(generation: mine, over: over, band: band, report: report)
        scheduler.schedule(after: holdTimeout * Self.share) { [weak self] in
            guard let self, requests[window]?.generation == mine else { return }
            finish(window)
        }
    }

    /// Before this, a clear reading is only the order the desktop had before anything was asked: an app's
    /// windows rise on its own schedule.
    public func activated(_ window: WindowId) {
        guard var request = requests[window], !request.isActivated else { return }
        request.isActivated = true
        requests[window] = request
        ask(window, generation: request.generation)
    }

    private func ask(_ window: WindowId, generation mine: Int) {
        guard let request = requests[window], request.generation == mine else { return }
        probe.isCovered(window, within: request.band, orBy: request.over) { [weak self] covered in
            guard let self, requests[window]?.generation == mine else { return }
            guard covered else { return finish(window) }
            scheduler.schedule(after: interval) { [weak self] in
                self?.ask(window, generation: mine)
            }
        }
    }

    private func finish(_ window: WindowId) {
        requests.removeValue(forKey: window)?.report()
    }
}
