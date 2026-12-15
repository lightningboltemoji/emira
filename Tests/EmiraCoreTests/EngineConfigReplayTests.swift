import Foundation
import Testing
import EmiraMotion
@testable import EmiraCore

@Suite struct EngineConfigReplayTests {

    @Test func aConfigReloadRelaysOutInPlace() {
        // Fixed widths, since a proportional width moves with the gap too.
        let narrow = Config(widthPresets: PresetCycle([.fixed(250)]))
        let (s, _) = EngineFix.run(EngineFix.booted(config: narrow), [
            .windowCreated(EngineFix.snapshot(1)),
            .windowCreated(EngineFix.snapshot(2)),
        ])
        var gapped = narrow
        gapped.columnGap = 40
        let (next, fx) = Engine.reduce(s, .configChanged(gapped))
        #expect(next.config.columnGap == 40)
        #expect(EngineFix.approx(EngineFix.placement(of: WindowId(2), in: fx) ?? .zero,
                                 Rect(x: 290, y: 0, width: 250, height: 800)))
        #expect(EngineFix.placement(of: WindowId(1), in: fx) == nil)
        #expect(EngineFix.approx(next.world.windows[WindowId(1)]?.frame ?? .zero,
                                 Rect(x: 0, y: 0, width: 250, height: 800)))
    }

    @Test func raisingTheColumnGapReResolvesProportionalWidths() {
        let quarters = Config(widthPresets: PresetCycle([.proportion(0.25)]))
        let (s, _) = EngineFix.run(EngineFix.booted(config: quarters), [
            .windowCreated(EngineFix.snapshot(1)),
            .windowCreated(EngineFix.snapshot(2)),
        ])
        #expect(EngineFix.approxScalar(EngineFix.width(s, 0), 250))

        var gapped = quarters
        gapped.columnGap = 40
        let (next, fx) = Engine.reduce(s, .configChanged(gapped))
        // (1000 + 40)·¼ − 40
        #expect(EngineFix.approxScalar(EngineFix.width(next, 0), 220))
        #expect(EngineFix.approx(EngineFix.placement(of: WindowId(1), in: fx) ?? .zero,
                                 Rect(x: 0, y: 0, width: 220, height: 800)))
        #expect(EngineFix.approx(EngineFix.placement(of: WindowId(2), in: fx) ?? .zero,
                                 Rect(x: 260, y: 0, width: 220, height: 800)))
    }

    /// The spring is copied into the animator when it's made, so storing the new config isn't enough.
    @Test func aConfigReloadRetunesTheLiveScrollSpring() {
        let s = EngineFix.booted()
        var slower = Config()
        slower.scrollSpring = SpringParams(stiffness: 100, dampingRatio: 1.0)
        let (next, _) = Engine.reduce(s, .configChanged(slower))
        #expect(next.viewport.offset.params.stiffness == 100)
    }

    @Test func aConfigReloadMidTransitionRedirectsRatherThanSnapping() {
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
        let mid = s.viewport.offset.current

        var gapped = EngineFix.fullWidth
        gapped.columnGap = 12
        let (after, _) = Engine.reduce(s, .configChanged(gapped))
        #expect(after.motion.isTransitioning)
        #expect(after.viewport.offset.current == mid)
    }

    @Test func aResizeUsesTheResizeSpring() {
        var config = EngineFix.laddered(Config(widthPresets: PresetCycle([.proportion(0.5),
                                                                          .proportion(1.0)])))
        config.resizeSpring = SpringParams(stiffness: 123, dampingRatio: 1.0)
        var (s, _) = EngineFix.run(EngineFix.booted(config: config), [.windowCreated(EngineFix.snapshot(1))])
        (s, _) = Engine.reduce(s, .command(.cycleWidth))
        let column = s.layout.columns.first!.id
        #expect(s.motion.columnWidth(column)?.params.stiffness == 123)
    }

    @Test func stateRoundTripsThroughCodable() throws {
        let (s, _) = EngineFix.run(EngineFix.booted(config: EngineFix.halfWidth), [
            .windowCreated(EngineFix.snapshot(1)),
            .windowCreated(EngineFix.snapshot(2)),
            .windowCreated(EngineFix.snapshot(3)),
        ])
        let data = try JSONEncoder().encode(s)
        let back = try JSONDecoder().decode(State.self, from: data)
        #expect(back == s)
    }

    @Test func replayingAnEventLogReproducesStateExactly() {
        let events: [Event] = [
            .screensChanged([MonitorInfo(id: MonitorId(1), frame: EngineFix.displayFrame)]),
            .windowCreated(EngineFix.snapshot(1)),
            .windowCreated(EngineFix.snapshot(2)),
            .command(.focus(.left)),
            .windowCreated(EngineFix.snapshot(3)),
            // Structural edits mint `ColumnId`s, so replay only reproduces if the allocator watermark
            // is state rather than a fresh count.
            .command(.consumeOrExpel(.left)),
            .command(.moveWindow(.right)),
            .windowDestroyed(WindowId(2)),
            .command(.centerColumn),
        ]
        let (a, fxA) = EngineFix.run(State(), events)
        let (b, fxB) = EngineFix.run(State(), events)
        #expect(a == b)
        #expect(fxA == fxB)
    }

}
