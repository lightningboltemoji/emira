import Foundation
import Testing
import EmiraMotion
@testable import EmiraCore

@Suite struct EngineStructuralEditTests {

    static let structuralCommands: [Command] =
        Direction.allCases.map { Command.moveWindow($0) }
        + Direction.allCases.map { Command.consumeOrExpel($0) }

    // `halfWidth` throughout: two 500-wide columns fill the 1000-wide viewport, so nothing parks or
    // scrolls and every frame is (0|500, 0, 500, 800), or its 400-tall halves in a two-window column.

    @Test func moveWindowLeftSwapsAColumnWithItsNeighbourAndKeepsFocus() {
        let (s, _) = EngineFix.run(EngineFix.booted(config: EngineFix.halfWidthSnap), [
            .windowCreated(EngineFix.snapshot(1)),
            .windowCreated(EngineFix.snapshot(2)),          // focused, column 1
        ])
        let (n, fx) = Engine.reduce(s, .command(.moveWindow(.left)))
        #expect(n.layout.columns.map(\.windowIds) == [[WindowId(2)], [WindowId(1)]])
        #expect(n.world.focusedWindow == WindowId(2))
        #expect(EngineFix.approx(EngineFix.placement(of: WindowId(2), in: fx) ?? .zero,
                                 Rect(x: 0, y: 0, width: 500, height: 800)))
        #expect(EngineFix.approx(EngineFix.placement(of: WindowId(1), in: fx) ?? .zero,
                                 Rect(x: 500, y: 0, width: 500, height: 800)))
        #expect(!fx.contains(.focus(WindowId(2))))     // focus never left; a redundant AX set can raise
        #expect(!fx.contains(.raise(WindowId(2))))     // tiled windows in a column don't overlap
    }

    @Test func moveWindowRightAtTheRightEdgeIsANoOp() {
        let (s, _) = EngineFix.run(EngineFix.booted(config: EngineFix.halfWidth), [
            .windowCreated(EngineFix.snapshot(1)),
            .windowCreated(EngineFix.snapshot(2)),          // focused, already rightmost
        ])
        let (n, fx) = Engine.reduce(s, .command(.moveWindow(.right)))
        #expect(fx.isEmpty)
        #expect(n == s)
    }

    @Test func moveWindowLeftAtTheLeftEdgeIsANoOp() {
        var (s, _) = EngineFix.run(EngineFix.booted(config: EngineFix.halfWidth), [
            .windowCreated(EngineFix.snapshot(1)),
            .windowCreated(EngineFix.snapshot(2)),
        ])
        (s, _) = Engine.reduce(s, .focusChanged(WindowId(1), origin: .system))   // leftmost column
        let (n, fx) = Engine.reduce(s, .command(.moveWindow(.left)))
        #expect(fx.isEmpty)
        #expect(n == s)
    }

    /// The column it lands in is a fresh one: a consume then an expel restores the arrangement, not
    /// the identity.
    @Test func aStackedWindowMovedSidewaysPopsOutIntoItsOwnColumn() {
        var (s, _) = EngineFix.run(EngineFix.booted(config: EngineFix.halfWidth), [
            .windowCreated(EngineFix.snapshot(1)),
            .windowCreated(EngineFix.snapshot(2)),
        ])
        let original = s.layout.columns[1].id
        (s, _) = Engine.reduce(s, .command(.consumeOrExpel(.left)))
        #expect(s.layout.columns.map(\.windowIds) == [[WindowId(1), WindowId(2)]])

        let (n, _) = Engine.reduce(s, .command(.moveWindow(.right)))
        #expect(n.layout.columns.map(\.windowIds) == [[WindowId(1)], [WindowId(2)]])
        #expect(n.layout.columns[1].id != original)
    }

    @Test func moveWindowDownSwapsItWithTheWindowBelowItInTheStack() {
        var (s, _) = EngineFix.run(EngineFix.booted(config: EngineFix.halfWidthSnap), [
            .windowCreated(EngineFix.snapshot(1)),
            .windowCreated(EngineFix.snapshot(2)),
        ])
        (s, _) = Engine.reduce(s, .command(.consumeOrExpel(.left)))   // → one column [w1, w2]
        (s, _) = Engine.reduce(s, .focusChanged(WindowId(1), origin: .system))         // focus the top of the stack

        let (n, fx) = Engine.reduce(s, .command(.moveWindow(.down)))
        #expect(n.layout.columns[0].windowIds == [WindowId(2), WindowId(1)])
        #expect(EngineFix.approx(EngineFix.placement(of: WindowId(2), in: fx) ?? .zero,
                                 Rect(x: 0, y: 0, width: 500, height: 400)))
        #expect(EngineFix.approx(EngineFix.placement(of: WindowId(1), in: fx) ?? .zero,
                                 Rect(x: 0, y: 400, width: 500, height: 400)))
    }

    @Test func moveWindowUpAtTheTopOfTheStackIsANoOp() {
        var (s, _) = EngineFix.run(EngineFix.booted(config: EngineFix.halfWidth), [
            .windowCreated(EngineFix.snapshot(1)),
            .windowCreated(EngineFix.snapshot(2)),
        ])
        (s, _) = Engine.reduce(s, .command(.consumeOrExpel(.left)))
        (s, _) = Engine.reduce(s, .focusChanged(WindowId(1), origin: .system))         // already row 0
        let (n, fx) = Engine.reduce(s, .command(.moveWindow(.up)))
        #expect(fx.isEmpty)
        #expect(n == s)
    }

    @Test func consumeLeftMergesALoneWindowIntoTheBottomOfTheColumnOnItsLeft() {
        let (s, _) = EngineFix.run(EngineFix.booted(config: EngineFix.halfWidthSnap), [
            .windowCreated(EngineFix.snapshot(1)),
            .windowCreated(EngineFix.snapshot(2)),          // focused, alone in column 1
        ])
        let (n, fx) = Engine.reduce(s, .command(.consumeOrExpel(.left)))
        #expect(n.layout.columns.count == 1)
        #expect(n.layout.columns[0].windowIds == [WindowId(1), WindowId(2)])
        #expect(n.world.focusedWindow == WindowId(2))
        #expect(EngineFix.approx(EngineFix.placement(of: WindowId(1), in: fx) ?? .zero,
                                 Rect(x: 0, y: 0, width: 500, height: 400)))
        #expect(EngineFix.approx(EngineFix.placement(of: WindowId(2), in: fx) ?? .zero,
                                 Rect(x: 0, y: 400, width: 500, height: 400)))
    }

    @Test func consumeRightMergesALoneWindowIntoTheTopOfTheColumnOnItsRight() {
        var (s, _) = EngineFix.run(EngineFix.booted(config: EngineFix.halfWidth), [
            .windowCreated(EngineFix.snapshot(1)),
            .windowCreated(EngineFix.snapshot(2)),
        ])
        let rightColumn = s.layout.columns[1].id
        (s, _) = Engine.reduce(s, .focusChanged(WindowId(1), origin: .system))         // the lone window on the left

        let (n, _) = Engine.reduce(s, .command(.consumeOrExpel(.right)))
        #expect(n.layout.columns.count == 1)
        #expect(n.layout.columns[0].windowIds == [WindowId(1), WindowId(2)])
        #expect(n.layout.columns[0].id == rightColumn)                 // the survivor is the target
    }

    @Test func expelPushesAStackedWindowOutIntoANewColumnOnThatSide() {
        var (s, _) = EngineFix.run(EngineFix.booted(config: EngineFix.halfWidth), [
            .windowCreated(EngineFix.snapshot(1)),
            .windowCreated(EngineFix.snapshot(2)),
        ])
        (s, _) = Engine.reduce(s, .command(.consumeOrExpel(.left)))   // → [[w1, w2]], w2 focused
        let (n, _) = Engine.reduce(s, .command(.consumeOrExpel(.right)))
        #expect(n.layout.columns.map(\.windowIds) == [[WindowId(1)], [WindowId(2)]])
    }

    @Test func consumeAndExpelAreEachOthersInverse() {
        var (s, _) = EngineFix.run(EngineFix.booted(config: EngineFix.halfWidth), [
            .windowCreated(EngineFix.snapshot(1)),
            .windowCreated(EngineFix.snapshot(2)),
        ])
        let arrangement = s.layout.columns.map(\.windowIds)
        (s, _) = Engine.reduce(s, .command(.consumeOrExpel(.left)))
        (s, _) = Engine.reduce(s, .command(.consumeOrExpel(.right)))
        #expect(s.layout.columns.map(\.windowIds) == arrangement)
        #expect(EngineFix.approxScalar(s.viewport.offset.current, 0))
    }

    /// The pulled window moves, not the focused one, so no `.focus` is owed.
    @Test func consumeDownPullsTheTopOfTheNextColumnIntoTheBottomOfThisOne() {
        var (s, _) = EngineFix.run(EngineFix.booted(config: EngineFix.halfWidth), [
            .windowCreated(EngineFix.snapshot(1)),
            .windowCreated(EngineFix.snapshot(2)),
            .windowCreated(EngineFix.snapshot(3)),
        ])
        (s, _) = Engine.reduce(s, .focusChanged(WindowId(1), origin: .system))
        let (n, fx) = Engine.reduce(s, .command(.consumeOrExpel(.down)))
        #expect(n.layout.columns.map(\.windowIds) == [[WindowId(1), WindowId(2)], [WindowId(3)]])
        #expect(n.world.focusedWindow == WindowId(1))
        #expect(!fx.contains(.focus(WindowId(1))))
    }

    @Test func consumeUpPushesTheFocusedWindowOutIntoItsOwnColumnOnTheRight() {
        var (s, _) = EngineFix.run(EngineFix.booted(config: EngineFix.halfWidth), [
            .windowCreated(EngineFix.snapshot(1)),
            .windowCreated(EngineFix.snapshot(2)),
        ])
        (s, _) = Engine.reduce(s, .command(.consumeOrExpel(.left)))   // → [[w1, w2]]
        (s, _) = Engine.reduce(s, .focusChanged(WindowId(1), origin: .system))
        let (n, _) = Engine.reduce(s, .command(.consumeOrExpel(.up)))
        #expect(n.layout.columns.map(\.windowIds) == [[WindowId(2)], [WindowId(1)]])
    }

    @Test func consumeUpOnAWindowAlreadyAloneInItsColumnIsANoOp() {
        let (s, _) = EngineFix.run(EngineFix.booted(config: EngineFix.halfWidth), [
            .windowCreated(EngineFix.snapshot(1)),
            .windowCreated(EngineFix.snapshot(2)),
        ])
        let (n, fx) = Engine.reduce(s, .command(.consumeOrExpel(.up)))
        #expect(fx.isEmpty)
        #expect(n == s)                                // catches a destroy-and-remint of the column
    }

    @Test func consumeWithNoColumnOnThatSideIsANoOp() {
        var (s, _) = EngineFix.run(EngineFix.booted(config: EngineFix.halfWidth), [
            .windowCreated(EngineFix.snapshot(1)),
            .windowCreated(EngineFix.snapshot(2)),          // focused, rightmost
        ])
        let (right, rfx) = Engine.reduce(s, .command(.consumeOrExpel(.right)))
        #expect(rfx.isEmpty)
        #expect(right == s)

        (s, _) = Engine.reduce(s, .focusChanged(WindowId(1), origin: .system))         // leftmost
        let (left, lfx) = Engine.reduce(s, .command(.consumeOrExpel(.left)))
        #expect(lfx.isEmpty)
        #expect(left == s)
    }

    @Test func consumeDownWithNoColumnToTheRightIsANoOp() {
        let (s, _) = EngineFix.run(EngineFix.booted(config: EngineFix.halfWidth), [
            .windowCreated(EngineFix.snapshot(1)),
            .windowCreated(EngineFix.snapshot(2)),          // focused, rightmost
        ])
        let (n, fx) = Engine.reduce(s, .command(.consumeOrExpel(.down)))
        #expect(fx.isEmpty)
        #expect(n == s)
    }

    /// Unlike a consume with no neighbour, which is a no-op: index 0 is an ordinary position on an
    /// unbounded strip.
    @Test func expellingAtTheStripOriginStillCreatesTheColumn() {
        var (s, _) = EngineFix.run(EngineFix.booted(config: EngineFix.halfWidth), [
            .windowCreated(EngineFix.snapshot(1)),
            .windowCreated(EngineFix.snapshot(2)),
        ])
        (s, _) = Engine.reduce(s, .command(.consumeOrExpel(.left)))   // → one column at index 0
        let (n, _) = Engine.reduce(s, .command(.consumeOrExpel(.left)))
        #expect(n.layout.columns.map(\.windowIds) == [[WindowId(2)], [WindowId(1)]])
    }

    @Test func structuralCommandsWithNothingFocusedAreSilent() {
        let s = EngineFix.booted()
        for command in Self.structuralCommands {
            let (n, fx) = Engine.reduce(s, .command(command))
            #expect(fx.isEmpty, "\(command)")
            #expect(n == s, "\(command)")
        }
    }

    /// The reconcile at the top of every handler still runs, so the comparison is against a bare
    /// reconcile rather than the untouched layout.
    @Test func structuralCommandsMakeNoEditBeforeADisplayIsKnown() {
        let (s, _) = EngineFix.run(State(), [
            .windowCreated(EngineFix.snapshot(1)),
            .windowCreated(EngineFix.snapshot(2)),
        ])
        // `Workspaces`' equality covers the shared `ColumnAllocator`, so a handler that minted a
        // `ColumnId` on its way to doing nothing is caught too.
        var reconciled = s.workspaces
        reconciled.reconcile(tiledWindowIds: s.world.tiledWindowIds, onto: s.monitors.shown)
        for command in Self.structuralCommands {
            let (n, fx) = Engine.reduce(s, .command(command))
            #expect(fx.isEmpty, "\(command)")
            #expect(n.workspaces == reconciled, "\(command)")
        }
    }

    @Test func structuralCommandsAreSilentForAWindowNotOnTheStrip() {
        var (s, _) = EngineFix.run(EngineFix.booted(config: EngineFix.halfWidth), [
            .windowCreated(EngineFix.snapshot(1)),
            .windowCreated(EngineFix.snapshot(2, role: .dialog)),   // never joins the strip
        ])
        (s, _) = Engine.reduce(s, .focusChanged(WindowId(2), origin: .system))  // …but can still hold focus
        for command in Self.structuralCommands {
            let (n, fx) = Engine.reduce(s, .command(command))
            #expect(fx.isEmpty, "\(command)")
            #expect(n == s, "\(command)")
        }
    }

    /// A swap in full view is entirely structural motion, and the case a scroll alone would snap on.
    @Test func aStructuralEditOpensATransitionEvenWhenTheViewportNeverMoves() {
        let (s, _) = EngineFix.run(EngineFix.booted(config: EngineFix.halfWidth), [
            .windowCreated(EngineFix.snapshot(1)),
            .windowCreated(EngineFix.snapshot(2)),
        ])
        for command in [Command.moveWindow(.left), .consumeOrExpel(.left)] {
            let (n, fx) = Engine.reduce(s, .command(command))
            #expect(n.motion.isTransitioning, "\(command)")
            #expect(!EngineFix.capturedIds(in: fx).isEmpty, "\(command)")
            #expect(!n.motion.windowAnimators.isEmpty, "\(command)")
            #expect(!EngineFix.hasEffect(fx) { if case .setFrame = $0 { return true }; return false },
                    "\(command)")
            #expect(EngineFix.approxScalar(n.viewport.offset.target,
                                           s.viewport.offset.current), "\(command)")
        }
    }

    /// What lets the placement tests above assert frames directly.
    @Test func withTransitionOffAStructuralEditSnaps() {
        let (s, _) = EngineFix.run(EngineFix.booted(config: EngineFix.halfWidthSnap), [
            .windowCreated(EngineFix.snapshot(1)),
            .windowCreated(EngineFix.snapshot(2)),
            .windowCreated(EngineFix.snapshot(3)),
        ])
        for command in Self.structuralCommands {
            let (n, fx) = Engine.reduce(s, .command(command))
            #expect(!n.motion.isTransitioning, "\(command)")
            #expect(EngineFix.capturedIds(in: fx).isEmpty, "\(command)")
            #expect(n.motion.windowAnimators.isEmpty, "\(command)")
        }
    }

    /// `natural(after) + displacement(0) == natural(before)` on every window, or the raise pops. A
    /// consume, because it changes heights as well as positions.
    @Test func theFirstFrameOfAStructuralEditReproducesTheOldLayoutExactly() {
        var (s, _) = EngineFix.run(EngineFix.booted(config: EngineFix.halfWidth), [
            .windowCreated(EngineFix.snapshot(1)),
            .windowCreated(EngineFix.snapshot(2)),
        ])
        let metrics = try! #require(s.metrics())
        let before = s.layout.naturalFrames(scrollOffset: s.viewport.offset.current,
                                            metrics: metrics)

        (s, _) = Engine.reduce(s, .command(.consumeOrExpel(.left)))
        var fx: [Effect] = []
        for w in s.transition?.windows ?? [] {
            let (n, f) = Engine.reduce(s, .captureReady(w)); s = n; fx += f
        }
        (s, _) = Engine.reduce(s, .coverOnScreen(MonitorId(1)))
        #expect(s.motion.isCovered(on: s.monitors.focused))

        // The raise emits no blit, so the first frame is the next tick's.
        let (ticked, tickFx) = Engine.reduce(s, .tick(dt: 1e-6))
        _ = ticked
        for effect in tickFx {
            guard case .setLayerFrame(let layer, let rect) = effect else { continue }
            let window = try! #require(s.transition?.bindings.first { $0.layer == layer }?.window)
            let was = try! #require(before[window])
            #expect(EngineFix.approx(rect, was), "layer for \(window) popped at the raise")
        }
    }

    /// A cover stacks its layers in binding order, so only an explicit elevation puts the mover on top.
    @Test func aSwapDrawsTheMovedWindowOverTheOneItTradesPlacesWith() {
        var (s, _) = EngineFix.run(EngineFix.booted(config: EngineFix.halfWidth), [
            .windowCreated(EngineFix.snapshot(1)),
            .windowCreated(EngineFix.snapshot(2)),          // focused, alone in column 1
        ])
        (s, _) = Engine.reduce(s, .command(.moveWindow(.left)))
        #expect(s.transition?.elevated == WindowId(2))

        var fx: [Effect] = []
        for w in s.transition?.windows ?? [] {
            let (n, f) = Engine.reduce(s, .captureReady(w)); s = n; fx += f
        }
        let movers = try! #require(s.motion.layerIds(for: WindowId(2)).first)
        #expect(fx.contains(.elevateLayer(movers)))

        // Inside the raise's presentation run, before any teleport, so no frame is composited with the
        // wrong window on top.
        let raiseIndex = try! #require(fx.firstIndex { if case .beginTransition = $0 { return true }
                                                       return false })
        let elevateIndex = try! #require(fx.firstIndex(of: .elevateLayer(movers)))
        let firstTruth = fx.firstIndex { if case .setFrame = $0 { return true }; return false }
        #expect(elevateIndex == raiseIndex + 1)
        #expect(firstTruth.map { elevateIndex < $0 } ?? true)
    }

    /// `extendCover` appends its layers on top, burying the mover. Five columns, so a scroll can reach
    /// past the shoulder the sweep already carries.
    @Test func growingTheCoverReElevatesTheMoverOverTheNewcomer() {
        var (s, _) = EngineFix.run(EngineFix.booted(config: EngineFix.fullWidth), [
            .windowCreated(EngineFix.snapshot(1)),
            .windowCreated(EngineFix.snapshot(2)),
            .windowCreated(EngineFix.snapshot(3)),
            .windowCreated(EngineFix.snapshot(4)),
            .windowCreated(EngineFix.snapshot(5)),          // focused, rightmost
        ])
        (s, _) = Engine.reduce(s, .command(.moveWindow(.left)))
        for w in s.transition?.windows ?? [] { (s, _) = Engine.reduce(s, .captureReady(w)) }
        (s, _) = Engine.reduce(s, .coverOnScreen(MonitorId(1)))
        #expect(s.motion.isCovered(on: s.monitors.focused))
        let scoped = Set(s.transition?.windows ?? [])

        var fx: [Effect] = []
        (s, fx) = Engine.reduce(s, .command(.focus(.left)))
        let newcomers = EngineFix.capturedIds(in: fx).filter { !scoped.contains($0) }
        try! #require(!newcomers.isEmpty)

        var extendFx: [Effect] = []
        for w in newcomers { let (n, f) = Engine.reduce(s, .captureReady(w)); s = n; extendFx += f }

        let extendIndex = try! #require(extendFx.firstIndex { if case .extendCover = $0 { return true }
                                                              return false })
        let mover = try! #require(s.motion.layerIds(for: WindowId(5)).first)
        let elevateIndex = try! #require(extendFx.firstIndex(of: .elevateLayer(mover)))
        #expect(elevateIndex > extendIndex)     // after the addition, or it would be buried again
    }

    /// The displacement is a lag, so landed means the animators are gone, not parked at a value.
    @Test func bothColumnsOfASwapAnimateAndTheDisplacementsDecayToZero() {
        var (s, _) = EngineFix.run(EngineFix.booted(config: EngineFix.halfWidth), [
            .windowCreated(EngineFix.snapshot(1)),
            .windowCreated(EngineFix.snapshot(2)),
        ])
        (s, _) = Engine.reduce(s, .command(.moveWindow(.left)))
        // w2 was at x = 500 and now belongs at 0, so it lags to the *right*; w1 the other way.
        #expect(s.motion.displacement(of: WindowId(2)).minX == 500)
        #expect(s.motion.displacement(of: WindowId(1)).minX == -500)

        let (done, dfx) = EngineFix.drive(s)
        #expect(dfx.contains(.endTransition(MonitorId(1))))
        #expect(done.motion.windowAnimators.isEmpty)
        #expect(!done.motion.isTransitioning)
    }

    @Test func aConsumeAnimatesTheStackmateHeightToMakeRoom() {
        var (s, _) = EngineFix.run(EngineFix.booted(config: EngineFix.halfWidth), [
            .windowCreated(EngineFix.snapshot(1)),
            .windowCreated(EngineFix.snapshot(2)),
        ])
        (s, _) = Engine.reduce(s, .command(.consumeOrExpel(.left)))
        #expect(s.motion.displacement(of: WindowId(1)).height == 400)   // 800 was, 400 belongs

        for w in s.transition?.windows ?? [] { (s, _) = Engine.reduce(s, .captureReady(w)) }
        (s, _) = Engine.reduce(s, .coverOnScreen(MonitorId(1)))
        let (mid, midFx) = Engine.reduce(s, .tick(dt: 0.08))
        let layer = try! #require(mid.motion.layerIds(for: WindowId(1)).first)
        let frame = try! #require(EngineFix.layerFrame(of: layer, in: midFx))
        #expect(frame.height < 800 && frame.height > 400)
    }

    @Test func aStructuralEditMidScrollComposesWithTheRunningOffset() {
        var (s, _) = EngineFix.run(EngineFix.booted(config: EngineFix.fullWidth), [
            .windowCreated(EngineFix.snapshot(1)),
            .windowCreated(EngineFix.snapshot(2)),
            .windowCreated(EngineFix.snapshot(3)),
        ])
        (s, _) = Engine.reduce(s, .command(.focus(.left)))
        for w in s.transition?.windows ?? [] { (s, _) = Engine.reduce(s, .captureReady(w)) }
        (s, _) = Engine.reduce(s, .coverOnScreen(MonitorId(1)))
        (s, _) = Engine.reduce(s, .tick(dt: 0.05))
        let travelling = s.viewport.offset.current
        #expect(!s.motion.isSettled)

        (s, _) = Engine.reduce(s, .command(.moveWindow(.left)))
        #expect(s.motion.isCovered(on: s.monitors.focused))                       // one session, never a second
        #expect(!s.motion.windowAnimators.isEmpty)
        #expect(s.viewport.offset.current == travelling)

        let (done, dfx) = EngineFix.drive(s)
        #expect(dfx.contains(.endTransition(MonitorId(1))))
        #expect(done.motion.windowAnimators.isEmpty)
    }

    /// The double press: the displacement is nudged by the new layout delta rather than rebuilt.
    @Test func aSecondEditMidFlightIsPositionContinuous() {
        var (s, _) = EngineFix.run(EngineFix.booted(config: EngineFix.halfWidth), [
            .windowCreated(EngineFix.snapshot(1)),
            .windowCreated(EngineFix.snapshot(2)),
            .windowCreated(EngineFix.snapshot(3)),
        ])
        (s, _) = Engine.reduce(s, .focusChanged(WindowId(3), origin: .system))
        (s, _) = Engine.reduce(s, .command(.moveWindow(.left)))
        for w in s.transition?.windows ?? [] { (s, _) = Engine.reduce(s, .captureReady(w)) }
        (s, _) = Engine.reduce(s, .coverOnScreen(MonitorId(1)))
        var tickFx: [Effect] = []
        (s, tickFx) = Engine.reduce(s, .tick(dt: 0.05))

        let layer = try! #require(s.motion.layerIds(for: WindowId(3)).first)
        let before = try! #require(EngineFix.layerFrame(of: layer, in: tickFx))
        #expect(s.motion.windowAnimator(WindowId(3))?.x.velocity != 0)

        (s, _) = Engine.reduce(s, .command(.moveWindow(.left)))
        let (_, afterFx) = Engine.reduce(s, .tick(dt: 1e-6))
        let after = try! #require(EngineFix.layerFrame(of: layer, in: afterFx))
        #expect(abs(after.minX - before.minX) < 1.0, "the layer jumped: \(before) → \(after)")
        #expect(s.motion.windowAnimator(WindowId(3))?.x.velocity != 0)
    }

    @Test func aStructuralEditUsesTheMovementSpring() {
        var config = EngineFix.halfWidth
        config.moveSpring = .snappy
        let (s, _) = EngineFix.run(EngineFix.booted(config: config), [
            .windowCreated(EngineFix.snapshot(1)),
            .windowCreated(EngineFix.snapshot(2)),
        ])
        let (n, _) = Engine.reduce(s, .command(.moveWindow(.left)))
        #expect(n.motion.windowAnimator(WindowId(2))?.x.params == SpringParams.snappy)
    }

    /// Its animator would measure a lag against nothing and hold `isSettled`, the transition's close
    /// gate.
    @Test func destroyingAWindowMidTransitionRetiresItsDisplacement() {
        var (s, _) = EngineFix.run(EngineFix.booted(config: EngineFix.halfWidth), [
            .windowCreated(EngineFix.snapshot(1)),
            .windowCreated(EngineFix.snapshot(2)),
        ])
        (s, _) = Engine.reduce(s, .command(.moveWindow(.left)))
        #expect(s.motion.windowAnimator(WindowId(2)) != nil)

        (s, _) = Engine.reduce(s, .windowDestroyed(WindowId(2)))
        #expect(s.motion.windowAnimator(WindowId(2)) == nil)
    }

    /// Every handler reconciles at its top, and an arrangement the reconcile undoes would still pass
    /// every single-command test.
    @Test func aStructuralMoveSurvivesTheReconcileAtTheTopOfTheNextCommand() {
        var (s, _) = EngineFix.run(EngineFix.booted(config: EngineFix.halfWidth), [
            .windowCreated(EngineFix.snapshot(1)),
            .windowCreated(EngineFix.snapshot(2)),
        ])
        (s, _) = Engine.reduce(s, .command(.moveWindow(.left)))
        let arranged = s.layout.columns
        (s, _) = Engine.reduce(s, .dragEnded)
        #expect(s.layout.columns == arranged)
        (s, _) = Engine.reduce(s, .command(.focus(.right)))
        #expect(s.layout.columns == arranged)
    }

    @Test func aRunOfStructuralCommandsNeverBreaksTheStripsInvariants() {
        var (s, _) = EngineFix.run(EngineFix.booted(config: EngineFix.halfWidth), [
            .windowCreated(EngineFix.snapshot(1)),
            .windowCreated(EngineFix.snapshot(2)),
            .windowCreated(EngineFix.snapshot(3)),
            .windowCreated(EngineFix.snapshot(4)),
        ])
        let script: [Command] = [
            .consumeOrExpel(.left), .moveWindow(.down), .moveWindow(.left), .consumeOrExpel(.up),
            .moveWindow(.right), .consumeOrExpel(.down), .consumeOrExpel(.right), .moveWindow(.up),
            .consumeOrExpel(.left), .moveWindow(.right), .consumeOrExpel(.down),
        ]
        for command in script {
            (s, _) = Engine.reduce(s, .command(command))
            let ids = s.layout.allWindowIds
            #expect(s.layout.columns.allSatisfy { !$0.windowIds.isEmpty }, "empty column: \(command)")
            #expect(Set(ids).count == ids.count, "duplicate window: \(command)")
            #expect(Set(ids) == Set(s.world.tiledWindowIds), "layout/world drift: \(command)")
            let focused = try! #require(s.world.focusedWindow)
            #expect(s.layout.columnIndex(ofWindow: focused) != nil, "focus stranded: \(command)")
        }
    }

    /// Asserted as the animator's absence: an orphan settles, so the transition would close either way.
    @Test func aConsumeThatDestroysAColumnRetiresItsWidthAnimator() {
        var (s, _) = EngineFix.run(EngineFix.booted(), [
            .windowCreated(EngineFix.snapshot(1)),
            .windowCreated(EngineFix.snapshot(2)),          // focused, column 1
        ])
        let doomed = s.layout.columns[1].id
        (s, _) = Engine.reduce(s, .command(.cycleWidth))
        for w in s.transition?.windows ?? [] { (s, _) = Engine.reduce(s, .captureReady(w)) }
        (s, _) = Engine.reduce(s, .coverOnScreen(MonitorId(1)))
        #expect(s.motion.columnWidth(doomed) != nil)

        (s, _) = Engine.reduce(s, .command(.consumeOrExpel(.left)))
        #expect(s.layout.columnIndex(withId: doomed) == nil)
        #expect(s.motion.columnWidth(doomed) == nil)
        #expect(s.motion.currentColumnWidths.isEmpty)

        let (done, dfx) = EngineFix.drive(s)
        #expect(!done.motion.isTransitioning)
        #expect(dfx.contains(.endTransition(MonitorId(1))))
        #expect(done.layout.columns.count == 1)
    }

    /// A consume, because a column swap under `fullWidth` would rightly emit nothing: the focused column
    /// is flush left before and after.
    @Test func aStructuralEditMidTransitionRidesTheOpenSessionAndRePlacesTheReals() {
        var (s, _) = EngineFix.run(EngineFix.booted(config: EngineFix.fullWidth), [
            .windowCreated(EngineFix.snapshot(1)),
            .windowCreated(EngineFix.snapshot(2)),
            .windowCreated(EngineFix.snapshot(3)),
        ])
        (s, _) = Engine.reduce(s, .command(.focus(.left)))     // → w2, an animated scroll
        for w in s.transition?.windows ?? [] { (s, _) = Engine.reduce(s, .captureReady(w)) }
        (s, _) = Engine.reduce(s, .coverOnScreen(MonitorId(1)))
        #expect(s.motion.isCovered(on: s.monitors.focused))

        let (n, fx) = Engine.reduce(s, .command(.consumeOrExpel(.left)))
        #expect(n.layout.columns.map(\.windowIds) == [[WindowId(1), WindowId(2)], [WindowId(3)]])
        #expect(n.motion.isCovered(on: n.monitors.focused))                    // one session throughout, never a second
        #expect(!EngineFix.hasEffect(fx) { if case .beginTransition = $0 { return true }; return false })
        // `w1` comes in from parking, and a window sliding into view with no captured layer is a hole in
        // the cover.
        let scoped = Set(n.transition?.windows ?? [])
        #expect(scoped.contains(WindowId(1)))
        #expect(scoped.isSuperset(of: n.layout.visibleWindowIds(
            scrollOffset: n.viewport.offset.target, metrics: n.metrics()!)))
        #expect(EngineFix.approx(EngineFix.placement(of: WindowId(1), in: fx) ?? .zero,
                                 Rect(x: 0, y: 0, width: 1000, height: 400)))
        #expect(EngineFix.approx(EngineFix.placement(of: WindowId(2), in: fx) ?? .zero,
                                 Rect(x: 0, y: 400, width: 1000, height: 400)))

        let (done, dfx) = EngineFix.drive(n)
        #expect(!done.motion.isTransitioning)
        #expect(dfx.contains(.endTransition(MonitorId(1))))
    }

}
