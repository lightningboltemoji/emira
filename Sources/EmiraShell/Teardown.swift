import Foundation
import EmiraCore

/// One-shot, so an impatient second Ctrl-C is a no-op rather than a second cascade. The caller silences
/// the event sources first, or the watcher would fight the cascade to the deadline.
@MainActor
public final class Teardown {

    public struct Report: Sendable, Equatable {
        public let windows: Int
        public let unlanded: Int
        public var timedOut: Bool { unlanded > 0 }

        public init(windows: Int, unlanded: Int) {
            self.windows = windows
            self.unlanded = unlanded
        }
    }

    /// Two orders of magnitude over the ~14 ms a real desktop takes.
    public static let defaultDeadline: TimeInterval = 1.5

    private let executor: any Executor
    private let scheduler: any DelayScheduler
    private let deadline: TimeInterval

    private var pending: Set<WindowId> = []
    private var placed = 0
    private var started = false
    private var finished = false
    private var completion: (@MainActor (Report) -> Void)?

    /// `executor` is the truth plane's, not the compositing one: the cover is about to stop existing.
    public init(executor: any Executor, scheduler: any DelayScheduler,
                deadline: TimeInterval = defaultDeadline) {
        self.executor = executor
        self.scheduler = scheduler
        self.deadline = deadline
    }

    /// Calls `finish` exactly once: when every window has answered or the deadline runs out, and at once
    /// for a state with nothing to place.
    public func run(placing state: State, then finish: @escaping @MainActor (Report) -> Void) {
        guard !started else { return }
        started = true
        completion = finish

        let effects = state.cascadeEffects()
        pending = Set(effects.compactMap { effect in
            if case .setFrame(let id, _) = effect { return id } else { return nil }
        })
        placed = pending.count
        guard placed > 0 else { return complete() }

        // Armed *before* the effects go out, so a synchronous executor finds the deadline accounted for;
        // `complete`'s guard makes the later firing a no-op.
        scheduler.schedule(after: deadline) { [weak self] in self?.complete() }
        executor.execute(effects, feedback: EventSink { [weak self] event in self?.absorb(event) })
    }

    /// `axFailed` is an answer too: waiting out the deadline for it would learn nothing.
    private func absorb(_ event: Event) {
        switch event {
        case .axLanded(let id), .axFailed(let id):
            pending.remove(id)
        default:
            return
        }
        if pending.isEmpty { complete() }
    }

    private func complete() {
        guard !finished else { return }
        finished = true
        let finish = completion
        completion = nil
        finish?(Report(windows: placed, unlanded: pending.count))
    }
}
