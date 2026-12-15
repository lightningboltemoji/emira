import Foundation
import Testing
import EmiraMotion
@testable import EmiraCore

@Suite struct EngineResizeTests {

    /// 500 + 450 in a 1000-wide viewport, the left one focused: 50 pt of slack at the right edge.
    static func detentPair(detent: Bool = true) -> State {
        let config = Config(widthPresets: PresetCycle([.proportion(0.5)]), resizeDetent: detent,
                            transitionMode: .off)
        var s = EngineFix.world(2, config: config)
        s.layout.setWidthOverride(.proportion(0.45), ofColumn: s.layout.columns[1].id)
        (s, _) = Engine.reduce(s, .focusChanged(WindowId(1), origin: .system))
        return EngineFix.settle(s)
    }

    static func showsWhole(_ s: State, _ i: Int) -> Bool {
        s.layout.strip(metrics: s.metrics()!)
            .isFullyVisible(i, viewportWidth: 1000, offset: s.viewport.offset.target)
    }

    @Test func cycleWidthOpensATransitionEvenThoughTheViewportNeverMoves() {
        var (s, _) = EngineFix.run(EngineFix.booted(), [
            .windowCreated(EngineFix.snapshot(1)),
            .windowCreated(EngineFix.snapshot(2)),
        ])
        let column = s.layout.columns[1].id
        #expect(EngineFix.approxScalar(s.layout.strip(metrics: s.metrics()!).columnWidths[1], 1000.0 / 3.0))

        let (c, cfx) = Engine.reduce(s, .command(.cycleWidth))
        s = c
        #expect(s.motion.isTransitioning)
        #expect(s.viewport.offset.target == 0)
        #expect(s.viewport.offset.current == 0)
        #expect(s.layout.columns[1].widthPreset == 1)
        #expect(Set(EngineFix.capturedIds(in: cfx)) == Set([WindowId(1), WindowId(2)]))
        #expect(EngineFix.approxScalar(s.motion.columnWidth(column)?.current ?? 0, 1000.0 / 3.0))
        #expect(s.motion.columnWidth(column)?.target == 500)
        #expect(!s.motion.isSettled)

        var fx: [Effect] = []
        for w in s.transition?.windows ?? [] {
            let (n, f) = Engine.reduce(s, .captureReady(w)); s = n; fx += f
        }
        let teleports: [Effect]
        (s, teleports) = Engine.reduce(s, .coverOnScreen(MonitorId(1)))
        fx += teleports
        #expect(s.motion.isCovered(on: s.monitors.focused))
        #expect(EngineFix.placement(of: WindowId(2), in: fx)?.width == 500)
        #expect(EngineFix.placement(of: WindowId(1), in: fx) == nil)
        #expect(s.transition?.awaitingLanding == Set([WindowId(2)]))

        let layer = try! #require(s.transition?.layerId(for: WindowId(2)))
        var mid: [Effect] = []
        for _ in 0..<5 { let (n, f) = Engine.reduce(s, .tick(dt: 1.0 / 120)); s = n; mid += f }
        let growing = try! #require(EngineFix.layerFrame(of: layer, in: mid))
        #expect(growing.width > 1000.0 / 3.0 + 1)
        #expect(growing.width < 500)
        #expect(growing.minX == 1000.0 / 3.0)

        let (done, dfx) = EngineFix.drive(s)
        #expect(done.motion.isTransitioning == false)
        #expect(dfx.contains(.endTransition(MonitorId(1))))
        #expect(done.motion.currentColumnWidths.isEmpty)
        #expect(done.layout.strip(metrics: done.metrics()!).columnWidths[1] == 500)
    }

    @Test func columnsRightOfAResizeSlideInLockstepWithIt() {
        var (s, _) = EngineFix.run(EngineFix.booted(), [
            .windowCreated(EngineFix.snapshot(1)),
            .windowCreated(EngineFix.snapshot(2)),
            .windowCreated(EngineFix.snapshot(3)),
        ])
        (s, _) = Engine.reduce(s, .focusChanged(WindowId(2), origin: .system))
        #expect(s.motion.isTransitioning == false)

        (s, _) = Engine.reduce(s, .command(.cycleWidth))
        for w in s.transition?.windows ?? [] { (s, _) = Engine.reduce(s, .captureReady(w)) }
        (s, _) = Engine.reduce(s, .coverOnScreen(MonitorId(1)))
        let l2 = try! #require(s.transition?.layerId(for: WindowId(2)))
        let l3 = try! #require(s.transition?.layerId(for: WindowId(3)))

        var fx: [Effect] = []
        for _ in 0..<5 { let (n, f) = Engine.reduce(s, .tick(dt: 1.0 / 120)); s = n; fx += f }
        let grown = try! #require(EngineFix.layerFrame(of: l2, in: fx))
        let pushed = try! #require(EngineFix.layerFrame(of: l3, in: fx))
        #expect(grown.width > 1000.0 / 3.0 + 1)
        #expect(grown.width < 500)
        #expect(EngineFix.approxScalar(pushed.minX, grown.maxX))
        #expect(pushed.minX > 1000.0 * 2 / 3 + 1)
        #expect(pushed.width == 1000.0 / 3.0)
    }

    /// Cycling col1 to full pushes two columns off screen, so one lands past the sweep's shoulder and
    /// only the old geometry scopes it.
    @Test func aResizeScopesTheColumnItPushesOffTheScreen() {
        let config = Config(widthPresets: PresetCycle([.proportion(0.25), .proportion(1.0)]))
        var (s, _) = EngineFix.run(EngineFix.booted(config: config), [
            .windowCreated(EngineFix.snapshot(1)),
            .windowCreated(EngineFix.snapshot(2)),
            .windowCreated(EngineFix.snapshot(3)),
            .windowCreated(EngineFix.snapshot(4)),
        ])
        (s, _) = Engine.reduce(s, .focusChanged(WindowId(2), origin: .system))
        #expect(EngineFix.approxScalar(s.viewport.offset.current, 0))
        #expect(s.layout.visibleWindowIds(scrollOffset: 0, metrics: s.metrics()!)
                == [WindowId(1), WindowId(2), WindowId(3), WindowId(4)])

        let (c, cfx) = Engine.reduce(s, .command(.cycleWidth))
        s = c
        #expect(s.layout.sweptWindowIds(from: 0, to: s.viewport.offset.target,
                                        metrics: s.metrics()!)
                == [WindowId(1), WindowId(2), WindowId(3)])
        #expect(s.transition?.windows
                == [WindowId(1), WindowId(2), WindowId(3), WindowId(4)])
        #expect(EngineFix.capturedIds(in: cfx)
                == [WindowId(1), WindowId(2), WindowId(3), WindowId(4)])

        let (done, _) = EngineFix.drive(s)
        #expect(done.motion.isTransitioning == false)
        #expect(done.layout.strip(metrics: done.metrics()!).columnWidths == [250, 1000, 250, 250])
    }

    @Test func aResizeMidScrollRidesTheOpenSession() {
        // A second preset, so there's something to cycle to.
        let config = Config(widthPresets: PresetCycle([.proportion(1.0), .proportion(0.5)]))
        var (s, _) = EngineFix.run(EngineFix.booted(config: config), [
            .windowCreated(EngineFix.snapshot(1)),
            .windowCreated(EngineFix.snapshot(2)),
            .windowCreated(EngineFix.snapshot(3)),
        ])
        (s, _) = Engine.reduce(s, .command(.focus(.left)))
        for w in s.transition?.windows ?? [] { (s, _) = Engine.reduce(s, .captureReady(w)) }
        (s, _) = Engine.reduce(s, .coverOnScreen(MonitorId(1)))
        for _ in 0..<6 { (s, _) = Engine.reduce(s, .tick(dt: 1.0 / 120)) }
        let scrolling = s.viewport.offset.velocity
        #expect(scrolling != 0)
        #expect(s.motion.currentColumnWidths.isEmpty)

        let (r, _) = Engine.reduce(s, .command(.cycleWidth))
        #expect(r.motion.isTransitioning)
        #expect(r.motion.isCovered(on: r.monitors.focused))
        #expect(r.viewport.offset.velocity == scrolling)
        #expect(r.motion.currentColumnWidths.count == 1)

        let (done, _) = EngineFix.drive(r)
        #expect(done.motion.isTransitioning == false)
        #expect(done.motion.currentColumnWidths.isEmpty)
    }

    @Test func withTransitionOffAResizeHappensAtOnce() {
        var config = Config()
        config.transitionMode = .off
        var (s, _) = EngineFix.run(EngineFix.booted(config: config), [
            .windowCreated(EngineFix.snapshot(1)),
            .windowCreated(EngineFix.snapshot(2)),
        ])
        let (c, cfx) = Engine.reduce(s, .command(.cycleWidth))
        s = c
        #expect(!s.motion.isTransitioning)
        #expect(s.motion.currentColumnWidths.isEmpty)
        #expect(!EngineFix.hasEffect(cfx) { if case .capture = $0 { return true }; return false })
        #expect(EngineFix.placement(of: WindowId(2), in: cfx)?.width == 500)
    }

    @Test func growAnimatesTheColumnWidthExactlyAsACycleDoes() {
        var (s, _) = EngineFix.run(EngineFix.booted(config: EngineFix.laddered()),
                                   [.windowCreated(EngineFix.snapshot(1))])
        let column = s.layout.columns[0].id

        let (g, gfx) = Engine.reduce(s, .command(.grow(.points(100))))
        s = g
        #expect(s.motion.isTransitioning)
        #expect(s.viewport.offset.target == 0)
        #expect(EngineFix.approxScalar(s.motion.columnWidth(column)?.current ?? 0, EngineFix.third))
        #expect(EngineFix.approxScalar(s.motion.columnWidth(column)?.target ?? 0, EngineFix.third + 100))
        #expect(EngineFix.capturedIds(in: gfx) == [WindowId(1)])

        let (done, dfx) = EngineFix.drive(s)
        #expect(dfx.contains(.endTransition(MonitorId(1))))
        #expect(EngineFix.approxScalar(EngineFix.placement(of: WindowId(1), in: dfx)?.width ?? 0,
                                       EngineFix.third + 100))
        #expect(EngineFix.approxScalar(EngineFix.width(done), EngineFix.third + 100))
        #expect(done.motion.currentColumnWidths.isEmpty)
    }

    @Test func aPercentageIsOfTheWorkingAreaSoTheStepsAreUniformAndTheVerbsInvert() {
        var s = EngineFix.oneThirdSnap()                             // 1000-wide working area ⇒ 10% = 100 pt
        let start = EngineFix.width(s)

        for step in 1...3 {
            (s, _) = Engine.reduce(s, .command(.grow(.percent(10))))
            #expect(EngineFix.approxScalar(EngineFix.width(s), start + 100 * Double(step)),
                    "step \(step): \(EngineFix.width(s))")
        }
        for step in stride(from: 2, through: 0, by: -1) {
            (s, _) = Engine.reduce(s, .command(.shrink(.percent(10))))
            #expect(EngineFix.approxScalar(EngineFix.width(s), start + 100 * Double(step)))
        }
        #expect(EngineFix.approxScalar(EngineFix.width(s), start))
    }

    @Test func theStoredIntentKeepsTheUnitItWasAskedIn() throws {
        var s = EngineFix.oneThirdSnap()
        (s, _) = Engine.reduce(s, .command(.grow(.percent(10))))
        guard case .proportion(let share) = try #require(s.layout.columns[0].widthOverride) else {
            Issue.record("a percentage stored something other than a proportion"); return
        }
        #expect(EngineFix.approxScalar(share, EngineFix.third / 1000 + 0.1, tol: 1e-9))

        (s, _) = Engine.reduce(s, .command(.grow(.points(100))))
        guard case .fixed(let points) = try #require(s.layout.columns[0].widthOverride) else {
            Issue.record("points stored something other than a fixed width"); return
        }
        #expect(EngineFix.approxScalar(points, EngineFix.third + 200))
    }

    @Test func growIsBoundedByTheWorkingWidth() {
        var s = EngineFix.oneThirdSnap()
        (s, _) = Engine.reduce(s, .command(.grow(.percent(500))))
        #expect(EngineFix.width(s) == 1000)

        let (again, fx) = Engine.reduce(s, .command(.grow(.points(100))))
        #expect(EngineFix.width(again) == 1000)
        #expect(fx.isEmpty)
        #expect(!again.motion.isTransitioning)
    }

    @Test func shrinkIsBoundedByAMinimumWidth() {
        var s = EngineFix.oneThirdSnap()
        (s, _) = Engine.reduce(s, .command(.shrink(.points(1000))))
        #expect(EngineFix.width(s) == Engine.minimumColumnWidth)

        let (again, fx) = Engine.reduce(s, .command(.shrink(.percent(1))))
        #expect(EngineFix.width(again) == Engine.minimumColumnWidth)
        #expect(fx.isEmpty)
        let (grown, _) = Engine.reduce(again, .command(.grow(.points(50))))
        #expect(EngineFix.width(grown) == Engine.minimumColumnWidth + 50)
    }

    /// A clamp to the working width would answer this `grow` with a 500 pt shrink.
    @Test func aClampNeverMovesAColumnTheWayItWasNotAsked() {
        let config = EngineFix.laddered(Config(widthPresets: PresetCycle([.proportion(1.5)]),
                                               transitionMode: .off))
        var s = EngineFix.run(EngineFix.booted(config: config), [.windowCreated(EngineFix.snapshot(1))]).0
        #expect(EngineFix.width(s) == 1500)

        let (grown, fx) = Engine.reduce(s, .command(.grow(.points(100))))
        #expect(EngineFix.width(grown) == 1500)
        #expect(fx.isEmpty)
        (s, _) = Engine.reduce(s, .command(.shrink(.points(100))))
        #expect(EngineFix.width(s) == 1400)
    }

    @Test func growCatchesAtFlushAndTheNextPressPushesPast() {
        var s = Self.detentPair()
        #expect(Self.showsWhole(s, 1))

        (s, _) = Engine.reduce(s, .command(.grow(.percent(10))))
        #expect(EngineFix.approxScalar(EngineFix.width(s, 0), 550))
        #expect(Self.showsWhole(s, 1))

        (s, _) = Engine.reduce(s, .command(.grow(.percent(10))))
        #expect(EngineFix.approxScalar(EngineFix.width(s, 0), 650))
        #expect(!Self.showsWhole(s, 1))
    }

    /// 300 + 300 + 600, focused on the last, rests at offset 200: 100 of the 200 asked for fits before
    /// col1 is cut off the left edge.
    @Test func growingTheTrailingColumnCatchesOnTheColumnBehindIt() {
        let config = Config(widthPresets: PresetCycle([.proportion(0.3)]), resizeDetent: true,
                            transitionMode: .off)
        var s = EngineFix.world(3, config: config)
        s.layout.setWidthOverride(.proportion(0.6), ofColumn: s.layout.columns[2].id)
        (s, _) = Engine.reduce(s, .focusChanged(WindowId(3), origin: .system))
        s = EngineFix.settle(s)
        #expect(Self.showsWhole(s, 1))

        (s, _) = Engine.reduce(s, .command(.grow(.percent(20))))
        #expect(EngineFix.approxScalar(EngineFix.width(s, 2), 700))
        #expect(Self.showsWhole(s, 1))

        (s, _) = Engine.reduce(s, .command(.grow(.percent(20))))
        #expect(EngineFix.approxScalar(EngineFix.width(s, 2), 900))
        #expect(!Self.showsWhole(s, 1))
    }

    @Test func shrinkCatchesWhereTheCutColumnComesBackWhole() {
        var s = Self.detentPair()
        (s, _) = Engine.reduce(s, .command(.grow(.percent(10))))
        (s, _) = Engine.reduce(s, .command(.grow(.percent(10))))
        #expect(EngineFix.approxScalar(EngineFix.width(s, 0), 650))

        (s, _) = Engine.reduce(s, .command(.shrink(.percent(20))))
        #expect(EngineFix.approxScalar(EngineFix.width(s, 0), 550))
        #expect(Self.showsWhole(s, 1))

        (s, _) = Engine.reduce(s, .command(.shrink(.percent(20))))
        #expect(EngineFix.approxScalar(EngineFix.width(s, 0), 350))
    }

    @Test func withoutTheDetentAGrowSpendsTheWholeDelta() {
        var s = Self.detentPair(detent: false)
        (s, _) = Engine.reduce(s, .command(.grow(.percent(10))))
        #expect(EngineFix.approxScalar(EngineFix.width(s, 0), 600))
        #expect(!Self.showsWhole(s, 1))
    }

    @Test func theWidthLadderIgnoresTheDetent() {
        let config = Config(widthPresets: PresetCycle([.proportion(0.5), .proportion(0.9)]),
                            resizeDetent: true, transitionMode: .off)
        var s = EngineFix.world(2, config: config)
        s.layout.setWidthOverride(.proportion(0.45), ofColumn: s.layout.columns[1].id)
        (s, _) = Engine.reduce(s, .focusChanged(WindowId(1), origin: .system))

        (s, _) = Engine.reduce(EngineFix.settle(s), .command(.cycleWidth))
        #expect(EngineFix.approxScalar(EngineFix.width(s, 0), 900))
    }

    /// Centred, both edges close in at half speed: 320 + 320 + 200 with a 10 pt gap leaves 140 at the
    /// right but only 10 at the left.
    @Test func aCentredResizeCatchesOnTheEdgeTheUncentredOneNeverReaches() {
        func trio(centered: Bool) -> State {
            let config = Config(widthPresets: PresetCycle([.fixed(320)]), columnGap: 10,
                                centerFocusedColumn: centered, resizeDetent: true,
                                transitionMode: .off)
            var s = EngineFix.world(3, config: config)
            s.layout.setWidthOverride(.fixed(200), ofColumn: s.layout.columns[2].id)
            (s, _) = Engine.reduce(s, .focusChanged(WindowId(2), origin: .system))
            return EngineFix.settle(s)
        }

        var (centred, plain) = (trio(centered: true), trio(centered: false))
        (centred, _) = Engine.reduce(centred, .command(.grow(.percent(10))))
        (plain, _) = Engine.reduce(plain, .command(.grow(.percent(10))))

        #expect(EngineFix.approxScalar(EngineFix.width(centred, 1), 340))    // caught by the left edge, at 2 × 10
        #expect(EngineFix.approxScalar(EngineFix.width(plain, 1), 420))
    }

    /// AX has no attribute for a minimum size, so the app's answer is all there is.
    @Test func aRefusedShrinkSettlesAtTheAppsFloorAndGrowStillMovesAtOnce() {
        var s = EngineFix.oneThirdSnap()
        func refuseBelow300(_ s: inout State, _ fx: [Effect]) {
            guard let asked = EngineFix.placement(of: WindowId(1), in: fx), asked.width < 300 else { return }
            var landed = asked
            landed.size = Size(width: 300, height: asked.height)
            (s, _) = Engine.reduce(s, .placementCorrected(WindowId(1), requested: asked, actual: landed))
        }

        for press in 1...3 {
            let (next, fx) = Engine.reduce(s, .command(.shrink(.points(100))))
            s = next
            #expect(EngineFix.placement(of: WindowId(1), in: fx) != nil, "press \(press) asked nothing")
            refuseBelow300(&s, fx)
            #expect(EngineFix.width(s) == 300, "press \(press)")
        }

        (s, _) = Engine.reduce(s, .command(.grow(.points(100))))
        #expect(EngineFix.width(s) == 400)
    }

    /// Change tabs and an app may accept a width it just refused, and nothing reports it, so every
    /// press asks again.
    @Test func aWindowWhoseLimitLiftsGrowsOnTheNextPress() {
        var s = EngineFix.oneThirdSnap()
        var limit = 500.0
        func answer(_ s: inout State, _ fx: [Effect]) {
            guard let asked = EngineFix.placement(of: WindowId(1), in: fx), asked.width > limit else { return }
            var landed = asked
            landed.size = Size(width: limit, height: asked.height)
            (s, _) = Engine.reduce(s, .placementCorrected(WindowId(1), requested: asked, actual: landed))
        }

        var (next, fx) = Engine.reduce(s, .command(.grow(.points(300))))
        s = next
        answer(&s, fx)
        #expect(EngineFix.width(s) == 500)

        (next, fx) = Engine.reduce(s, .command(.grow(.points(300))))
        s = next
        #expect(EngineFix.placement(of: WindowId(1), in: fx)?.width == 800)
        answer(&s, fx)
        #expect(EngineFix.width(s) == 500)

        limit = 5000                                              // the user switches tabs
        (next, fx) = Engine.reduce(s, .command(.grow(.points(300))))
        s = next
        answer(&s, fx)
        #expect(EngineFix.width(s) == 800)
    }

    @Test func cycleWidthClearsAGrowAndResumesTheLadder() {
        let config = EngineFix.laddered(Config(transitionMode: .off))   // ⅓ / ½ / ⅔
        var s = EngineFix.run(EngineFix.booted(config: config), [.windowCreated(EngineFix.snapshot(1))]).0

        (s, _) = Engine.reduce(s, .command(.grow(.points(200))))
        #expect(s.layout.columns[0].widthOverride != nil)
        #expect(EngineFix.approxScalar(EngineFix.width(s), EngineFix.third + 200))

        (s, _) = Engine.reduce(s, .command(.cycleWidth))
        #expect(s.layout.columns[0].widthOverride == nil)
        #expect(s.layout.columns[0].widthPreset == 1)
        #expect(EngineFix.width(s) == 500)
    }

    @Test func anExpelledWindowCarriesItsGrownWidthIntoItsNewColumn() {
        let config = EngineFix.laddered(Config(transitionMode: .off))
        var s = EngineFix.run(EngineFix.booted(config: config), [.windowCreated(EngineFix.snapshot(1))]).0
        (s, _) = Engine.reduce(s, .command(.grow(.points(200))))
        (s, _) = Engine.reduce(s, .windowCreated(EngineFix.snapshot(2)))
        (s, _) = Engine.reduce(s, .command(.consumeOrExpel(.left)))
        #expect(s.layout.columns.count == 1)

        (s, _) = Engine.reduce(s, .command(.consumeOrExpel(.right)))
        #expect(s.layout.columns.count == 2)
        #expect(s.layout.columns.allSatisfy { $0.widthOverride == .fixed(EngineFix.third + 200) })
    }

    @Test func growAndShrinkWithNothingFocusedAreSilent() {
        for command in [Command.grow(.points(100)), .shrink(.percent(10))] {
            let (s, fx) = Engine.reduce(EngineFix.booted(), .command(command))
            #expect(fx.isEmpty)
            #expect(s.layout.isEmpty)
        }
    }

    @Test func aRefusedResizeNeverLeavesTheViewportPastTheStripsEnd() {
        let config = Config(widthPresets: PresetCycle([.proportion(1.0 / 3.0)]), columnGap: 8)
        var (s, _) = EngineFix.run(EngineFix.booted(config: config), [
            .windowCreated(EngineFix.snapshot(1)), .windowCreated(EngineFix.snapshot(2)),
            .windowCreated(EngineFix.snapshot(3)),
        ])
        (s, _) = EngineFix.drive(s)

        func refuse(_ fx: [Effect]) {
            guard let asked = EngineFix.placement(of: WindowId(3), in: fx),
                  abs(asked.width - EngineFix.third) > 0.5 else { return }
            var landed = asked
            landed.size = Size(width: EngineFix.third, height: asked.height)
            (s, _) = Engine.reduce(s, .placementCorrected(WindowId(3), requested: asked, actual: landed))
        }

        for command: Command in [.grow(.points(300)), .focus(.left), .focus(.right),
                                 .grow(.points(300)), .shrink(.points(100)),
                                 .grow(.points(300)), .grow(.points(300))] {
            var (next, fx) = Engine.reduce(s, .command(command))
            s = next
            for w in s.transition?.windows ?? [] {
                (next, _) = Engine.reduce(s, .captureReady(w))
                s = next
            }
            (next, fx) = Engine.reduce(s, .coverOnScreen(MonitorId(1)))
            s = next
            refuse(fx)
            (s, _) = EngineFix.drive(s)

            let metrics = s.metrics()!
            let offset = s.viewport.offset.current
            let end = s.layout.clampScrollOffset(offset, metrics: metrics)
            #expect(EngineFix.approxScalar(offset, end),
                    "after \(command): viewport at \(offset), strip ends at \(end)")
            #expect(EngineFix.approxScalar(EngineFix.width(s, 2), EngineFix.third), "after \(command)")
        }
    }

}
