import Foundation
import EmiraCore

@MainActor
public final class Runtime {

    public private(set) var state: State

    private let executor: any Executor

    /// `nil` where ticks are driven by hand.
    private let clock: (any FrameClock)?

    /// `nil` for an unbounded transition.
    private let hold: (any HoldTimer)?

    private var queue: [Event] = []

    /// An index rather than `removeFirst()`, so draining a burst stays O(n).
    private var head = 0

    /// Module-visible so a test can assert an observer is never called mid-drain.
    private(set) var isPumping = false

    private var clockRunning = false

    /// The retarget generation each display's deadline was armed against; absent when none is.
    private var holdArmedFor: [MonitorId: UInt64] = [:]

    /// `state` defaults to empty: the daemon boots by dispatching events.
    public init(state: State = State(), executor: any Executor,
                clock: (any FrameClock)? = nil, hold: (any HoldTimer)? = nil) {
        self.state = state
        self.executor = executor
        self.clock = clock
        self.hold = hold
    }

    public private(set) lazy var sink = EventSink { [weak self] event in self?.dispatch(event) }

    /// Fires every drain rather than on change: `State` is too large to diff at 120 Hz. An observer must
    /// not `dispatch` from here, which would drain again and re-notify.
    public var onStateChanged: (@MainActor (State) -> Void)?

    public var onReduce: (@MainActor (Event, [Effect]) -> Void)?

    public func dispatch(_ event: Event) {
        queue.append(event)
        guard !isPumping else { return }
        pump()
        // Outside the drain, so a clock whose `start` delivers a tick synchronously re-enters `dispatch`
        // cleanly.
        syncTimeSources()
        // Last, so an observer sees a state whose effects are issued *and* whose clock and deadline
        // already match it.
        onStateChanged?(state)
    }

    private func pump() {
        isPumping = true
        defer { isPumping = false }
        while head < queue.count {
            let event = queue[head]
            head += 1
            let (next, effects) = Engine.reduce(state, event)
            state = next
            onReduce?(event, effects)
            if !effects.isEmpty {
                executor.execute(effects, feedback: sink)
            }
        }
        queue.removeAll(keepingCapacity: true)
        head = 0
    }

    private func syncTimeSources() {
        syncClock()
        syncHold()
    }

    /// On `needsFrames`, not `isCovered`: the session opens a few milliseconds before the cover is up,
    /// so starting then buys the display link its spin-up time and the first covered frame lands on the
    /// next refresh.
    private func syncClock() {
        guard let clock else { return }
        let wanted = state.motion.needsFrames
        guard wanted != clockRunning else { return }
        clockRunning = wanted                   // set first: a synchronous tick from `start` re-enters
        if wanted { clock.start(sink: sink) } else { clock.stop() }
    }

    /// Re-armed on every redirect, not only as a session opens: an interrupt (a second `focus`
    /// mid-scroll) extends the motion without opening a session, and a stuck transition receives no
    /// commands, so re-arming weakens nothing. A redirect is the display's `retargetGeneration`, since a
    /// resize re-aims a transition without moving the offset. Not `needsFrames`, which a focus ring would
    /// use to extend a hung transition's hold.
    ///
    /// A display under a hand isn't in flight: the deadline bounds a wait on an app, and nothing is
    /// written until the lift, whose aim arms it fresh.
    private func syncHold() {
        guard let hold else { return }
        let inFlight = state.motion.transitioningMonitors
            .filter { !state.trackpadScroll.holds($0) }
        for monitor in Array(holdArmedFor.keys) where !inFlight.contains(monitor) {
            holdArmedFor[monitor] = nil
            hold.cancel(on: monitor)
        }
        for monitor in inFlight {
            let generation = state.motion.retargetGeneration(of: monitor)
            guard holdArmedFor[monitor] != generation else { continue }
            holdArmedFor[monitor] = generation
            hold.arm(after: state.config.holdTimeout, on: monitor, sink: sink)
        }
    }
}
