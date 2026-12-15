import Foundation
import Testing
import EmiraMotion
@testable import EmiraCore

@Suite struct EngineArrivalTests {

    /// The strip halfway through the reveal a click on w2 started, under a cover.
    static func midScroll() -> State {
        var (s, _) = EngineFix.run(EngineFix.booted(config: EngineFix.fullWidth), [
            .windowCreated(EngineFix.snapshot(1)),
            .windowCreated(EngineFix.snapshot(2)),
        ])
        var fx: [Effect]
        (s, fx) = Engine.reduce(s, .command(.focus(.left)))
        s = EngineFix.settle(s, fx)

        (s, fx) = Engine.reduce(s, .focusChanged(WindowId(2), origin: .system))
        for effect in fx {
            if case .capture(_, let w, _) = effect { (s, _) = Engine.reduce(s, .captureReady(w)) }
        }
        (s, _) = Engine.reduce(s, .coverOnScreen(MonitorId(1)))
        for _ in 0..<8 { (s, _) = Engine.reduce(s, .tick(dt: 1.0 / 120)) }
        return s
    }

    @Test func newStandardWindowIsFocusedAndPlaced() {
        let snap = EngineFix.laddered(Config(transitionMode: .off))
        let (s, fx) = Engine.reduce(EngineFix.booted(config: snap), .windowCreated(EngineFix.snapshot(1)))
        #expect(s.world.focusedWindow == WindowId(1))
        #expect(s.layout.columns.count == 1)
        #expect(fx.contains(.focus(WindowId(1))))
        let placed = EngineFix.placement(of: WindowId(1), in: fx)
        #expect(placed != nil)
        #expect(placed == Rect(x: 0, y: 0, width: 1000.0 / 3.0, height: 800).rounded())
    }

    @Test func nonTilingWindowIsRecordedButNotPlacedOrFocused() {
        let (s, fx) = Engine.reduce(EngineFix.booted(), .windowCreated(EngineFix.snapshot(1, role: .dialog)))
        #expect(s.world.windows[WindowId(1)] != nil)
        #expect(s.world.focusedWindow == nil)
        #expect(s.layout.columns.isEmpty)
        #expect(fx.isEmpty)
    }

    @Test func twoWindowsFormTwoColumns() {
        let (s, _) = EngineFix.run(EngineFix.booted(), [
            .windowCreated(EngineFix.snapshot(1)),
            .windowCreated(EngineFix.snapshot(2)),
        ])
        #expect(s.layout.columns.count == 2)
        #expect(s.layout.columns.map(\.windowIds) == [[WindowId(1)], [WindowId(2)]])
        #expect(s.world.focusedWindow == WindowId(2))
    }

    @Test func placementIsIdempotentWhenNothingChanged() {
        let (s, _) = EngineFix.run(EngineFix.booted(), [.windowCreated(EngineFix.snapshot(1))])
        let (_, fx) = Engine.reduce(s, .dragEnded)
        #expect(fx.isEmpty)
    }

    @Test func dragEndedReassertsLayout() {
        var (s, _) = EngineFix.run(EngineFix.booted(config: EngineFix.laddered()),
                                   [.windowCreated(EngineFix.snapshot(1))])
        (s, _) = Engine.reduce(s, .windowFrameChanged(WindowId(1), Rect(x: 700, y: 500, width: 200, height: 200)))
        let (_, fx) = Engine.reduce(s, .dragEnded)
        let placed = EngineFix.placement(of: WindowId(1), in: fx)
        #expect(placed != nil)
        #expect(placed == Rect(x: 0, y: 0, width: 1000.0 / 3.0, height: 800).rounded())
    }

    /// Every click is a mouse-up, so `dragEnded` routinely lands inside the reveal its own click
    /// started.
    @Test func aMouseUpMidTransitionDoesNotDragTheRealsToTheSpringsOffset() {
        var s = Self.midScroll()
        let mid = s.viewport.offset.current
        #expect(mid > 0 && mid < 1000, "the spring is between the two columns")

        let fx: [Effect]
        (s, fx) = Engine.reduce(s, .dragEnded)
        #expect(fx.isEmpty, "the reals are already where the cover is taking them")
        #expect(s.viewport.offset.current == mid, "and the animation is untouched")
    }

    @Test func aDragEndingMidTransitionSnapsBackToTheDestinationFrame() {
        var s = Self.midScroll()
        (s, _) = Engine.reduce(s, .windowFrameChanged(WindowId(2), Rect(x: 640, y: 480, width: 300, height: 300)))

        let fx: [Effect]
        (s, fx) = Engine.reduce(s, .dragEnded)
        let placed = EngineFix.placement(of: WindowId(2), in: fx)
        #expect(placed != nil)
        #expect(EngineFix.approx(placed!, Rect(x: 0, y: 0, width: 1000, height: 800)),
                "w2's frame at the destination offset, not at the spring's")
    }

    @Test func aMouseUpInTheCaptureHeadDefersToTheRaisesTeleport() {
        var (s, _) = EngineFix.run(EngineFix.booted(config: EngineFix.fullWidth), [
            .windowCreated(EngineFix.snapshot(1)),
            .windowCreated(EngineFix.snapshot(2)),
        ])
        (s, _) = Engine.reduce(s, .command(.focus(.left)))
        #expect(s.motion.phase(of: s.monitors.focused) == .capturing)
        let scope = s.transition?.windows ?? []

        (s, _) = Engine.reduce(s, .windowFrameChanged(WindowId(2), Rect(x: 640, y: 480, width: 300, height: 300)))
        let dragFx: [Effect]
        (s, dragFx) = Engine.reduce(s, .dragEnded)
        #expect(dragFx.isEmpty, "no cover to write under: the raise owns the next move")

        var raised: [Effect] = []
        for w in scope { let (n, f) = Engine.reduce(s, .captureReady(w)); s = n; raised += f }
        let teleports: [Effect]
        (s, teleports) = Engine.reduce(s, .coverOnScreen(MonitorId(1)))
        raised += teleports
        #expect(s.motion.phase(of: s.monitors.focused) == .covered)
        let parked = EngineFix.placement(of: WindowId(2), in: raised)
        #expect(parked != nil, "the raise picked the drag up; the deferral lost nothing")

        let done = EngineFix.settle(s, raised)
        #expect(EngineFix.approxScalar(done.viewport.offset.current, 0))
        #expect(done.world.windows[WindowId(2)]?.frame == parked, "and w2 came to rest there")
    }

    @Test func nothingReachesTheTruthPlaneWhileTheCoverIsStillOnItsWay() {
        var (s, _) = EngineFix.run(EngineFix.booted(config: EngineFix.fullWidth), [
            .windowCreated(EngineFix.snapshot(1)),
            .windowCreated(EngineFix.snapshot(2)),
        ])
        (s, _) = Engine.reduce(s, .command(.focus(.left)))
        var raise: [Effect] = []
        for w in s.transition?.windows ?? [] {
            let (n, f) = Engine.reduce(s, .captureReady(w)); s = n; raise += f
        }
        #expect(s.motion.phase(of: s.monitors.focused) == .raising)
        #expect(!raise.contains { switch $0 { case .setFrame, .park: true; default: false } })

        for event: Event in [.dragEnded,
                             .screensChanged([MonitorInfo(id: MonitorId(1), frame: EngineFix.displayFrame)]),
                             .windowFrameChanged(WindowId(2), Rect(x: 640, y: 480, width: 300, height: 300))] {
            let (next, fx) = Engine.reduce(s, event)
            #expect(!fx.contains { switch $0 { case .setFrame, .park: true; default: false } },
                    "\(event) wrote the truth plane with nothing on screen to hide it")
            s = next
        }

        let teleports: [Effect]
        (s, teleports) = Engine.reduce(s, .coverOnScreen(MonitorId(1)))
        #expect(s.motion.isCovered(on: s.monitors.focused))
        #expect(EngineFix.placement(of: WindowId(2), in: teleports) != nil)
    }

    @Test func windowFrameChangedRecordsDriftButDoesNotRetile() {
        var (s, _) = EngineFix.run(EngineFix.booted(), [.windowCreated(EngineFix.snapshot(1))])
        let drifted = Rect(x: 700, y: 500, width: 200, height: 200)
        let fx: [Effect]
        (s, fx) = Engine.reduce(s, .windowFrameChanged(WindowId(1), drifted))
        #expect(fx.isEmpty)
        #expect(s.world.windows[WindowId(1)]?.frame == drifted)
    }

    /// `Effect.focus` activates the window's app, so one per window of a scan would bring every app
    /// forward in turn.
    @Test func theLaunchScanAdoptsWithoutAnnouncingFocus() {
        let snap = Config(transitionMode: .off)
        var s = EngineFix.booted(config: snap)
        var announced: [WindowId] = []
        for i in 1...3 {
            let (next, fx) = Engine.reduce(s, .windowCreated(
                EngineFix.snapshot(UInt64(i), bundle: "com.app\(i)", wasAlreadyOpen: true)))
            s = next
            announced += fx.compactMap { if case .focus(let w) = $0 { return w } else { return nil } }
        }
        #expect(announced.isEmpty)
        #expect(s.layout.columns.count == 3)

        let (_, fx) = Engine.reduce(s, .windowCreated(EngineFix.snapshot(4)))
        #expect(fx.contains(.focus(WindowId(4))))
    }

    @Test func aWindowAdoptedAtBootKeepsTheWidthItAlreadyHad() {
        let snap = EngineFix.laddered(Config(transitionMode: .off))
        let adopted = EngineFix.snapshot(1, frame: Rect(x: 120, y: 90, width: 640, height: 500),
                                         wasAlreadyOpen: true)
        let (s, fx) = Engine.reduce(EngineFix.booted(config: snap), .windowCreated(adopted))

        #expect(EngineFix.width(s) == 640)
        #expect(s.layout.columns[0].widthOverride == .proportion(0.64))
        let placed = EngineFix.placement(of: WindowId(1), in: fx)
        #expect(placed != nil)
        #expect(EngineFix.approx(placed!, Rect(x: 0, y: 0, width: 640, height: 800)))
    }

    @Test func anAdoptedWidthIsTheWindowsOwnAcrossAGap() {
        var snap = EngineFix.laddered(Config(transitionMode: .off))
        snap.columnGap = 20
        let adopted = EngineFix.snapshot(1, frame: Rect(x: 120, y: 90, width: 640, height: 500),
                                         wasAlreadyOpen: true)
        let (s, _) = Engine.reduce(EngineFix.booted(config: snap), .windowCreated(adopted))

        #expect(EngineFix.approxScalar(EngineFix.width(s), 640, tol: 1e-9))
    }

    /// Wider than the viewport isn't a state the strip reaches on its own.
    @Test func anAdoptedWindowWiderThanTheScreenIsClampedToOneHundredPercent() {
        let snap = Config(transitionMode: .off)
        let huge = EngineFix.snapshot(1, frame: Rect(x: -200, y: 0, width: 1400, height: 900),
                                      wasAlreadyOpen: true)
        let (s, _) = Engine.reduce(EngineFix.booted(config: snap), .windowCreated(huge))

        #expect(EngineFix.width(s) == 1000)
        #expect(s.layout.columns[0].widthOverride == .proportion(1.0))
    }

    @Test func anAdoptedWidthTracksTheMonitorTheWayAPresetDoes() {
        let snap = EngineFix.laddered(Config(transitionMode: .off))
        let half = EngineFix.snapshot(1, frame: Rect(x: 0, y: 0, width: 500, height: 800),
                                      wasAlreadyOpen: true)
        var (s, _) = Engine.reduce(EngineFix.booted(config: snap), .windowCreated(half))
        #expect(EngineFix.width(s) == 500)

        (s, _) = Engine.reduce(s, .screensChanged([MonitorInfo(id: MonitorId(1),
                                                               frame: Rect(x: 0, y: 0, width: 2000, height: 800))]))
        #expect(EngineFix.width(s) == 1000)
    }

    @Test func aWindowOpenedAfterBootStillTakesTheFirstPreset() {
        let snap = EngineFix.laddered(Config(transitionMode: .off))
        let born = EngineFix.snapshot(1, frame: Rect(x: 120, y: 90, width: 640, height: 500))
        let (s, _) = Engine.reduce(EngineFix.booted(config: snap), .windowCreated(born))

        #expect(EngineFix.approxScalar(EngineFix.width(s), EngineFix.third))
        #expect(s.layout.columns[0].widthOverride == nil)
    }

    @Test func cycleWidthClearsAnAdoptedWidthLikeAnyOtherOverride() {
        let config = Config(transitionMode: .off)                    // ⅓ / ½ / ⅔
        let adopted = EngineFix.snapshot(1, frame: Rect(x: 0, y: 0, width: 640, height: 500),
                                         wasAlreadyOpen: true)
        var (s, _) = Engine.reduce(EngineFix.booted(config: config), .windowCreated(adopted))

        (s, _) = Engine.reduce(s, .command(.cycleWidth))
        #expect(s.layout.columns[0].widthOverride == nil)
        #expect(s.layout.columns[0].widthPreset == 1)
        #expect(EngineFix.width(s) == 500)
    }

    @Test func anAdoptedWindowWithNoWidthFallsBackToThePreset() {
        let snap = EngineFix.laddered(Config(transitionMode: .off))
        let empty = EngineFix.snapshot(1, frame: Rect(x: 0, y: 0, width: 0, height: 0), wasAlreadyOpen: true)
        let (s, _) = Engine.reduce(EngineFix.booted(config: snap), .windowCreated(empty))

        #expect(s.layout.columns[0].widthOverride == nil)
        #expect(EngineFix.approxScalar(EngineFix.width(s), EngineFix.third))
    }

}
