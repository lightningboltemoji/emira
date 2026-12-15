import Foundation
import Testing
import EmiraMotion
@testable import EmiraCore

@Suite struct EngineFullscreenTests {

    static func stackedStrip() -> State {
        var s = EngineFix.run(EngineFix.booted(config: EngineFix.halfWidthSnap), [
            .windowCreated(EngineFix.snapshot(1)),
            .windowCreated(EngineFix.snapshot(2)),
            .windowCreated(EngineFix.snapshot(3)),
        ]).0
        (s, _) = Engine.reduce(s, .command(.consumeOrExpel(.left)))
        s = EngineFix.run(s, [.windowCreated(EngineFix.snapshot(4))]).0
        // By way of w1, which scrolls the strip home.
        for command in [Command.focus(.left), .focus(.left), .focus(.right), .focus(.down)] {
            (s, _) = Engine.reduce(s, .command(command))
        }

        #expect(s.layout.columns.map(\.windowIds)
                == [[WindowId(1)], [WindowId(2), WindowId(3)], [WindowId(4)]])
        #expect(s.world.focusedWindow == WindowId(3))
        #expect(s.viewport.offset.current == 0)
        return s
    }

    @Test func fullscreenTogglesBetweenTheColumnsOwnWidthAndTheFullStripWidth() {
        var s = EngineFix.oneThirdSnap()
        (s, _) = Engine.reduce(s, .command(.grow(.points(400.0 - EngineFix.third))))
        #expect(EngineFix.approxScalar(EngineFix.width(s), 400))

        (s, _) = Engine.reduce(s, .command(.fullscreen(.toggle)))
        #expect(s.layout.columns[0].isFullscreen)
        #expect(EngineFix.width(s) == 1000)

        (s, _) = Engine.reduce(s, .command(.fullscreen(.toggle)))
        #expect(!s.layout.columns[0].isFullscreen)
        #expect(EngineFix.approxScalar(EngineFix.width(s), 400))
    }

    @Test func fullscreenUncoversALadderRungEvenAfterThePresetsChange() {
        let config = Config(transitionMode: .off)             // ⅓ / ½ / ⅔ of 1000
        var s = EngineFix.run(EngineFix.booted(config: config), [.windowCreated(EngineFix.snapshot(1))]).0
        (s, _) = Engine.reduce(s, .command(.cycleWidth))
        #expect(EngineFix.width(s) == 500)

        (s, _) = Engine.reduce(s, .command(.fullscreen(.on)))
        #expect(EngineFix.width(s) == 1000)

        let rewritten = Config(widthPresets: PresetCycle([.proportion(0.25), .proportion(0.75)]),
                               transitionMode: .off)
        (s, _) = Engine.reduce(s, .configChanged(rewritten))
        #expect(EngineFix.width(s) == 1000)
        (s, _) = Engine.reduce(s, .command(.fullscreen(.off)))
        #expect(EngineFix.width(s) == 750)                             // index 1, now ¾
    }

    @Test func fullscreenAnimatesTheColumnWidthExactlyAsACycleDoes() {
        var (s, _) = EngineFix.run(EngineFix.booted(config: EngineFix.laddered()),
                                   [.windowCreated(EngineFix.snapshot(1))])
        let column = s.layout.columns[0].id

        let (f, ffx) = Engine.reduce(s, .command(.fullscreen(.toggle)))
        s = f
        #expect(s.motion.isTransitioning)
        #expect(EngineFix.approxScalar(s.motion.columnWidth(column)?.current ?? 0, EngineFix.third))
        #expect(EngineFix.approxScalar(s.motion.columnWidth(column)?.target ?? 0, 1000))
        #expect(EngineFix.capturedIds(in: ffx) == [WindowId(1)])

        let (done, dfx) = EngineFix.drive(s)
        #expect(dfx.contains(.endTransition(MonitorId(1))))
        #expect(EngineFix.approxScalar(EngineFix.placement(of: WindowId(1), in: dfx)?.width ?? 0, 1000))
        #expect(EngineFix.width(done) == 1000)
        #expect(done.motion.currentColumnWidths.isEmpty)
    }

    /// The gap is deliberate: gapless, whether the revealed column counts as visible comes down to the
    /// last bit of a `Double`.
    @Test func fullscreenPushesTheNeighbouringColumnOffTheViewportAndBack() {
        let config = Config(columnGap: 8, transitionMode: .off)
        var s = EngineFix.run(EngineFix.booted(config: config), [
            .windowCreated(EngineFix.snapshot(1)),
            .windowCreated(EngineFix.snapshot(2)),
        ]).0
        // Read rather than written down: with a gap, a ⅓ rung isn't 1000/3.
        let rung = EngineFix.width(s, 1)

        let (full, ffx) = Engine.reduce(s, .command(.fullscreen(.toggle)))
        s = full
        #expect(EngineFix.hasEffect(ffx) { if case .park(WindowId(1), _) = $0 { return true }; return false })
        #expect(EngineFix.width(s, 1) == 1000)

        let (back, bfx) = Engine.reduce(s, .command(.fullscreen(.toggle)))
        #expect(EngineFix.hasEffect(bfx) { if case .setFrame(WindowId(1), _) = $0 { return true }; return false })
        #expect(EngineFix.approxScalar(EngineFix.width(back, 1), rung))
    }

    @Test func anExplicitWidthVerbClearsFullscreenAndActsAtOnce() {
        var s = EngineFix.oneThirdSnap()
        (s, _) = Engine.reduce(s, .command(.fullscreen(.on)))
        #expect(EngineFix.width(s) == 1000)

        (s, _) = Engine.reduce(s, .command(.shrink(.percent(10))))
        #expect(!s.layout.columns[0].isFullscreen)
        #expect(EngineFix.width(s) == 900)

        let laddered = Config(transitionMode: .off)           // ⅓ / ½ / ⅔
        var t = EngineFix.run(EngineFix.booted(config: laddered), [.windowCreated(EngineFix.snapshot(1))]).0
        (t, _) = Engine.reduce(t, .command(.fullscreen(.on)))
        (t, _) = Engine.reduce(t, .command(.cycleWidth))
        #expect(!t.layout.columns[0].isFullscreen)
        #expect(t.layout.columns[0].widthPreset == 1)
        #expect(EngineFix.width(t) == 500)
    }

    @Test func fullscreenOnAnAlreadyFullWidthColumnIsSilentAndStillToggles() {
        let config = EngineFix.laddered(Config(widthPresets: PresetCycle([.proportion(1.0)]),
                                               transitionMode: .off))
        var s = EngineFix.run(EngineFix.booted(config: config), [.windowCreated(EngineFix.snapshot(1))]).0
        #expect(EngineFix.width(s) == 1000)

        let (full, ffx) = Engine.reduce(s, .command(.fullscreen(.toggle)))
        s = full
        #expect(ffx.isEmpty)
        #expect(!s.motion.isTransitioning)
        #expect(s.layout.columns[0].isFullscreen)

        (s, _) = Engine.reduce(s, .command(.fullscreen(.toggle)))
        #expect(!s.layout.columns[0].isFullscreen)
    }

    @Test func fullscreenOnAndOffAreAbsoluteAndIdempotent() {
        var s = EngineFix.oneThirdSnap()
        for _ in 0..<2 {
            (s, _) = Engine.reduce(s, .command(.fullscreen(.on)))
            #expect(s.layout.columns[0].isFullscreen)
        }
        for _ in 0..<2 {
            (s, _) = Engine.reduce(s, .command(.fullscreen(.off)))
            #expect(!s.layout.columns[0].isFullscreen)
        }
    }

    @Test func aWindowThatRefusedToGrowIsNotAskedAgainOnEveryScroll() {
        let config = Config(widthPresets: PresetCycle([.proportion(1.0 / 3.0)]),
                            columnGap: 8, transitionMode: .off)
        var s = EngineFix.run(EngineFix.booted(config: config), [
            .windowCreated(EngineFix.snapshot(1)),
            .windowCreated(EngineFix.snapshot(2)),
        ]).0
        (s, _) = Engine.reduce(s, .command(.focus(.left)))

        var (next, fx) = Engine.reduce(s, .command(.fullscreen(.on)))
        s = next
        let asked = try! #require(EngineFix.placement(of: WindowId(1), in: fx))
        #expect(asked.width == 1000)
        var landed = asked
        landed.size = Size(width: 400, height: asked.height)
        (s, _) = Engine.reduce(s, .placementCorrected(WindowId(1), requested: asked, actual: landed))

        #expect(EngineFix.width(s, 0) == 400)
        for direction in [Direction.right, .left, .right] {
            (next, fx) = Engine.reduce(s, .command(.focus(direction)))
            s = next
            if let re = EngineFix.placement(of: WindowId(1), in: fx) {
                #expect(re.width == 400, "focus \(direction) re-asked for \(re.width)")
            }
        }
    }

    @Test func aRefusedGrowSpringsTheLayerBackInsteadOfJumping() throws {
        let config = EngineFix.laddered(Config(widthPresets: PresetCycle([.proportion(1.0 / 3.0)]),
                                               columnGap: 8))
        var (s, _) = EngineFix.run(EngineFix.booted(config: config), [.windowCreated(EngineFix.snapshot(1))])
        (s, _) = EngineFix.drive(s)

        var (next, fx) = Engine.reduce(s, .command(.fullscreen(.on)))
        s = next
        (next, _) = Engine.reduce(s, .captureReady(WindowId(1)))
        s = next
        (next, fx) = Engine.reduce(s, .coverOnScreen(MonitorId(1)))
        s = next
        let layer = try #require(s.transition?.bindings.first?.layer)
        let asked = try #require(EngineFix.placement(of: WindowId(1), in: fx))
        #expect(asked.width == 1000)

        var widths: [Double] = []
        for _ in 0..<8 {
            (next, fx) = Engine.reduce(s, .tick(dt: 1.0 / 120))
            s = next
            if let f = EngineFix.layerFrame(of: layer, in: fx) { widths.append(f.width) }
        }
        #expect(widths.last! > EngineFix.third + 1)

        var landed = asked
        landed.size = Size(width: 400, height: asked.height)
        (s, _) = Engine.reduce(s, .placementCorrected(WindowId(1), requested: asked, actual: landed))

        widths = []
        for _ in 0..<600 {
            (next, fx) = Engine.reduce(s, .tick(dt: 1.0 / 120))
            s = next
            if let f = EngineFix.layerFrame(of: layer, in: fx) { widths.append(f.width) }
            if !s.motion.isTransitioning { break }
        }
        #expect(EngineFix.approxScalar(widths.last!, 400))
        // A clamp would step ~340 pt in one frame; the spring's biggest step is ~29.
        let biggestStep = zip(widths, widths.dropFirst()).map { abs($1 - $0) }.max() ?? 0
        #expect(biggestStep < 100, "layer jumped \(biggestStep) pt in one frame")
    }

    @Test func fullscreenWithNothingFocusedIsSilent() {
        for toggle in [Toggle.on, .off, .toggle] {
            let (s, fx) = Engine.reduce(EngineFix.booted(), .command(.fullscreen(toggle)))
            #expect(fx.isEmpty)
            #expect(s.layout.isEmpty)
        }
    }

    @Test func fullscreenExpelsAStackedWindowAndPutsItBackWhereItCameFrom() {
        var s = Self.stackedStrip()
        let home = s.layout.columns[1].id

        (s, _) = Engine.reduce(s, .command(.fullscreen(.toggle)))
        #expect(s.layout.columns.map(\.windowIds)
                == [[WindowId(1)], [WindowId(3)], [WindowId(2)], [WindowId(4)]])
        #expect(EngineFix.width(s, 1) == 1000)
        #expect(s.layout.visibleWindowIds(scrollOffset: s.viewport.offset.current,
                                          metrics: s.metrics()!) == [WindowId(3)])

        (s, _) = Engine.reduce(s, .command(.fullscreen(.toggle)))
        #expect(s.layout.columns.map(\.windowIds)
                == [[WindowId(1)], [WindowId(2), WindowId(3)], [WindowId(4)]])
        #expect(s.layout.columns[1].id == home)
        #expect(EngineFix.width(s, 1) == 500)
        #expect(s.viewport.offset.current == 0)
    }

    @Test func fullscreenRestoresTheRowWithinTheStackNotJustTheColumn() {
        var s = Self.stackedStrip()
        (s, _) = Engine.reduce(s, .command(.focus(.down)))
        s = EngineFix.run(s, []).0
        (s, _) = Engine.reduce(s, .command(.focus(.right)))
        (s, _) = Engine.reduce(s, .command(.consumeOrExpel(.left)))
        (s, _) = Engine.reduce(s, .command(.focus(.up)))
        #expect(s.layout.columns.map(\.windowIds)
                == [[WindowId(1)], [WindowId(2), WindowId(3), WindowId(4)]])
        #expect(s.world.focusedWindow == WindowId(3))

        (s, _) = Engine.reduce(s, .command(.fullscreen(.on)))
        #expect(s.layout.columns.map(\.windowIds)
                == [[WindowId(1)], [WindowId(3)], [WindowId(2), WindowId(4)]])

        (s, _) = Engine.reduce(s, .command(.fullscreen(.off)))
        #expect(s.layout.columns.map(\.windowIds)
                == [[WindowId(1)], [WindowId(2), WindowId(3), WindowId(4)]])
    }

    @Test func fullscreenOnASoloWindowMovesNothingStructural() {
        var s = Self.stackedStrip()
        (s, _) = Engine.reduce(s, .command(.focus(.left)))
        let before = s.layout.columns.map(\.id)

        (s, _) = Engine.reduce(s, .command(.fullscreen(.on)))
        #expect(s.layout.columns.map(\.id) == before)
        #expect(EngineFix.width(s, 0) == 1000)

        (s, _) = Engine.reduce(s, .command(.fullscreen(.off)))
        #expect(s.layout.columns.map(\.id) == before)
        #expect(EngineFix.width(s, 0) == 500)
    }

    @Test func unFullscreenKeepsItsOwnColumnWhenTheStackItLeftHasGone() {
        var s = Self.stackedStrip()
        (s, _) = Engine.reduce(s, .command(.fullscreen(.on)))
        #expect(s.layout.columns.map(\.windowIds)
                == [[WindowId(1)], [WindowId(3)], [WindowId(2)], [WindowId(4)]])

        s = EngineFix.run(s, [.windowDestroyed(WindowId(2))]).0

        (s, _) = Engine.reduce(s, .command(.fullscreen(.off)))
        #expect(s.layout.columns.map(\.windowIds)
                == [[WindowId(1)], [WindowId(3)], [WindowId(4)]])
        #expect(EngineFix.width(s, 1) == 500)
        #expect(!s.layout.columns[1].isFullscreen)
    }

    @Test func theViewportAnchorSurvivesAColumnResizingToItsLeft() {
        var s = Self.stackedStrip()
        (s, _) = Engine.reduce(s, .command(.fullscreen(.on)))

        (s, _) = Engine.reduce(s, .command(.focus(.left)))
        (s, _) = Engine.reduce(s, .command(.grow(.points(100))))
        #expect(EngineFix.width(s, 0) == 600)
        (s, _) = Engine.reduce(s, .command(.focus(.right)))
        #expect(s.world.focusedWindow == WindowId(3))

        (s, _) = Engine.reduce(s, .command(.fullscreen(.off)))
        #expect(s.layout.columns.map(\.windowIds)
                == [[WindowId(1)], [WindowId(2), WindowId(3)], [WindowId(4)]])
        let strip = s.layout.strip(metrics: s.metrics()!)
        #expect(strip.leftEdge(of: 1) - s.viewport.offset.current == 500)
        #expect(s.viewport.offset.current == 100)
    }

    @Test func aRestoredAnchorWithNothingLeftOfItCollapsesFlushInsteadOfPushingRight() {
        var s = Self.stackedStrip()
        // A fourth column, so after the loss it's the clamp's floor that bites, not its ceiling.
        (s, _) = Engine.reduce(s, .command(.focus(.right)))
        s = EngineFix.run(s, [.windowCreated(EngineFix.snapshot(5))]).0
        for command in [Command.focus(.left), .focus(.left), .focus(.left), .focus(.right), .focus(.down)] {
            (s, _) = Engine.reduce(s, .command(command))
        }
        #expect(s.layout.columns.map(\.windowIds)
                == [[WindowId(1)], [WindowId(2), WindowId(3)], [WindowId(4)], [WindowId(5)]])
        #expect(s.world.focusedWindow == WindowId(3))
        #expect(s.viewport.offset.current == 0)

        // Animated, since the snap path re-clamps the resting offset in `placeAtRest` and would hide an
        // unclamped restore.
        (s, _) = Engine.reduce(s, .configChanged(EngineFix.halfWidth))
        (s, _) = Engine.reduce(s, .command(.fullscreen(.on)))
        (s, _) = EngineFix.drive(s)
        s = EngineFix.run(s, [.windowDestroyed(WindowId(1))]).0
        (s, _) = EngineFix.drive(s)

        (s, _) = Engine.reduce(s, .command(.fullscreen(.off)))
        #expect(s.viewport.offset.target == 0)
        (s, _) = EngineFix.drive(s)
        #expect(s.layout.columns.map(\.windowIds)
                == [[WindowId(2), WindowId(3)], [WindowId(4)], [WindowId(5)]])
        #expect(EngineFix.approxScalar(s.viewport.offset.current, 0))
        #expect(EngineFix.approxScalar(s.layout.strip(metrics: s.metrics()!).leftEdge(of: 0)
                                       - s.viewport.offset.current, 0))
    }

    @Test func aWidthVerbClearsTheUndoRecordAndNotJustTheFlag() {
        var s = Self.stackedStrip()
        (s, _) = Engine.reduce(s, .command(.fullscreen(.on)))
        (s, _) = Engine.reduce(s, .command(.shrink(.percent(10))))
        #expect(s.layout.columns[1].fullscreen == nil)
        #expect(EngineFix.width(s, 1) == 900)

        (s, _) = Engine.reduce(s, .command(.fullscreen(.on)))
        (s, _) = Engine.reduce(s, .command(.fullscreen(.off)))
        #expect(s.layout.columns.map(\.windowIds)
                == [[WindowId(1)], [WindowId(3)], [WindowId(2)], [WindowId(4)]])
    }

    @Test func twoWindowsCanBeFullscreenAtOnceAndEachUndoesOnItsOwn() {
        var s = Self.stackedStrip()
        (s, _) = Engine.reduce(s, .command(.fullscreen(.on)))
        for _ in 0..<2 { (s, _) = Engine.reduce(s, .command(.focus(.right))) }
        #expect(s.world.focusedWindow == WindowId(4))
        (s, _) = Engine.reduce(s, .command(.fullscreen(.on)))
        #expect(EngineFix.width(s, 1) == 1000 && EngineFix.width(s, 3) == 1000)

        (s, _) = Engine.reduce(s, .command(.fullscreen(.off)))
        #expect(EngineFix.width(s, 3) == 500)
        #expect(EngineFix.width(s, 1) == 1000)

        for _ in 0..<2 { (s, _) = Engine.reduce(s, .command(.focus(.left))) }
        #expect(s.world.focusedWindow == WindowId(3))
        (s, _) = Engine.reduce(s, .command(.fullscreen(.off)))
        #expect(s.layout.columns.map(\.windowIds)
                == [[WindowId(1)], [WindowId(2), WindowId(3)], [WindowId(4)]])
    }

    @Test func aFullscreenWindowMovedToAnotherWorkspaceCarriesTheWidthButNotTheUndo() {
        var s = Self.stackedStrip()
        (s, _) = Engine.reduce(s, .command(.fullscreen(.on)))
        (s, _) = Engine.reduce(s, .command(.moveToWorkspaceAndFocus(.name(WorkspaceName("2")!))))
        #expect(s.layout.columns.map(\.windowIds) == [[WindowId(3)]])
        #expect(s.layout.columns[0].fullscreen == .plain)
        #expect(EngineFix.width(s, 0) == 1000)

        (s, _) = Engine.reduce(s, .command(.fullscreen(.off)))
        #expect(EngineFix.width(s, 0) == 500)
        #expect(s.workspaces[WorkspaceName("1")!].columns.map(\.windowIds)
                == [[WindowId(1)], [WindowId(2)], [WindowId(4)]])
    }

    @Test func fullscreensExpelAnimatesAsAStructuralEditNotAWidthSpring() {
        var s = Self.stackedStrip()
        (s, _) = Engine.reduce(s, .configChanged(EngineFix.halfWidth))

        let (full, ffx) = Engine.reduce(s, .command(.fullscreen(.on)))
        #expect(full.motion.isTransitioning)
        #expect(full.motion.columnWidth(full.layout.columns[1].id) == nil)
        #expect(full.motion.windowAnimator(WindowId(3)) != nil)
        #expect(EngineFix.capturedIds(in: ffx).contains(WindowId(3)))

        let (done, dfx) = EngineFix.drive(full)
        #expect(dfx.contains(.endTransition(MonitorId(1))))
        #expect(EngineFix.approxScalar(EngineFix.placement(of: WindowId(3), in: dfx)?.width ?? 0, 1000))
        #expect(EngineFix.width(done, 1) == 1000)
        #expect(done.motion.currentColumnWidths.isEmpty)
    }

    @Test func fullscreenLandingMidScrollRidesTheOpenTransitionAndAnchorsOnItsDestination() {
        var s = Self.stackedStrip()
        (s, _) = Engine.reduce(s, .configChanged(EngineFix.halfWidth))

        // `center-column` scrolls without moving focus, so the press lands on w3 mid-scroll.
        (s, _) = Engine.reduce(s, .command(.centerColumn))
        for w in s.transition?.windows ?? [] { (s, _) = Engine.reduce(s, .captureReady(w)) }
        (s, _) = Engine.reduce(s, .coverOnScreen(MonitorId(1)))
        for _ in 0..<3 { (s, _) = Engine.reduce(s, .tick(dt: 1.0 / 120)) }
        let destination = s.viewport.offset.target
        #expect(destination == 250)
        #expect(!EngineFix.approxScalar(s.viewport.offset.current, destination))

        let generation = s.motion.retargetGeneration(of: s.monitors.focused)
        (s, _) = Engine.reduce(s, .command(.fullscreen(.on)))
        #expect(s.motion.retargetGeneration(of: s.monitors.focused) > generation)
        #expect(s.transition != nil)
        #expect(s.layout.columns.map(\.windowIds)
                == [[WindowId(1)], [WindowId(3)], [WindowId(2)], [WindowId(4)]])

        (s, _) = EngineFix.drive(s)
        (s, _) = Engine.reduce(s, .command(.fullscreen(.off)))
        (s, _) = EngineFix.drive(s)
        #expect(s.layout.columns.map(\.windowIds)
                == [[WindowId(1)], [WindowId(2), WindowId(3)], [WindowId(4)]])
        #expect(EngineFix.approxScalar(s.viewport.offset.current, destination))
    }

    @Test func cyclingWidthWrapsBackToTheFirstPreset() {
        var (s, _) = EngineFix.run(EngineFix.booted(), [
            .windowCreated(EngineFix.snapshot(1)),
            .windowCreated(EngineFix.snapshot(2)),
        ])
        for expected in [1, 2, 0] {                                // ⅓ → ½ → ⅔ → ⅓
            (s, _) = Engine.reduce(s, .command(.cycleWidth))
            (s, _) = EngineFix.drive(s)
            #expect(s.layout.columns[1].widthPreset == expected)
        }
        #expect(EngineFix.approxScalar(s.layout.strip(metrics: s.metrics()!).columnWidths[1], 1000.0 / 3.0))
    }

    @Test func aResizeThatChangesNothingIsSilent() {
        var (s, _) = EngineFix.run(EngineFix.booted(config: EngineFix.halfWidth), [
            .windowCreated(EngineFix.snapshot(1)),
            .windowCreated(EngineFix.snapshot(2)),
        ])
        let (c, cfx) = Engine.reduce(s, .command(.cycleWidth))
        #expect(!c.motion.isTransitioning)
        #expect(cfx.isEmpty)

        s = EngineFix.booted()
        let (empty, efx) = Engine.reduce(s, .command(.cycleWidth))
        #expect(!empty.motion.isTransitioning)
        #expect(efx.isEmpty)
    }

    @Test func layerFramesFollowNaturalPositionsWhileRealsPark() {
        var (s, _) = EngineFix.run(EngineFix.booted(config: EngineFix.fullWidth), [
            .windowCreated(EngineFix.snapshot(1)),
            .windowCreated(EngineFix.snapshot(2)),
            .windowCreated(EngineFix.snapshot(3)),
        ])
        (s, _) = Engine.reduce(s, .command(.focus(.left)))
        for w in s.transition?.windows ?? [] { (s, _) = Engine.reduce(s, .captureReady(w)) }
        (s, _) = Engine.reduce(s, .coverOnScreen(MonitorId(1)))
        #expect(s.motion.isCovered(on: s.monitors.focused))

        let realW3 = s.world.windows[WindowId(3)]!.frame
        let (t, tfx) = Engine.reduce(s, .tick(dt: 1.0 / 120))
        let metrics = t.metrics()!
        let natural = t.layout.naturalFrames(scrollOffset: t.viewport.offset.current, metrics: metrics)
        for binding in t.transition?.bindings ?? [] {
            let lf = EngineFix.layerFrame(of: binding.layer, in: tfx)
            #expect(lf != nil)
            #expect(EngineFix.approx(lf!, natural[binding.window]!))
        }
        let w3layer = t.transition!.layerId(for: WindowId(3))!
        #expect(!EngineFix.approx(EngineFix.layerFrame(of: w3layer, in: tfx)!, realW3))
    }

    @Test func holdTimeoutForceClosesTheTransition() {
        var (s, _) = EngineFix.run(EngineFix.booted(config: EngineFix.fullWidth), [
            .windowCreated(EngineFix.snapshot(1)),
            .windowCreated(EngineFix.snapshot(2)),
            .windowCreated(EngineFix.snapshot(3)),
        ])
        (s, _) = Engine.reduce(s, .command(.focus(.left)))
        for w in s.transition?.windows ?? [] { (s, _) = Engine.reduce(s, .captureReady(w)) }
        (s, _) = Engine.reduce(s, .coverOnScreen(MonitorId(1)))
        #expect(s.motion.isCovered(on: s.monitors.focused))
        let (done, fx) = Engine.reduce(s, .holdTimeout(MonitorId(1)))
        #expect(done.motion.isTransitioning == false)
        #expect(fx == [.endTransition(MonitorId(1))])
        #expect(done.viewport.offset.current == done.viewport.offset.target)
        #expect(EngineFix.approxScalar(done.viewport.offset.current, 1000))
    }

    @Test func aHoldTimeoutInTheCaptureHeadStillPlacesTheWindows() {
        var (s, _) = EngineFix.run(EngineFix.booted(config: EngineFix.fullWidth), [
            .windowCreated(EngineFix.snapshot(1)),
            .windowCreated(EngineFix.snapshot(2)),
        ])
        (s, _) = Engine.reduce(s, .command(.focus(.left)))
        #expect(s.motion.phase(of: s.monitors.focused) == .capturing)

        let fx: [Effect]
        (s, fx) = Engine.reduce(s, .holdTimeout(MonitorId(1)))
        #expect(s.motion.phase(of: s.monitors.focused) == .idle)
        #expect(fx.contains(.endTransition(MonitorId(1))))
        #expect(EngineFix.approxScalar(s.viewport.offset.current, 0))
        #expect(EngineFix.placement(of: WindowId(1), in: fx) != nil)
        #expect(EngineFix.placement(of: WindowId(2), in: fx) != nil)
    }

    @Test func aWorkspaceSwitchAbandoningTheCaptureHeadStillPlacesTheWindows() {
        var config = EngineFix.fullWidth
        config.windowRules = [WindowRule(appId: "com.other.app", workspace: WorkspaceName("3")!)]
        var (s, _) = EngineFix.run(EngineFix.booted(config: config), [
            .windowCreated(EngineFix.snapshot(1)),
            .windowCreated(EngineFix.snapshot(2)),
        ])
        (s, _) = Engine.reduce(s, .command(.focus(.left)))
        #expect(s.motion.phase(of: s.monitors.focused) == .capturing)

        // A rule sends the newcomer to 3 and the user with it: a switch with nothing to animate from.
        let fx: [Effect]
        (s, fx) = Engine.reduce(s, .windowCreated(EngineFix.snapshot(3, bundle: "com.other.app")))
        #expect(s.motion.phase(of: s.monitors.focused) == .idle)
        #expect(fx.contains(.endTransition(MonitorId(1))))
        #expect(s.monitors.shown == WorkspaceName("3")!)
        // The effects are a diff, and w1 was already parked.
        #expect(s.world.placedOnScreen == [WindowId(3)])
        #expect(EngineFix.placement(of: WindowId(2), in: fx) != nil)
        #expect(EngineFix.placement(of: WindowId(3), in: fx) != nil)
    }

    @Test func axFailedDoesNotWedgeTheTransition() {
        var (s, _) = EngineFix.run(EngineFix.booted(config: EngineFix.fullWidth), [
            .windowCreated(EngineFix.snapshot(1)),
            .windowCreated(EngineFix.snapshot(2)),
            .windowCreated(EngineFix.snapshot(3)),
        ])
        (s, _) = Engine.reduce(s, .command(.focus(.left)))
        for w in s.transition?.windows ?? [] { (s, _) = Engine.reduce(s, .captureReady(w)) }
        (s, _) = Engine.reduce(s, .coverOnScreen(MonitorId(1)))
        let awaiting = Array(s.transition?.awaitingLanding ?? [])
        #expect(awaiting.count == 2)
        (s, _) = Engine.reduce(s, .axFailed(awaiting[0]))
        (s, _) = Engine.reduce(s, .axLanded(awaiting[1]))
        let (done, _) = EngineFix.drive(s)
        #expect(done.motion.isTransitioning == false)
    }

    @Test func midTransitionStateRoundTripsThroughCodable() throws {
        var (s, _) = EngineFix.run(EngineFix.booted(config: EngineFix.fullWidth), [
            .windowCreated(EngineFix.snapshot(1)),
            .windowCreated(EngineFix.snapshot(2)),
            .windowCreated(EngineFix.snapshot(3)),
        ])
        (s, _) = Engine.reduce(s, .command(.focus(.left)))
        for w in s.transition?.windows ?? [] { (s, _) = Engine.reduce(s, .captureReady(w)) }
        (s, _) = Engine.reduce(s, .coverOnScreen(MonitorId(1)))
        (s, _) = Engine.reduce(s, .tick(dt: 1.0 / 120))
        #expect(s.motion.isTransitioning)
        let data = try JSONEncoder().encode(s)
        let back = try JSONDecoder().decode(State.self, from: data)
        #expect(back == s)
    }

}
