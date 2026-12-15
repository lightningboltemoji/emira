import Foundation
import Testing
import EmiraMotion
@testable import EmiraCore

@Suite struct EngineRefusalTests {

    static func twoColumns() -> State {
        EngineFix.run(EngineFix.booted(), [.windowCreated(EngineFix.snapshot(1)),
                                           .windowCreated(EngineFix.snapshot(2))]).0
    }

    static func parkedWorld() -> (State, WindowId, Rect) {
        let s = EngineFix.world(4)
        let frames = s.workspaces.targetFrames(s.placements())
        let parked = s.workspaces.allWindowIds.first { !s.world.placedOnScreen.contains($0) }
        let id = try! #require(parked, "the fixture is meant to leave a window parked")
        return (s, id, try! #require(frames[id]))
    }

    /// A window that keeps `chrome` points of itself on screen, whatever the slot asked for.
    static func clamped(_ slot: Rect, keeping chrome: Double, in s: State) -> Rect {
        Rect(x: slot.minX, y: s.metrics()!.workingArea.maxY - chrome,
             width: slot.width, height: slot.height)
    }

    @Test func aClampedTiledLandingWidensItsColumnAndPushesTheNeighbourAlong() {
        var s = Self.twoColumns()
        let asked = Rect(x: 0, y: 0, width: EngineFix.third, height: 800)
        let got = Rect(x: 0, y: 0, width: 500, height: 800)

        let (next, fx) = Engine.reduce(s, .placementCorrected(WindowId(1), requested: asked, actual: got))
        s = next

        let correction = try! #require(s.world.corrections[WindowId(1)])
        #expect(correction.actual == Size(width: 500, height: 800))
        #expect(EngineFix.approxScalar(correction.wanted.width, EngineFix.third))
        #expect(s.layout.resolvedWidth(ofColumn: s.layout.columns[0].id, metrics: s.metrics()!) == 500)
        #expect(EngineFix.placement(of: WindowId(1), in: fx) == nil)
        let moved = try! #require(EngineFix.placement(of: WindowId(2), in: fx))
        #expect(moved == Rect(x: 500, y: 0, width: EngineFix.third, height: 800).rounded())
    }

    @Test func aCorrectedWindowIsNeverAskedTheSameQuestionAgain() {
        var s = Self.twoColumns()
        (s, _) = Engine.reduce(s, .placementCorrected(
            WindowId(1), requested: Rect(x: 0, y: 0, width: EngineFix.third, height: 800),
            actual: Rect(x: 0, y: 0, width: 500, height: 800)))

        let (_, again) = Engine.reduce(s, .dragEnded)      // any re-place trigger
        #expect(again.isEmpty)
    }

    @Test func aNarrowerAnswerNarrowsTheColumnToWhatTheWindowCanBe() {
        // A column's width is strip extent, so a shortfall would be empty desktop treated as content.
        var s = Self.twoColumns()
        let narrow = Rect(x: 0, y: 0, width: EngineFix.third - 8, height: 800)
        let (next, _) = Engine.reduce(s, .placementCorrected(
            WindowId(1), requested: Rect(x: 0, y: 0, width: EngineFix.third, height: 800), actual: narrow))
        s = next

        let width = try! #require(s.layout.resolvedWidth(ofColumn: s.layout.columns[0].id,
                                                         metrics: s.metrics()!))
        #expect(EngineFix.approxScalar(width, EngineFix.third - 8))
        let (_, again) = Engine.reduce(s, .dragEnded)
        #expect(EngineFix.placement(of: WindowId(1), in: again) == nil)
    }

    @Test func anAppThatAlwaysReturnsLessCannotWalkTheColumnDown() {
        var s = Self.twoColumns()
        let question = EngineFix.third

        (s, _) = Engine.reduce(s, .placementCorrected(
            WindowId(1), requested: Rect(x: 0, y: 0, width: question, height: 800),
            actual: Rect(x: 0, y: 0, width: question - 8, height: 800)))
        #expect(EngineFix.approxScalar(EngineFix.width(s), question - 8))

        for step in 1...5 {
            (s, _) = Engine.reduce(s, .placementCorrected(
                WindowId(1), requested: Rect(x: 0, y: 0, width: question - 8, height: 800),
                actual: Rect(x: 0, y: 0, width: question - 8 - Double(step) * 8, height: 800)))
            #expect(EngineFix.approxScalar(EngineFix.width(s), question - 8), "step \(step)")
        }

        // Widening still teaches: too wide would overlap a neighbour.
        (s, _) = Engine.reduce(s, .placementCorrected(
            WindowId(1), requested: Rect(x: 0, y: 0, width: question - 8, height: 800),
            actual: Rect(x: 0, y: 0, width: 500, height: 800)))
        #expect(EngineFix.approxScalar(EngineFix.width(s), 500))
    }

    @Test func aReportThatAnswersAQuestionNobodyIsAskingRecordsTruthAndTeachesNothing() {
        // The layout moved on before the ack came back.
        var s = Self.twoColumns()
        let stale = Rect(x: 0, y: 0, width: 220, height: 800)
        let (next, fx) = Engine.reduce(s, .placementCorrected(
            WindowId(1), requested: Rect(x: 0, y: 0, width: 200, height: 800), actual: stale))
        s = next

        #expect(fx.isEmpty)
        #expect(s.world.corrections.isEmpty)
        #expect(s.world.windows[WindowId(1)]?.frame == stale)
    }

    @Test func positionOnlyDriftIsNotAFactAboutSize() {
        var s = Self.twoColumns()
        let asked = Rect(x: 0, y: 0, width: EngineFix.third, height: 800)
        let elsewhere = Rect(x: 0, y: 40, width: EngineFix.third, height: 800)
        let (next, _) = Engine.reduce(s, .placementCorrected(WindowId(1), requested: asked, actual: elsewhere))
        s = next

        #expect(s.world.corrections.isEmpty)
        #expect(s.world.windows[WindowId(1)]?.frame == elsewhere)
    }

    @Test func externalDriftNeverBecomesAConstraint() {
        // A drag or a parked landing, neither of which knows what question it answers.
        var s = Self.twoColumns()
        (s, _) = Engine.reduce(s, .windowFrameChanged(WindowId(1), Rect(x: 700, y: 500, width: 60, height: 60)))
        #expect(s.world.corrections.isEmpty)
    }

    @Test func aCorrectionIsForgottenWithItsWindow() {
        var s = Self.twoColumns()
        (s, _) = Engine.reduce(s, .placementCorrected(
            WindowId(1), requested: Rect(x: 0, y: 0, width: EngineFix.third, height: 800),
            actual: Rect(x: 0, y: 0, width: 500, height: 800)))
        #expect(s.world.corrections.count == 1)

        (s, _) = Engine.reduce(s, .windowDestroyed(WindowId(1)))
        #expect(s.world.corrections.isEmpty)
    }

    @Test func aClampedParkTeachesTheChromeTheWindowKept() {
        // Safari keeps its toolbar on screen: sent to a 40 pt nub, it shows 52.
        var (s, id, slot) = Self.parkedWorld()
        let refused = Self.clamped(slot, keeping: 52, in: s)

        let (next, fx) = Engine.reduce(s, .parkCorrected(id, requested: slot, actual: refused))
        s = next

        #expect(s.world.parkFloors[id] == 52)
        // Rounded up onto the stagger lattice: 56, not 52.
        let reparked = try! #require(EngineFix.placement(of: id, in: fx))
        #expect(reparked.minY == s.metrics()!.workingArea.maxY - 56)
        #expect(reparked.size == slot.size)
    }

    @Test func aSlotThatClearsTheFloorIsNeverAskedForTwice() {
        var (s, id, slot) = Self.parkedWorld()
        var fx: [Effect] = []
        (s, fx) = Engine.reduce(s, .parkCorrected(id, requested: slot, actual: Self.clamped(slot, keeping: 52, in: s)))

        let reparked = try! #require(EngineFix.placement(of: id, in: fx))
        (s, _) = Engine.reduce(s, .axLanded(id))
        #expect(s.world.windows[id]?.frame == reparked)

        for _ in 0..<3 {
            let (next, quiet) = Engine.reduce(s, .dragEnded)
            s = next
            #expect(EngineFix.placement(of: id, in: quiet) == nil)
        }
    }

    @Test func theSameRefusalTwiceDoesNotTradeWritesWithTheApp() {
        var (s, id, slot) = Self.parkedWorld()
        let refused = Self.clamped(slot, keeping: 52, in: s)
        (s, _) = Engine.reduce(s, .parkCorrected(id, requested: slot, actual: refused))

        let (next, fx) = Engine.reduce(s, .parkCorrected(id, requested: slot, actual: refused))
        #expect(fx.isEmpty)
        #expect(next.world.windows[id]?.frame == refused)
    }

    @Test func aParkAnswerIsNeverAFactAboutSize() {
        // A window may refuse a size at its sliver that it accepts once back in view.
        var (s, id, slot) = Self.parkedWorld()
        let refused = Rect(x: slot.minX, y: slot.minY - 12, width: slot.width - 90, height: slot.height)

        (s, _) = Engine.reduce(s, .parkCorrected(id, requested: slot, actual: refused))

        #expect(s.world.corrections.isEmpty)
        #expect(s.world.parkFloors[id] == 52)               // the chrome half is still evidence
    }

    @Test func aWindowThatMovedSidewaysIsNotStatingAFloor() {
        var (s, id, slot) = Self.parkedWorld()
        let elsewhere = Rect(x: 200, y: 300, width: slot.width, height: slot.height)

        (s, _) = Engine.reduce(s, .parkCorrected(id, requested: slot, actual: elsewhere))

        #expect(s.world.parkFloors.isEmpty)
        #expect(s.world.windows[id]?.frame == elsewhere)
    }

    @Test func aParkFloorIsForgottenWithItsWindow() {
        var (s, id, slot) = Self.parkedWorld()
        (s, _) = Engine.reduce(s, .parkCorrected(id, requested: slot, actual: Self.clamped(slot, keeping: 52, in: s)))
        #expect(s.world.parkFloors.count == 1)

        (s, _) = Engine.reduce(s, .windowDestroyed(id))
        #expect(s.world.parkFloors.isEmpty)
    }

    @Test func aCorrectionUnderARaisedCoverSpringsTheColumnRatherThanJumpingIt() {
        var s = Self.twoColumns()
        var fx: [Effect] = []
        (s, _) = Engine.reduce(s, .command(.cycleWidth))
        let column = s.layout.columns[1].id
        #expect(s.motion.columnWidth(column)?.target == 500)

        for w in s.transition?.windows ?? [] {
            let (n, f) = Engine.reduce(s, .captureReady(w)); s = n; fx += f
        }
        (s, _) = Engine.reduce(s, .coverOnScreen(MonitorId(1)))
        #expect(s.motion.isCovered(on: s.monitors.focused))

        let (next, _) = Engine.reduce(s, .placementCorrected(
            WindowId(2), requested: Rect(x: EngineFix.third, y: 0, width: 500, height: 800),
            actual: Rect(x: EngineFix.third, y: 0, width: 600, height: 800)))
        s = next

        #expect(s.motion.columnWidth(column)?.target == 600)
        #expect(!s.motion.isSettled)

        let (done, _) = EngineFix.drive(s)
        #expect(!done.motion.isTransitioning)
        #expect(done.layout.strip(metrics: done.metrics()!).columnWidths[1] == 600)
    }

    @Test func cycleWidthAnimatesFromTheCorrectedWidthNotThePreset() {
        var s = Self.twoColumns()
        (s, _) = Engine.reduce(s, .placementCorrected(
            WindowId(2), requested: Rect(x: EngineFix.third, y: 0, width: EngineFix.third, height: 800),
            actual: Rect(x: EngineFix.third, y: 0, width: 400, height: 800)))
        let column = s.layout.columns[1].id
        #expect(s.layout.resolvedWidth(ofColumn: column, metrics: s.metrics()!) == 400)

        (s, _) = Engine.reduce(s, .command(.cycleWidth))
        #expect(s.motion.columnWidth(column)?.current == 400)
        #expect(s.motion.columnWidth(column)?.target == 500)
    }

    @Test func aTallerAnswerFloorsTheWindowInItsColumnAndTheStackmateRedivides() {
        var s = EngineFix.run(EngineFix.booted(config: EngineFix.halfWidthSnap),
                              [.windowCreated(EngineFix.snapshot(1)), .windowCreated(EngineFix.snapshot(2))]).0
        (s, _) = Engine.reduce(s, .command(.consumeOrExpel(.left)))
        #expect(s.layout.columns.count == 1)

        let asked = try! #require(s.layout.targetFrames(scrollOffset: 0, metrics: s.metrics()!)[WindowId(2)])
        #expect(asked.height == 400)
        var taller = asked
        taller.size.height = 500
        (s, _) = Engine.reduce(s, .placementCorrected(WindowId(2), requested: asked, actual: taller))

        let frames = s.layout.targetFrames(scrollOffset: 0, metrics: s.metrics()!)
        #expect(frames[WindowId(1)]?.height == 300)
        #expect(frames[WindowId(2)]?.height == 500)
        #expect(s.layout.resolvedWidth(ofColumn: s.layout.columns[0].id, metrics: s.metrics()!) == 500)
    }

    @Test func aShorterAnswerCapsTheWindowAndTheLayoutStopsAskingItToGrow() {
        var s = Self.twoColumns()
        let asked = Rect(x: 0, y: 0, width: EngineFix.third, height: 800)
        let short = Rect(x: 0, y: 0, width: EngineFix.third, height: 200)

        let (next, fx) = Engine.reduce(s, .placementCorrected(WindowId(1), requested: asked, actual: short))
        s = next

        let correction = try! #require(s.world.corrections[WindowId(1)])
        #expect(correction.heightBound(forQuestion: 800) == .atMost(200))
        let frames = s.layout.targetFrames(scrollOffset: 0, metrics: s.metrics()!)
        #expect(frames[WindowId(1)]?.height == 200)
        #expect(s.layout.naturalFrames(scrollOffset: 0, metrics: s.metrics()!)[WindowId(1)]?.height == 200)
        #expect(fx.isEmpty)
        #expect(EngineFix.placement(of: WindowId(1), in: Engine.reduce(s, .dragEnded).1) == nil)
    }

    @Test func aCappedWindowKeepsItsHeightWhenParkedAndComingBackIsAMove() {
        var s = Self.twoColumns()
        (s, _) = Engine.reduce(s, .placementCorrected(
            WindowId(1), requested: Rect(x: 0, y: 0, width: EngineFix.third, height: 800),
            actual: Rect(x: 0, y: 0, width: EngineFix.third, height: 200)))
        let metrics = s.metrics()!

        var cursor = 0
        let tiled = try! #require(s.layout.targetFrames(scrollOffset: 0, metrics: metrics)[WindowId(1)])
        let parked = try! #require(s.layout.parkedFrames(metrics: metrics,
                                                         parkingFrom: &cursor)[WindowId(1)])
        #expect(tiled.size == parked.size)
        #expect(parked.size == Size(width: EngineFix.third.rounded(), height: 200))
    }

    @Test func aShorterAnswerCapsTheWindowInItsColumnAndTheStackmateTakesTheRest() {
        var s = EngineFix.run(EngineFix.booted(config: EngineFix.halfWidthSnap),
                              [.windowCreated(EngineFix.snapshot(1)), .windowCreated(EngineFix.snapshot(2))]).0
        (s, _) = Engine.reduce(s, .command(.consumeOrExpel(.left)))
        #expect(s.layout.columns.count == 1)

        let asked = try! #require(s.layout.targetFrames(scrollOffset: 0, metrics: s.metrics()!)[WindowId(2)])
        #expect(asked.height == 400)
        var short = asked
        short.size.height = 200
        (s, _) = Engine.reduce(s, .placementCorrected(WindowId(2), requested: asked, actual: short))

        let frames = s.layout.targetFrames(scrollOffset: 0, metrics: s.metrics()!)
        let w1 = try! #require(frames[WindowId(1)])
        let w2 = try! #require(frames[WindowId(2)])
        #expect(w2.height == 200)
        #expect(w1.height == 600)
        #expect(w1.height + w2.height == 800)
        let (upper, lower) = w1.minY <= w2.minY ? (w1, w2) : (w2, w1)
        #expect(lower.minY == upper.minY + upper.height)
    }

    @Test func aHeightCorrectionUnderARaisedCoverSpringsTheStackRatherThanJumpingIt() {
        // A re-division has no single number to interpolate, so it rides the displacement animator.
        var s = EngineFix.run(EngineFix.booted(config: EngineFix.halfWidth),
                              [.windowCreated(EngineFix.snapshot(1)), .windowCreated(EngineFix.snapshot(2))]).0
        (s, _) = Engine.reduce(s, .command(.consumeOrExpel(.left)))
        s = EngineFix.settle(s)

        (s, _) = Engine.reduce(s, .command(.cycleWidth))               // open a session
        for w in s.transition?.windows ?? [] {
            (s, _) = Engine.reduce(s, .captureReady(w))
        }
        (s, _) = Engine.reduce(s, .coverOnScreen(MonitorId(1)))
        #expect(s.motion.isCovered(on: s.monitors.focused))

        let asked = try! #require(s.layout.targetFrames(scrollOffset: s.viewport.offset.target,
                                                        metrics: s.metrics()!)[WindowId(2)])
        var short = asked
        short.size.height = 200
        let (corrected, fx) = Engine.reduce(s, .placementCorrected(WindowId(2), requested: asked,
                                                                   actual: short))
        s = corrected

        let capped = try! #require(s.motion.windowAnimator(WindowId(2)))
        #expect(capped.current.height != 0)
        #expect(capped.current.width == 0)
        #expect(s.motion.windowAnimator(WindowId(1))?.current.height != 0)

        let done = EngineFix.settle(s, fx)
        #expect(done.motion.displacement(of: WindowId(2)) == .zero)
        #expect(done.layout.targetFrames(scrollOffset: 0, metrics: done.metrics()!)[WindowId(2)]?.height
                == 200)
    }

    @Test func anAppThatAlwaysReturnsShorterCannotWalkItsSlotDown() {
        var s = Self.twoColumns()
        func height(_ s: State) -> Double? {
            s.layout.targetFrames(scrollOffset: 0, metrics: s.metrics()!)[WindowId(1)]?.height
        }

        (s, _) = Engine.reduce(s, .placementCorrected(
            WindowId(1), requested: Rect(x: 0, y: 0, width: EngineFix.third, height: 800),
            actual: Rect(x: 0, y: 0, width: EngineFix.third, height: 200)))
        #expect(height(s) == 200)

        for step in 1...5 {
            (s, _) = Engine.reduce(s, .placementCorrected(
                WindowId(1), requested: Rect(x: 0, y: 0, width: EngineFix.third, height: 200),
                actual: Rect(x: 0, y: 0, width: EngineFix.third, height: 200 - Double(step) * 8)))
            #expect(height(s) == 200, "step \(step)")
        }

        (s, _) = Engine.reduce(s, .placementCorrected(
            WindowId(1), requested: Rect(x: 0, y: 0, width: EngineFix.third, height: 200),
            actual: Rect(x: 0, y: 0, width: EngineFix.third, height: 500)))
        #expect(height(s) == 500)
    }

}
