import Foundation
import Testing
@testable import EmiraCore

@Suite struct TransitionStyleTests {

    /// Every motion springing, every motion snapping under the cover, and no cover at all.
    enum Look: CaseIterable {
        case slides, snaps, uncovered
    }

    /// So every focus change across columns scrolls, which is what opens a transition.
    static func fullWidth(_ look: Look) -> Config {
        Config(widthPresets: PresetCycle([.proportion(1.0)]),
               coverMode: look == .uncovered ? .off : .exact, snapAll: look == .snaps)
    }

    /// Three full-width columns at rest, focused on w3.
    static func world(_ look: Look) -> State {
        let (s, _) = EngineFix.run(EngineFix.booted(config: fullWidth(look)), [
            .windowCreated(EngineFix.snapshot(1)),
            .windowCreated(EngineFix.snapshot(2)),
            .windowCreated(EngineFix.snapshot(3)),
        ])
        return s
    }

    static func completeCaptures(_ s: State) -> (State, [Effect]) {
        var s = s
        var fx: [Effect] = []
        for w in s.transition?.windows ?? [] {
            let (next, out) = Engine.reduce(s, .captureReady(w))
            s = next
            fx += out
        }
        let (onScreen, teleports) = Engine.reduce(s, .coverOnScreen(MonitorId(1)))
        return (onScreen, fx + teleports)
    }

    // The cover goes up

    /// Why `snap` isn't `off`: the AX latency happens behind pixels instead of on screen.
    @Test func snapCapturesAndRaisesACover() {
        var s = Self.world(.snaps)
        let fx: [Effect]
        (s, fx) = Engine.reduce(s, .command(.focus(.left)))

        #expect(s.motion.isTransitioning, "snap opens a session; only off declines one")
        #expect(!EngineFix.capturedIds(in: fx).isEmpty)

        let raised: [Effect]
        (s, raised) = Self.completeCaptures(s)
        #expect(s.motion.isCovered(on: s.monitors.focused))
        #expect(EngineFix.hasEffect(raised) { if case .beginTransition = $0 { return true }; return false })
    }

    // …with no clock under it

    @Test func snapPutsNothingInMotion() {
        var s = Self.world(.snaps)
        (s, _) = Engine.reduce(s, .command(.focus(.left)))

        #expect(s.motion.windowAnimators.isEmpty)
        #expect(s.motion.columnWidths.isEmpty)
        #expect(s.motion.isSettled, "the scroll is already at its target, so nothing is in flight")
        #expect(EngineFix.approxScalar(s.viewport.offset.current,
                                       s.viewport.offset.target))
    }

    @Test func aSnappedCoverIsBlittedAtTheFinishedGeometry() {
        var snap = Self.world(.snaps)
        (snap, _) = Engine.reduce(snap, .command(.focus(.left)))       // w3 → w2, target offset 1000
        let snapRaise: [Effect]
        (snap, snapRaise) = Self.completeCaptures(snap)

        let layer = try! #require(snap.motion.layerIds(for: WindowId(2)).first)
        let framed = try! #require(EngineFix.layerFrame(of: layer, in: snapRaise))
        // w2 is the column being revealed: at rest it fills the viewport from the working-area origin.
        #expect(EngineFix.approx(framed, Rect(x: 0, y: 0, width: 1000, height: 800)))

        // The same instant under `smooth`: the cover goes up on the strip as it *was* — the viewport is
        // still on w3, so w2 is a full screen off to the left — and only then starts moving.
        var smooth = Self.world(.slides)
        (smooth, _) = Engine.reduce(smooth, .command(.focus(.left)))
        let smoothRaise: [Effect]
        (smooth, smoothRaise) = Self.completeCaptures(smooth)

        let smoothLayer = try! #require(smooth.motion.layerIds(for: WindowId(2)).first)
        let smoothFramed = try! #require(EngineFix.layerFrame(of: smoothLayer, in: smoothRaise))
        #expect(EngineFix.approx(smoothFramed, Rect(x: -1000, y: 0, width: 1000, height: 800)))
    }

    /// `Runtime` still runs the frame clock while the session is open, so the reducer has to be inert to
    /// ticks rather than merely unused.
    @Test func aSnappedTransitionClosesWithoutATick() {
        var s = Self.world(.snaps)
        (s, _) = Engine.reduce(s, .command(.focus(.left)))
        (s, _) = Self.completeCaptures(s)
        #expect(s.motion.isCovered(on: s.monitors.focused))

        var fx: [Effect] = []
        for w in s.transition?.awaitingLanding ?? [] {
            let (next, out) = Engine.reduce(s, .axLanded(w))
            s = next
            fx += out
        }

        #expect(!s.motion.isTransitioning, "landings alone close it — no tick was fed")
        #expect(EngineFix.dismisses(MonitorId(1), in: fx))
        #expect(EngineFix.approxScalar(s.viewport.offset.current, 1000))
    }

    @Test func aTickUnderASnappedCoverEmitsNothing() {
        var s = Self.world(.snaps)
        (s, _) = Engine.reduce(s, .command(.focus(.left)))
        (s, _) = Self.completeCaptures(s)

        let (ticked, tfx) = Engine.reduce(s, .tick(dt: 1.0 / 120))
        #expect(tfx.isEmpty, "nothing is in motion, so there is no new frame to blit")
        #expect(ticked.motion.isCovered(on: ticked.monitors.focused), "and it does not close either — the reals have not landed")
    }

    @Test func everyLookComesToRestInTheSamePlace() {
        var resting: [Look: Double] = [:]
        var frames: [Look: Rect] = [:]
        for look in Look.allCases {
            var s = Self.world(look)
            let fx: [Effect]
            (s, fx) = Engine.reduce(s, .command(.focus(.left)))
            s = EngineFix.settle(s, fx)
            resting[look] = s.viewport.offset.current
            frames[look] = s.world.windows[WindowId(2)]?.frame
        }
        #expect(EngineFix.approxScalar(resting[.snaps] ?? -1, resting[.slides] ?? -2))
        #expect(EngineFix.approxScalar(resting[.uncovered] ?? -1, resting[.slides] ?? -2))
        #expect(EngineFix.approx(frames[.snaps] ?? .zero, frames[.slides] ?? .zero))
        #expect(EngineFix.approx(frames[.uncovered] ?? .zero, frames[.slides] ?? .zero))
    }

    // The dissolve

    /// A cover raised onto the finished desktop leaves quickly; one that animated leaves slowly.
    @Test func theFadeIsPricedByWhetherAnythingMovedUnderTheCover() {
        for (look, fade) in [(Look.slides, Motion.animatedFade), (.snaps, Motion.snappedFade)] {
            let (moved, fx) = Engine.reduce(Self.world(look), .command(.focus(.left)))
            let (_, all) = EngineFix.settleRecording(moved, fx)
            #expect(EngineFix.fade(on: MonitorId(1), in: all) == fade, "\(look)")
        }
    }

    @Test func theNextCoverStartsUnpriced() {
        var s = Self.world(.slides)
        let fx: [Effect]
        (s, fx) = Engine.reduce(s, .command(.focus(.left)))
        s = EngineFix.settle(s, fx)
        s.config.snapAll = true
        let (again, againFx) = Engine.reduce(s, .command(.focus(.left)))
        let (_, all) = EngineFix.settleRecording(again, againFx)
        #expect(EngineFix.fade(on: MonitorId(1), in: all) == Motion.snappedFade)
    }

    // The window style alone

    /// The strip's own style, apart from `snap-all`: a scroll lands at once under a cover.
    @Test func aSnappedWindowStyleScrollsAtOnce() {
        var config = Self.fullWidth(.slides)
        config.windowStyle = .snap
        let (s, _) = EngineFix.run(EngineFix.booted(config: config), [
            .windowCreated(EngineFix.snapshot(1)),
            .windowCreated(EngineFix.snapshot(2)),
            .windowCreated(EngineFix.snapshot(3)),
        ])
        let (moved, fx) = Engine.reduce(EngineFix.settle(s), .command(.focus(.left)))
        #expect(moved.motion.isTransitioning)
        #expect(!EngineFix.capturedIds(in: fx).isEmpty)
        #expect(moved.motion.windowAnimators.isEmpty)
        #expect(EngineFix.approxScalar(moved.viewport.offset.current, moved.viewport.offset.target))
    }

    // The other two things a transition covers

    /// The still was filmed at the old width, so this is where `snap` is visibly a compromise:
    /// `[animation] fill` decides how it's painted.
    @Test func aSnappedResizeIsCoveredAtTheFinalWidth() {
        let ladder = Config(widthPresets: PresetCycle([.proportion(0.5), .proportion(1.0)]),
                            snapAll: true)
        var s = EngineFix.world(2, config: ladder)
        let fx: [Effect]
        (s, fx) = Engine.reduce(s, .command(.cycleWidth))

        #expect(s.motion.isTransitioning, "a resize is covered under snap")
        #expect(s.motion.columnWidths.isEmpty, "…but the width itself is never animated")
        #expect(!EngineFix.capturedIds(in: fx).isEmpty)
    }

    /// Counting displaced windows off the animators, which `snap` leaves empty, would make every snapped
    /// edit look invisible.
    @Test func aSnappedStructuralEditIsStillCovered() {
        var s = EngineFix.world(3, config: Config(widthPresets: PresetCycle([.proportion(0.5)]),
                                                  snapAll: true))
        let fx: [Effect]
        (s, fx) = Engine.reduce(s, .command(.moveWindow(.left)))

        #expect(s.motion.isTransitioning, "the strip rearranged where someone can see it")
        #expect(s.motion.windowAnimators.isEmpty, "…and nothing was put in motion to show it")
        #expect(!EngineFix.capturedIds(in: fx).isEmpty)
    }
}
