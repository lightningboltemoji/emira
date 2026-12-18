import Foundation
import Testing
import EmiraCore
@testable import EmiraShell

@Suite struct PointerTests {

    @MainActor final class RecordingCursor: CursorSurface {
        let canHideCursor: Bool
        private(set) var calls: [String] = []
        var location: Point

        init(canHide: Bool = true, at location: Point = Point(x: 0, y: 0)) {
            canHideCursor = canHide
            self.location = location
        }

        func hideCursor() { calls.append("hide") }
        func showCursor() { calls.append("show") }

        func warp(to point: Point) {
            calls.append("warp(\(Int(point.x)),\(Int(point.y)))")
            location = point
        }

        /// The count `CGDisplayHideCursor` keeps per connection.
        var depth: Int { calls.reduce(0) { $0 + ($1 == "hide" ? 1 : $1 == "show" ? -1 : 0) } }
    }

    @MainActor final class EventLog {
        private(set) var events: [Event] = []
        lazy var sink = EventSink { [self] event in events.append(event) }
    }

    @MainActor @Test func aHideAndAShowReachTheCursor() {
        let cursor = RecordingCursor()
        let executor = PointerExecutor(surface: cursor)
        let log = EventLog()

        executor.execute([.setCursorHidden(true)], feedback: log.sink)
        #expect(cursor.calls == ["hide"])
        #expect(executor.isCursorHidden)

        executor.execute([.setCursorHidden(false)], feedback: log.sink)
        #expect(cursor.calls == ["hide", "show"])
        #expect(!executor.isCursorHidden)
        // Unacked by contract: what answers a hide is the user moving the mouse.
        #expect(log.events.isEmpty)
    }

    @MainActor @Test func everyAssertedHideReachesTheCursor() {
        let cursor = RecordingCursor()
        let executor = PointerExecutor(surface: cursor)
        let log = EventLog()

        for _ in 0..<3 { executor.execute([.setCursorHidden(true)], feedback: log.sink) }
        #expect(cursor.calls == ["hide", "hide", "hide"])
        #expect(executor.isCursorHidden)
    }

    /// A hide left unpaid is a desktop with no cursor until it is next activated into.
    @MainActor @Test func aShowPaysOutEveryHide() {
        let cursor = RecordingCursor()
        let executor = PointerExecutor(surface: cursor)
        let log = EventLog()

        for _ in 0..<3 { executor.execute([.setCursorHidden(true)], feedback: log.sink) }
        executor.execute([.setCursorHidden(false)], feedback: log.sink)
        #expect(cursor.calls == ["hide", "hide", "hide", "show", "show", "show"])
        #expect(cursor.depth == 0)
        #expect(!executor.isCursorHidden)

        executor.execute([.setCursorHidden(false)], feedback: log.sink)
        #expect(cursor.depth == 0)
        #expect(cursor.calls.filter { $0 == "show" }.count == 3)
    }

    @MainActor @Test func shutdownGivesTheCursorBack() {
        let cursor = RecordingCursor()
        let executor = PointerExecutor(surface: cursor)
        executor.execute([.setCursorHidden(true)], feedback: EventLog().sink)

        executor.restoreCursor()
        #expect(cursor.calls == ["hide", "show"])
        #expect(cursor.depth == 0)

        // Latched, so the two paths into a shutdown cannot show it twice.
        executor.restoreCursor()
        #expect(cursor.calls == ["hide", "show"])
    }

    /// Declining a hide the reducer has already recorded would put the two out of step for good: no
    /// announcement, so no armed watcher, so no `pointerWoke`.
    @MainActor @Test func theCapabilityIsAnsweredForTheClampNotPerEffect() {
        let cursor = RecordingCursor(canHide: false)
        let executor = PointerExecutor(surface: cursor)
        let announced = Announcements()
        executor.onCursorHidden = { announced.record($0) }

        #expect(!executor.canHideCursor)

        executor.execute([.setCursorHidden(true)], feedback: EventLog().sink)
        #expect(executor.isCursorHidden)
        #expect(announced.values == [true])
    }

    /// The other plane's effects reach here only through a mis-routing, and doing nothing with them is
    /// what keeps that a routing bug rather than a cursor bug.
    @MainActor @Test func everyOtherPlanesEffectsAreIgnored() {
        let cursor = RecordingCursor()
        let executor = PointerExecutor(surface: cursor)
        let log = EventLog()

        executor.execute([.setFrame(WindowId(1), .zero), .focus(WindowId(1)), .endTransition(MonitorId(1), fade: Motion.animatedFade),
                          .capture(MonitorId(1), WindowId(1), size: .zero), .exec("true")], feedback: log.sink)
        #expect(cursor.calls.isEmpty)
        #expect(log.events.isEmpty)
    }

    // The warp (the lazy half of `Effect.warpPointer`)

    @MainActor @Test func aPointerAlreadyInsideTheRectIsLeftWhereItIs() {
        let cursor = RecordingCursor(at: Point(x: 640, y: 400))
        let executor = PointerExecutor(surface: cursor)
        var warped: [Point] = []
        executor.onWarp = { warped.append($0) }

        executor.execute([.warpPointer(into: Rect(x: 600, y: 300, width: 200, height: 200))],
                         feedback: EventLog().sink)
        #expect(cursor.calls.isEmpty)
        #expect(cursor.location == Point(x: 640, y: 400))
        #expect(warped.isEmpty)
    }

    @MainActor @Test func aPointerOutsideTheRectGoesToItsCentre() {
        let cursor = RecordingCursor(at: Point(x: 20, y: 20))
        let executor = PointerExecutor(surface: cursor)
        var warped: [Point] = []
        executor.onWarp = { warped.append($0) }

        executor.execute([.warpPointer(into: Rect(x: 600, y: 300, width: 200, height: 200))],
                         feedback: EventLog().sink)
        #expect(cursor.calls == ["warp(700,400)"])
        // Both sample readers hold a record of where the cursor was, so the announcement says where.
        #expect(warped == [Point(x: 700, y: 400)])
    }

    /// A skipped warp leaves the pointer where the wake's threshold was measuring from.
    @MainActor @Test func onlyAWarpThatMovedIsAnnounced() {
        let cursor = RecordingCursor(at: Point(x: 20, y: 20))
        let executor = PointerExecutor(surface: cursor)
        var warped: [Point] = []
        executor.onWarp = { warped.append($0) }
        let rect = Rect(x: 600, y: 300, width: 200, height: 200)

        executor.execute([.warpPointer(into: rect)], feedback: EventLog().sink)
        #expect(warped == [Point(x: 700, y: 400)])
        // The pointer is now at the centre, so a second identical instruction is the lazy case.
        executor.execute([.warpPointer(into: rect)], feedback: EventLog().sink)
        #expect(warped == [Point(x: 700, y: 400)])
        #expect(cursor.calls == ["warp(700,400)"])
    }

    @MainActor @Test func aWarpLeavesTheHiddenCursorHidden() {
        let cursor = RecordingCursor(at: Point(x: 20, y: 20))
        let executor = PointerExecutor(surface: cursor)

        executor.execute([.setCursorHidden(true),
                          .warpPointer(into: Rect(x: 600, y: 300, width: 200, height: 200))],
                         feedback: EventLog().sink)
        #expect(executor.isCursorHidden)
        #expect(cursor.calls == ["hide", "warp(700,400)"])
        #expect(cursor.depth == 1)
    }

    /// `onCursorHidden` arms the wake watcher, which re-anchors as it arms, so announcing every
    /// re-assertion would measure the wake from wherever the pointer sat at the last activation.
    @MainActor @Test func onlyTheEdgeIsAnnounced() {
        let announced = Announcements()
        let cursor = RecordingCursor()
        let executor = PointerExecutor(surface: cursor)
        executor.onCursorHidden = { announced.record($0) }

        executor.execute([.setCursorHidden(true), .setCursorHidden(true),
                          .setCursorHidden(false)], feedback: EventLog().sink)
        #expect(announced.values == [true, false])
        #expect(cursor.calls == ["hide", "hide", "show", "show"])
        #expect(cursor.depth == 0)
    }

    @MainActor final class Announcements {
        private(set) var values: [Bool] = []
        func record(_ value: Bool) { values.append(value) }
    }
}

@Suite @MainActor struct PointerWakeTests {

    @Test func samplesSayNothingUntilSomethingIsHidden() {
        let log = PointerTests.EventLog()
        let wake = PointerWake(sink: log.sink)

        for x in stride(from: 0.0, through: 900.0, by: 100) {
            wake.pointerMoved(to: Point(x: x, y: 400))
        }
        #expect(log.events.isEmpty)
    }

    @Test func theFirstSampleAfterAHideOnlyAnchors() {
        let log = PointerTests.EventLog()
        let wake = PointerWake(sink: log.sink)
        wake.setArmed(true)

        wake.pointerMoved(to: Point(x: 500, y: 400))
        #expect(log.events.isEmpty)
    }

    @Test func jitterInPlaceNeverWakesThePointer() {
        let log = PointerTests.EventLog()
        let wake = PointerWake(sink: log.sink)
        wake.setArmed(true)
        wake.pointerMoved(to: Point(x: 500, y: 400))

        for step in 0..<100 {
            let wobble = Double(step % 3) - 1
            wake.pointerMoved(to: Point(x: 500 + wobble, y: 400 - wobble))
        }
        #expect(log.events.isEmpty)
    }

    @Test func realMotionWakesExactlyOnce() {
        let log = PointerTests.EventLog()
        let wake = PointerWake(sink: log.sink)
        wake.setArmed(true)
        wake.pointerMoved(to: Point(x: 500, y: 400))

        for x in stride(from: 500.0, through: 600.0, by: 5) {
            wake.pointerMoved(to: Point(x: x, y: 400))
        }
        #expect(log.events == [.pointerWoke])
    }

    @Test func aSlowDragStillWakes() {
        let log = PointerTests.EventLog()
        let wake = PointerWake(sink: log.sink)
        wake.setArmed(true)
        wake.pointerMoved(to: Point(x: 500, y: 400))

        for step in 1...Int(PointerWake.distance * 2) {
            wake.pointerMoved(to: Point(x: 500 + Double(step), y: 400))
        }
        #expect(log.events == [.pointerWoke])
    }

    @Test func disarmingStopsTheWatching() {
        let log = PointerTests.EventLog()
        let wake = PointerWake(sink: log.sink)
        wake.setArmed(true)
        wake.pointerMoved(to: Point(x: 500, y: 400))
        wake.setArmed(false)

        for x in stride(from: 500.0, through: 900.0, by: 20) {
            wake.pointerMoved(to: Point(x: x, y: 400))
        }
        #expect(log.events.isEmpty)
    }

    @Test func armingAgainReAnchors() {
        let log = PointerTests.EventLog()
        let wake = PointerWake(sink: log.sink)
        wake.setArmed(true)
        wake.pointerMoved(to: Point(x: 500, y: 400))
        wake.pointerMoved(to: Point(x: 502, y: 400))     // inside the threshold

        wake.setArmed(true)
        wake.pointerMoved(to: Point(x: 900, y: 400))     // the new anchor, however far
        #expect(log.events.isEmpty)

        wake.pointerMoved(to: Point(x: 940, y: 400))
        #expect(log.events == [.pointerWoke])
    }

    /// Without the re-anchor, the next jitter after a warp would be measured against a place the cursor
    /// has left, and unhide at once.
    @Test func aReanchorForgetsTheAnchorAndKeepsWatching() {
        let log = PointerTests.EventLog()
        let wake = PointerWake(sink: log.sink)
        wake.setArmed(true)
        wake.pointerMoved(to: Point(x: 500, y: 400))

        wake.reanchor()
        wake.pointerMoved(to: Point(x: 900, y: 400))     // the warp's destination, not a wake
        #expect(log.events.isEmpty)

        wake.pointerMoved(to: Point(x: 940, y: 400))     // …and the user's own motion still is one
        #expect(log.events == [.pointerWoke])
    }

    @Test func aReanchorWithNothingHiddenStartsNothing() {
        let log = PointerTests.EventLog()
        let wake = PointerWake(sink: log.sink)

        wake.reanchor()
        for x in stride(from: 0.0, through: 900.0, by: 100) {
            wake.pointerMoved(to: Point(x: x, y: 400))
        }
        #expect(log.events.isEmpty)
    }
}

@Suite @MainActor struct PointerSamplesTests {

    /// `PointerFocus` knows the waking sample by `State.pointer.isCursorHidden`, which the `pointerWoke`
    /// clears, so focus must read first. The move is from over nothing into a window: the one sample
    /// the two orders disagree about.
    @Test func theWakingSampleReportsNoCrossing() throws {
        var state = PointerFocusTests.world()
        state.pointer.isCursorHidden = true
        let target = try #require(state.world.placedOnScreen.sorted().first)
        let inside = PointerFocusTests.point(in: state, of: target)

        // The core's own answer to `pointerWoke`, spelled by hand.
        let log = PointerTests.EventLog()
        let sink = EventSink { event in
            if event == .pointerWoke { state.pointer.isCursorHidden = false }
            log.sink(event)
        }
        let wake = PointerWake(sink: sink)
        let samples = PointerSamples(focus: PointerFocusTests.reader({ state }, sink), wake: wake)
        wake.setArmed(true)

        samples.pointerMoved(to: Point(x: -5000, y: -5000))   // the anchor, over nothing
        samples.pointerMoved(to: inside)                      // past the threshold, into a window

        #expect(log.events == [.pointerWoke])
        #expect(!state.pointer.isCursorHidden)
    }

    @Test func theSampleAfterTheWakeCrossesNormally() throws {
        var state = PointerFocusTests.world()
        state.pointer.isCursorHidden = true
        let target = try #require(state.world.placedOnScreen.sorted().first)
        let inside = PointerFocusTests.point(in: state, of: target)

        let log = PointerTests.EventLog()
        let sink = EventSink { event in
            if event == .pointerWoke { state.pointer.isCursorHidden = false }
            log.sink(event)
        }
        let wake = PointerWake(sink: sink)
        let samples = PointerSamples(focus: PointerFocusTests.reader({ state }, sink), wake: wake)
        wake.setArmed(true)

        samples.pointerMoved(to: inside)                      // anchor, inside the window
        samples.pointerMoved(to: Point(x: -5000, y: -5000))   // wakes; leaves every window
        samples.pointerMoved(to: inside)                      // a crossing the user really made

        #expect(log.events == [.pointerWoke, .pointerEntered(target)])
    }

    // The other direction: a move the user did not make

    /// A warp posts no event, so nothing else can tell the readers the cursor is somewhere new.
    @Test func aWarpRebasesTheCrossingBaseline() throws {
        let state = PointerFocusTests.world()
        let target = try #require(state.world.placedOnScreen.sorted().first)
        let inside = PointerFocusTests.point(in: state, of: target)
        let nowhere = Point(x: -5000, y: -5000)

        let log = PointerTests.EventLog()
        let samples = PointerSamples(focus: PointerFocusTests.reader({ state }, log.sink),
                                     wake: PointerWake(sink: log.sink))

        samples.pointerMoved(to: nowhere)      // the user's pointer, over no window
        #expect(log.events.isEmpty)

        // Focus went to `target` and the pointer was sent after it.
        samples.pointerWarped(to: inside)
        samples.pointerMoved(to: inside.offsetBy(dx: 1, dy: 1))
        #expect(log.events.isEmpty)
    }

    @Test func aCrossingAfterAWarpIsStillReported() throws {
        let state = PointerFocusTests.world()
        let target = try #require(state.world.placedOnScreen.sorted().first)
        let inside = PointerFocusTests.point(in: state, of: target)

        let log = PointerTests.EventLog()
        let samples = PointerSamples(focus: PointerFocusTests.reader({ state }, log.sink),
                                     wake: PointerWake(sink: log.sink))

        samples.pointerWarped(to: inside)
        samples.pointerMoved(to: Point(x: -5000, y: -5000))   // out of every window
        samples.pointerMoved(to: inside)                      // and back in, which the user did

        #expect(log.events == [.pointerEntered(target)])
    }

    @Test func aWarpAlsoReanchorsTheWake() throws {
        let state = PointerFocusTests.world()
        let target = try #require(state.world.placedOnScreen.sorted().first)
        let inside = PointerFocusTests.point(in: state, of: target)

        let log = PointerTests.EventLog()
        let wake = PointerWake(sink: log.sink)
        let samples = PointerSamples(focus: PointerFocusTests.reader({ state }, log.sink), wake: wake)
        wake.setArmed(true)
        samples.pointerMoved(to: Point(x: -5000, y: -5000))   // the anchor a hide left
        #expect(log.events.isEmpty)

        samples.pointerWarped(to: inside)
        // Without the re-anchor this jitter is thousands of points from the old anchor and wakes at once.
        samples.pointerMoved(to: inside.offsetBy(dx: 1, dy: 1))
        #expect(log.events.isEmpty)
    }
}

@Suite struct PointerFocusTests {

    /// Full width so a crossing scrolls, and `off` so it does without a cover in the way.
    @MainActor static func world() -> State {
        var s = State(config: Config(widthPresets: PresetCycle([.proportion(1.0)]),
                                     focusFollowsPointer: true, coverMode: .off))
        s = Engine.reduce(s, .screensChanged([
            MonitorInfo(id: MonitorId(1), frame: Rect(x: 0, y: 0, width: 1000, height: 800))])).0
        for raw in UInt64(1)...3 {
            let snapshot = WindowSnapshot(id: WindowId(raw), bundleId: "com.test.app", title: "w",
                                          role: .standard,
                                          frame: Rect(x: 0, y: 0, width: 400, height: 300))
            var (next, effects) = Engine.reduce(s, .windowCreated(snapshot))
            // Settle: answer every capture and land every set, then tick out the springs.
            for _ in 0..<2000 {
                var feedback: [Event] = []
                for effect in effects {
                    switch effect {
                    case .capture(_, let w, _):  feedback.append(.captureReady(w))
                    case .beginTransition:    feedback.append(.coverOnScreen(MonitorId(1)))
                    case .setFrame(let w, _), .park(let w, _): feedback.append(.axLanded(w))
                    default: continue
                    }
                }
                effects = []
                if feedback.isEmpty {
                    guard next.motion.isTransitioning else { break }
                    feedback = [.tick(dt: 1.0 / 120)]
                }
                for event in feedback {
                    let (n, out) = Engine.reduce(next, event)
                    next = n
                    effects += out
                }
            }
            s = next
        }
        return s
    }

    @MainActor static func point(in state: State, of id: WindowId) -> Point {
        state.world.windows[id]?.frame.center ?? .zero
    }

    /// `isEnabled` is `applyShellConfig`'s to set, not read from the config the reducer has.
    @MainActor static func reader(_ state: @escaping @MainActor () -> State,
                                  _ sink: EventSink) -> PointerFocus {
        let focus = PointerFocus(state: state, sink: sink)
        focus.isEnabled = true
        return focus
    }

    @MainActor @Test func aCrossingIsReportedOnce() throws {
        let state = Self.world()
        let log = PointerTests.EventLog()
        let focus = Self.reader({ state }, log.sink)
        let target = try #require(state.world.placedOnScreen.sorted().first)
        let inside = Self.point(in: state, of: target)

        focus.pointerMoved(to: inside)
        focus.pointerMoved(to: inside.offsetBy(dx: 3, dy: 3))
        focus.pointerMoved(to: inside.offsetBy(dx: -4, dy: 1))

        #expect(log.events == [.pointerEntered(target)])
    }

    @MainActor @Test func nothingIsReportedWhileACoverIsUp() throws {
        var state = Self.world()
        let target = try #require(state.world.placedOnScreen.sorted().first)
        let inside = Self.point(in: state, of: target)
        // Force the covered phase the way a real transition reaches it.
        state.motion.openTransition(scope: state.world.tiledWindowIds, on: state.monitors.focused)
        for id in state.world.tiledWindowIds { state.motion.markCaptured(id) }
        state.motion.raiseCover(on: state.monitors.focused, focused: state.world.focusedWindow)
        state.motion.confirmCover(on: state.monitors.focused)
        #expect(state.motion.isCovered(on: state.monitors.focused))

        let log = PointerTests.EventLog()
        let focus = Self.reader({ state }, log.sink)
        focus.pointerMoved(to: inside)
        #expect(log.events.isEmpty)
    }

    @MainActor @Test func aSuspendedIntervalStillUpdatesTheBaseline() throws {
        var covered = Self.world()
        let target = try #require(covered.world.placedOnScreen.sorted().first)
        let inside = Self.point(in: covered, of: target)
        let uncovered = covered
        covered.motion.openTransition(scope: covered.world.tiledWindowIds, on: covered.monitors.focused)
        for id in covered.world.tiledWindowIds { covered.motion.markCaptured(id) }
        covered.motion.raiseCover(on: covered.monitors.focused, focused: covered.world.focusedWindow)
        covered.motion.confirmCover(on: covered.monitors.focused)

        let current = Shared(covered)
        let log = PointerTests.EventLog()
        let focus = Self.reader({ current.value }, log.sink)

        focus.pointerMoved(to: inside)          // suspended: tracked, not reported
        #expect(log.events.isEmpty)

        current.value = uncovered               // the cover comes down
        focus.pointerMoved(to: inside.offsetBy(dx: 2, dy: 2))
        #expect(log.events.isEmpty, "the pointer never left the window it was already over")
    }

    /// The strip may have scrolled under a hidden pointer, leaving it over a window nobody chose.
    @MainActor @Test func aHiddenPointerReportsNoCrossing() throws {
        var state = Self.world()
        let target = try #require(state.world.placedOnScreen.sorted().first)
        state.pointer.isCursorHidden = true

        let log = PointerTests.EventLog()
        let focus = Self.reader({ state }, log.sink)
        focus.pointerMoved(to: Self.point(in: state, of: target))
        #expect(log.events.isEmpty)
    }

    @MainActor @Test func theSampleAfterAWakeIsMeasuredAgainstWhereTheHideLeftIt() throws {
        var state = Self.world()
        let target = try #require(state.world.placedOnScreen.sorted().first)
        let inside = Self.point(in: state, of: target)
        state.pointer.isCursorHidden = true

        let current = Shared(state)
        let log = PointerTests.EventLog()
        let focus = Self.reader({ current.value }, log.sink)
        focus.pointerMoved(to: inside)

        current.value.pointer.isCursorHidden = false
        focus.pointerMoved(to: inside.offsetBy(dx: 5, dy: 5))
        #expect(log.events.isEmpty)
    }

    /// `[mouse] hide` can keep samples arriving with this setting off, and copying the world per sample
    /// to learn nobody wants them is an idle cost.
    @MainActor @Test func withTheSettingOffTheStateIsNotEvenRead() throws {
        let state = Self.world()
        let target = try #require(state.world.placedOnScreen.sorted().first)

        var reads = 0
        let log = PointerTests.EventLog()
        let focus = PointerFocus(state: { reads += 1; return state }, sink: log.sink)
        #expect(!focus.isEnabled, "off is the default, so a daemon that never applied a config is quiet")

        for _ in 0..<10 { focus.pointerMoved(to: Self.point(in: state, of: target)) }
        #expect(log.events.isEmpty)
        #expect(reads == 0)
    }

    @MainActor @Test func turningItOnMidSessionStartsReporting() throws {
        let state = Self.world()
        let target = try #require(state.world.placedOnScreen.sorted().first)
        let inside = Self.point(in: state, of: target)

        let log = PointerTests.EventLog()
        let focus = PointerFocus(state: { state }, sink: log.sink)
        focus.pointerMoved(to: inside)
        #expect(log.events.isEmpty)

        focus.isEnabled = true
        focus.pointerMoved(to: inside)
        #expect(log.events == [.pointerEntered(target)])
    }

    @MainActor @Test func leavingAndReturningIsANewCrossing() throws {
        let state = Self.world()
        let target = try #require(state.world.placedOnScreen.sorted().first)
        let inside = Self.point(in: state, of: target)

        let log = PointerTests.EventLog()
        let focus = Self.reader({ state }, log.sink)
        focus.pointerMoved(to: inside)
        focus.pointerMoved(to: Point(x: -5000, y: -5000))
        focus.pointerMoved(to: inside)

        #expect(log.events == [.pointerEntered(target), .pointerEntered(target)])
    }
}

@Suite struct PointerRecentresTests {

    static let rect = Rect(x: 600, y: 300, width: 200, height: 200)

    @MainActor @Test func recentringCentresAPointerThatIsAlreadyInside() {
        let cursor = PointerTests.RecordingCursor(at: Point(x: 640, y: 400))   // inside
        let executor = PointerExecutor(surface: cursor)
        executor.recentres = true
        var warped: [Point] = []
        executor.onWarp = { warped.append($0) }

        executor.execute([.warpPointer(into: Self.rect)], feedback: PointerTests.EventLog().sink)
        #expect(cursor.calls == ["warp(700,400)"])
        #expect(warped == [Point(x: 700, y: 400)])
    }

    @MainActor @Test func withoutItTheSamePointerIsLeftAlone() {
        let cursor = PointerTests.RecordingCursor(at: Point(x: 640, y: 400))
        let executor = PointerExecutor(surface: cursor)

        executor.execute([.warpPointer(into: Self.rect)], feedback: PointerTests.EventLog().sink)
        #expect(cursor.calls.isEmpty)
    }

    @MainActor @Test func theDefaultIsLazy() {
        #expect(!PointerExecutor(surface: PointerTests.RecordingCursor()).recentres)
    }

    @MainActor @Test func recentringDoesNotDependOnReadingThePosition() {
        let cursor = PointerTests.RecordingCursor(at: .zero)
        let executor = PointerExecutor(surface: cursor)
        executor.recentres = true
        executor.execute([.warpPointer(into: Rect(x: 0, y: 0, width: 100, height: 100))],
                         feedback: PointerTests.EventLog().sink)
        #expect(cursor.calls == ["warp(50,50)"])
    }
}
