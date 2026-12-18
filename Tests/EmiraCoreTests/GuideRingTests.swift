import Foundation
import Testing
import EmiraMotion
@testable import EmiraCore

@Suite struct GuideRingTests {

    static let display = Rect(x: 0, y: 0, width: 1000, height: 800)

    /// Full-width columns, so the two frames a ring is measured between are a screen apart.
    static func config(_ enabled: Bool) -> Config {
        Config(widthPresets: PresetCycle([.proportion(1.0)]),
               guide: GuideSettings(preview: PreviewGuideSettings(enabled: enabled)))
    }

    static func world(_ count: UInt64, guided: Bool = true) -> State {
        EngineFix.world(count, config: config(guided))
    }

    static func focus(_ s: State, _ direction: Direction) -> (State, [Effect]) {
        Engine.reduce(s, .command(.focus(direction)))
    }

    /// `EngineFix.settle` stops at the transition, which the ring outlives.
    static func settleRing(_ start: State) -> State {
        var s = start
        for _ in 0..<2000 where s.motion.needsFrames {
            s = Engine.reduce(s, .tick(dt: 1.0 / 120)).0
        }
        return s
    }

    // The ring travels, and arrives

    @Test func aFocusChangeSeedsTheRingWithTheTravelBetweenTwoWindows() {
        let s = Self.settleRing(Self.world(2))
        #expect(s.motion.isFocusRingSettled)
        let (moved, _) = Self.focus(s, .left)
        #expect(moved.motion.focusRing != nil)
        #expect(abs(moved.motion.focusRingDisplacement.minX - 1000) < Motion.settleEpsilon)
        #expect(moved.motion.focusRingDisplacement.width == 0)
    }

    @Test func anArrivalMovesTheRingToo() {
        let s = Self.settleRing(Self.world(1))
        let (arrived, fx) = Engine.reduce(s, .windowCreated(EngineFix.snapshot(2)))
        _ = fx
        #expect(arrived.motion.focusRing != nil)
        #expect(!arrived.motion.isFocusRingSettled)
    }

    @Test func theRingSettlesAndTheClockGateFollowsItDown() {
        let (moved, fx) = Self.focus(Self.world(2), .left)
        #expect(moved.motion.needsFrames)
        var s = EngineFix.settle(moved, fx)
        for _ in 0..<600 where s.motion.needsFrames {
            s = Engine.reduce(s, .tick(dt: 1.0 / 120)).0
        }
        #expect(!s.motion.needsFrames)
        #expect(abs(s.motion.focusRingDisplacement.minX) < Motion.settleEpsilon)
    }

    @Test func aRefocusMidFlightCarriesTheRingsVelocityThrough() throws {
        let (first, _) = Self.focus(Self.world(3), .left)
        var s = first
        for _ in 0..<10 { s = Engine.reduce(s, .tick(dt: 1.0 / 120)).0 }
        let speed = abs(try #require(s.motion.focusRing).x.velocity)
        #expect(speed > 0)

        let (again, _) = Self.focus(s, .left)
        // A rebuilt animator would start from rest.
        #expect((again.motion.focusRing.map { abs($0.x.velocity) } ?? 0) >= speed)
        #expect(again.motion.focusRingDisplacement.minX > s.motion.focusRingDisplacement.minX)
    }

    @Test func aTravellingRingDoesNotHoldTheCoverUp() {
        let display = MonitorId(1)
        var motion = Motion()
        motion.openTransition(scope: [WindowId(1)], on: display)
        motion.markCaptured(WindowId(1))
        motion.raiseCover(on: display, focused: nil)
        motion.confirmCover(on: display)
        motion.markLanded(WindowId(1))
        motion.nudgeFocusRing(by: Rect(x: 900, y: 0, width: 0, height: 0), params: .smooth)

        let contents = MonitorContents(windows: [WindowId(1)])
        #expect(!motion.isFocusRingSettled)
        #expect(motion.isSettled)
        #expect(motion.isReadyToClose(on: display, holding: contents, hand: .idle))
    }

    @Test func aRingNudgeDoesNotRearmTheHoldDeadline() {
        // `retargetGeneration` drives the hold deadline, which a ring alone mustn't extend.
        var motion = Motion()
        let before = motion.retargetGeneration(of: MonitorId(1))
        motion.nudgeFocusRing(by: Rect(x: 400, y: 0, width: 0, height: 0), params: .smooth)
        motion.advanceFocusRing(by: 1.0 / 120)
        motion.clearFocusRing()
        #expect(motion.retargetGeneration(of: MonitorId(1)) == before)
    }

    @Test func theRingSurvivesClosingTheTransition() {
        let display = MonitorId(1)
        var motion = Motion()
        motion.openTransition(scope: [WindowId(1)], on: display)
        motion.nudgeFocusRing(by: Rect(x: 400, y: 0, width: 0, height: 0), params: .smooth)
        motion.displaceWindow(WindowId(1), by: Rect(x: 400, y: 0, width: 0, height: 0), on: display)
        motion.closeTransition(on: display)
        #expect(motion.windowAnimators.isEmpty)
        #expect(motion.focusRing != nil)
        #expect(motion.needsFrames)
    }

    @Test func aFocusChangeThatScrollsNothingStillAsksForFrames() {
        // Half-width columns share one screen, so focusing across them opens no transition.
        let config = Config(widthPresets: PresetCycle([.proportion(0.5)]),
                            guide: GuideSettings(preview: PreviewGuideSettings(enabled: true)))
        let s = EngineFix.world(2, config: config)
        let (moved, _) = Engine.reduce(s, .command(.focus(.left)))
        #expect(!moved.motion.isTransitioning)
        #expect(moved.motion.needsFrames)
    }

    @Test func aTickAdvancesTheRingWithNoCoverInSight() {
        let config = Config(widthPresets: PresetCycle([.proportion(0.5)]),
                            guide: GuideSettings(preview: PreviewGuideSettings(enabled: true)))
        let s = Self.settleRing(EngineFix.world(2, config: config))
        let (moved, _) = Engine.reduce(s, .command(.focus(.left)))
        #expect(!moved.motion.isCovered(on: moved.monitors.focused))
        let started = moved.motion.focusRingDisplacement.minX
        let (ticked, effects) = Engine.reduce(moved, .tick(dt: 1.0 / 60))
        #expect(effects.isEmpty)
        #expect(ticked.motion.focusRingDisplacement.minX < started)
    }

    // The ring rides the trip that moved focus

    @Test func theRingLandsAtOnceWhereItsTripSnaps() {
        for snapping in [Config(windowStyle: .snap), Config(snapAll: true)] {
            var config = Self.config(true)
            config.windowStyle = snapping.windowStyle
            config.snapAll = snapping.snapAll
            let (moved, _) = Self.focus(Self.settleRing(EngineFix.world(2, config: config)), .left)
            #expect(moved.motion.focusRing == nil)
            #expect(moved.world.focusedWindow == WindowId(1))
        }
    }

    /// The ring is emira's own panel: it needs no cover to travel on, so `cover = off` leaves it moving.
    @Test func theRingTravelsWithNoCover() {
        var config = Self.config(true)
        config.coverMode = .off
        let (moved, _) = Self.focus(Self.settleRing(EngineFix.world(2, config: config)), .left)
        #expect(!moved.motion.isTransitioning)
        #expect(moved.motion.focusRing != nil)
    }

    /// Focus carried by a switch rides the switch, whatever the strip's own style.
    @Test func aSwitchsRingFollowsTheWorkspaceStyle() {
        for (style, travels) in [(WorkspaceStyle.slide, true), (.snap, false)] {
            var config = Self.config(true)
            config.workspaceStyle = style
            var s = EngineFix.world(2, config: config)
            let (sent, sentFx) = Engine.reduce(s, .command(.moveToWorkspace(.name(WorkspaceName("2")!))))
            s = Self.settleRing(EngineFix.settle(sent, sentFx))
            let (switched, _) = Engine.reduce(s, .command(.focusWorkspace(.name(WorkspaceName("2")!))))
            #expect(switched.world.focusedWindow == WindowId(2))
            #expect((switched.motion.focusRing != nil) == travels, "\(style)")
        }
    }

    @Test func theGuideOffCreatesNoRingAtAll() {
        let (moved, _) = Self.focus(Self.world(2, guided: false), .left)
        #expect(moved.motion.focusRing == nil)
        #expect(moved.motion.needsFrames == moved.motion.isTransitioning)
    }

    @Test func turningTheGuideOffClearsARingAlreadyInFlight() {
        let (moved, _) = Self.focus(Self.world(2), .left)
        #expect(moved.motion.focusRing != nil)
        var off = moved.config
        off.guide.preview.enabled = false
        let (reloaded, _) = Engine.reduce(moved, .configChanged(off))
        #expect(reloaded.motion.focusRing == nil)
    }

    @Test func focusLeavingEveryManagedWindowDropsTheRing() {
        let (moved, _) = Self.focus(Self.world(2), .left)
        #expect(moved.motion.focusRing != nil)
        let (blurred, _) = Engine.reduce(moved, .focusChanged(nil, origin: .system))
        #expect(blurred.motion.focusRing == nil)
    }
}
