import Foundation
import Testing
import EmiraCore
@testable import EmiraShell

@Suite @MainActor struct RuntimeTests {

    static let display = Rect(x: 0, y: 0, width: 1000, height: 800)

    /// A column is the viewport, so every cross-column focus scrolls and opens a transition.
    static let fullWidth = Config(widthPresets: PresetCycle([.proportion(1.0)]))

    /// Two columns fill the viewport exactly, so a structural edit rearranges the strip without moving
    /// the viewport.
    static let halfWidth = Config(widthPresets: PresetCycle([.proportion(0.5)]))

    static func snapshot(_ raw: UInt64) -> WindowSnapshot {
        WindowSnapshot(id: WindowId(raw), bundleId: "com.test.app", title: "w", role: .standard,
                       frame: Rect(x: 300, y: 300, width: 200, height: 200))
    }

    static func booted(config: Config = Config(), windows: Int = 0) -> State {
        var s = State(config: config)
        (s, _) = Engine.reduce(s, .screensChanged([MonitorInfo(id: MonitorId(1), frame: display)]))
        // Arrivals animate, and a fixture means "here is the desktop", not "here is one mid-transition".
        for i in 0..<max(windows, 0) {
            s = settledAfter(s, .windowCreated(snapshot(UInt64(i + 1))))
        }
        return s
    }

    @discardableResult
    static func runClock(_ clock: ManualFrameClock, budget: Int = 5000) -> Int {
        var frames = 0
        while clock.isRunning && frames < budget {
            clock.fire()
            frames += 1
        }
        return frames
    }

    static func focusedIds(in effects: [Effect]) -> [WindowId] {
        effects.compactMap { if case .focus(let w) = $0 { return w }; return nil }
    }

    @Test func dispatchReducesAndHandsTheEffectsToTheExecutor() {
        // Unsmoothed, so the arrival places in the batch it reduces in, not a cover's round trip later.
        let executor = MockExecutor()
        let runtime = Runtime(state: Self.booted(config: Config(coverMode: .off)),
                              executor: executor)

        runtime.dispatch(.windowCreated(Self.snapshot(1)))

        #expect(runtime.state.world.focusedWindow == WindowId(1))
        #expect(runtime.state.layout.columns.count == 1)
        #expect(executor.batches.count == 1)
        #expect(executor.effects.contains(.focus(WindowId(1))))
        #expect(executor.effects.contains { if case .setFrame(WindowId(1), _) = $0 { return true }; return false })
    }

    @Test func eventsThatProduceNoEffectsDeliverNoBatch() {
        let executor = MockExecutor()
        let runtime = Runtime(state: Self.booted(), executor: executor)

        runtime.dispatch(.crossfadeDone(MonitorId(1)))                       // inert when idle
        runtime.dispatch(.windowFrameChanged(WindowId(9), Rect(x: 0, y: 0, width: 10, height: 10)))
        runtime.dispatch(.command(.debug(.state)))                 // deferred command, no-op

        #expect(executor.batches.isEmpty)
    }

    @Test func dispatchDuringExecuteIsQueuedNotReentrant() {
        let executor = ScriptedExecutor()
        let runtime = Runtime(state: Self.booted(), executor: executor)
        executor.onExecute = { index, _, _ in
            guard index == 0 else { return }
            runtime.dispatch(.windowCreated(Self.snapshot(2)))
        }

        runtime.dispatch(.windowCreated(Self.snapshot(1)))

        #expect(executor.trace == ["enter#0", "exit#0", "enter#1", "exit#1"])
        #expect(runtime.state.world.windows.count == 2)
    }

    @Test func queuedEventsReduceInFifoOrder() {
        let executor = ScriptedExecutor()
        let runtime = Runtime(state: Self.booted(), executor: executor)
        executor.onExecute = { index, _, _ in
            guard index == 0 else { return }
            runtime.dispatch(.windowCreated(Self.snapshot(2)))
            runtime.dispatch(.windowCreated(Self.snapshot(3)))
        }

        runtime.dispatch(.windowCreated(Self.snapshot(1)))

        // Each new window focuses itself, so the focus effects are a legible transcript of reduce order.
        #expect(Self.focusedIds(in: executor.effects) == [WindowId(1), WindowId(2), WindowId(3)])
        #expect(runtime.state.world.focusedWindow == WindowId(3))
    }

    @Test func sinkFeedsThePumpLikeDispatch() {
        let executor = MockExecutor()
        let runtime = Runtime(state: Self.booted(), executor: executor)

        runtime.sink(.windowCreated(Self.snapshot(1)))

        #expect(runtime.state.world.focusedWindow == WindowId(1))
        #expect(executor.batches.count == 1)
    }

    @Test func sinkDoesNotKeepTheRuntimeAlive() {
        var runtime: Runtime? = Runtime(executor: MockExecutor())
        weak let weakRuntime = runtime
        let sink = runtime!.sink

        runtime = nil

        #expect(weakRuntime == nil)
        sink(.axLanded(WindowId(1)))                            // safely ignored
    }

    // The transition lifecycle, end to end through the pump

    /// A simulating executor acks synchronously, so the whole cascade resolves inside one `dispatch`.
    @Test func aScrollCommandRaisesTheCoverWithinOneDispatch() {
        let executor = MockExecutor(mode: .simulate)
        let runtime = Runtime(state: Self.booted(config: Self.fullWidth, windows: 3),
                              executor: executor)

        runtime.dispatch(.command(.focus(.left)))               // window 3 → window 2: a real scroll

        #expect(runtime.state.motion.isCovered(on: runtime.state.monitors.focused))
        #expect(runtime.state.world.focusedWindow == WindowId(2))
        // The two windows the scroll sweeps, plus w1 as the shoulder past its left end.
        let bindings = executor.effects.compactMap { if case .beginTransition(_, let b) = $0 { return b }; return nil }
        #expect(bindings.count == 1)
        #expect(bindings.first?.map(\.window) == [WindowId(1), WindowId(2), WindowId(3)])
        #expect(executor.effects.contains { if case .setFrame(WindowId(2), _) = $0 { return true }; return false })
        #expect(executor.effects.contains { if case .park(WindowId(3), _) = $0 { return true }; return false })
    }

    @Test func aScrollRunsToCompletionAndTearsTheSessionDown() {
        let executor = MockExecutor(mode: .simulate)
        let clock = ManualFrameClock()
        let runtime = Runtime(state: Self.booted(config: Self.fullWidth, windows: 3),
                              executor: executor, clock: clock)

        runtime.dispatch(.command(.focus(.left)))
        #expect(clock.isRunning)
        let frames = Self.runClock(clock)

        #expect(frames > 1)
        #expect(!runtime.state.motion.isTransitioning)
        #expect(!clock.isRunning)
        #expect(clock.startCount == 1 && clock.stopCount == 1)
        #expect(executor.effects.contains { if case .setLayerFrame = $0 { return true }; return false })
        #expect(executor.effects.last == .endTransition(MonitorId(1), fade: Motion.animatedFade))
        // Column 1 (window 2) fills the viewport.
        #expect(abs(runtime.state.viewport.offset.current - 1000) < 0.5)
    }

    @Test func idleWorkNeverStartsTheClock() {
        let clock = ManualFrameClock()
        let runtime = Runtime(state: Self.booted(config: Self.fullWidth, windows: 2),
                              executor: MockExecutor(mode: .simulate), clock: clock)

        // Not an arrival, which animates.
        runtime.dispatch(.dragEnded)
        runtime.dispatch(.windowFrameChanged(Self.snapshot(1).id, Rect(x: 0, y: 0, width: 10, height: 10)))
        runtime.dispatch(.dragEnded)

        #expect(clock.startCount == 0)
        #expect(!clock.isRunning)
    }

    @Test func anInterruptDoesNotRestartTheClock() {
        let executor = MockExecutor(mode: .simulate)
        let clock = ManualFrameClock()
        let runtime = Runtime(state: Self.booted(config: Self.fullWidth, windows: 3),
                              executor: executor, clock: clock)

        runtime.dispatch(.command(.focus(.left)))               // → window 2
        for _ in 0..<3 { clock.fire() }
        runtime.dispatch(.command(.focus(.right)))              // interrupt: back to window 3
        Self.runClock(clock)

        #expect(clock.startCount == 1 && clock.stopCount == 1)
        #expect(!runtime.state.motion.isTransitioning)
        #expect(runtime.state.world.focusedWindow == WindowId(3))
        #expect(abs(runtime.state.viewport.offset.current - 2000) < 0.5)
    }

    @Test func aTransitionArmsTheDeadlineAndClosingCancelsIt() {
        let clock = ManualFrameClock()
        let hold = ManualHoldTimer()
        let runtime = Runtime(state: Self.booted(config: Self.fullWidth, windows: 3),
                              executor: MockExecutor(mode: .simulate), clock: clock, hold: hold)

        runtime.dispatch(.command(.focus(.left)))
        #expect(hold.armCount == 1)
        #expect(hold.cancelCount == 0)

        Self.runClock(clock)
        #expect(!runtime.state.motion.isTransitioning)
        #expect(hold.cancelCount == 1)
    }

    /// The viewport's target never moves here, so the re-arm can only come from
    /// `Motion.retargetGeneration`, which counts re-aims of every animated quantity.
    @Test func aRedirectThatDoesNotMoveTheViewportStillReArmsTheDeadline() {
        let clock = ManualFrameClock()
        let hold = ManualHoldTimer()
        let runtime = Runtime(state: Self.booted(config: Self.halfWidth, windows: 2),
                              executor: MockExecutor(mode: .simulate), clock: clock, hold: hold)
        let resting = runtime.state.viewport.offset.target

        runtime.dispatch(.command(.moveWindow(.left)))          // [w2, w1]
        #expect(hold.armCount == 1)
        #expect(runtime.state.motion.isTransitioning)

        for _ in 0..<3 { clock.fire() }
        runtime.dispatch(.command(.moveWindow(.right)))         // back to [w1, w2]
        #expect(runtime.state.viewport.offset.target == resting)
        #expect(hold.armCount == 2)

        Self.runClock(clock)
        #expect(!runtime.state.motion.isTransitioning)
    }

    @Test func theDeadlineIsArmedAndCancelledPerDisplay() {
        let clock = ManualFrameClock()
        let hold = ManualHoldTimer()
        var state = Self.booted(config: Self.fullWidth, windows: 3)
        // A second display, so the acting monitor is a choice rather than the only answer.
        (state, _) = Engine.reduce(state, .screensChanged([
            MonitorInfo(id: MonitorId(1), frame: Self.display),
            MonitorInfo(id: MonitorId(2), frame: Rect(x: 1000, y: 0, width: 1200, height: 900)),
        ]))
        let runtime = Runtime(state: state, executor: MockExecutor(mode: .simulate),
                              clock: clock, hold: hold)

        runtime.dispatch(.command(.focus(.left)))
        #expect(hold.armCount == 1)
        #expect(hold.lastMonitor == MonitorId(1), "the deadline belongs to the screen that scrolled")

        Self.runClock(clock)
        #expect(!runtime.state.motion.isTransitioning)
        #expect(hold.cancelCount == 1)
    }
}

@MainActor
final class ManualFrameClock: FrameClock {
    private(set) var startCount = 0
    private(set) var stopCount = 0
    private(set) var isRunning = false
    private var sink: EventSink?

    func start(sink: EventSink) {
        startCount += 1
        isRunning = true
        self.sink = sink
    }

    func stop() {
        stopCount += 1
        isRunning = false
        sink = nil
    }

    @discardableResult
    func fire(dt: Double = 1.0 / 120) -> Bool {
        guard isRunning, let sink else { return false }
        sink(.tick(dt: dt))
        return true
    }
}

/// Re-entering the pump from inside `execute` would interleave the bracket trace.
@MainActor
final class ScriptedExecutor: Executor {
    private(set) var trace: [String] = []
    private(set) var batches: [[Effect]] = []
    var onExecute: ((Int, [Effect], EventSink) -> Void)?

    var effects: [Effect] { batches.flatMap { $0 } }

    func execute(_ effects: [Effect], feedback: EventSink) {
        let index = batches.count
        batches.append(effects)
        trace.append("enter#\(index)")
        onExecute?(index, effects, feedback)
        trace.append("exit#\(index)")
    }
}
