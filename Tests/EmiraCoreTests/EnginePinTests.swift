import Foundation
import Testing
@testable import EmiraCore

@Suite struct EnginePinTests {

    static func world(_ count: UInt64 = 2) -> State {
        EngineFix.world(count, config: EngineFix.halfWidthSnap)
    }

    static func pin(_ s: State, _ intent: PinIntent) -> (State, [Effect]) {
        EngineFix.run(s, [.command(.pin(intent))])
    }

    // Membership

    @Test func aPinnedWindowLeavesTheStripAndKeepsFocus() {
        var s = Self.world()
        s.world.setFocus(WindowId(2))
        let (after, _) = Self.pin(s, .left)
        #expect(!after.world.participatesInTiling(WindowId(2)))
        #expect(after.layout.columnIndex(ofWindow: WindowId(2)) == nil)
        #expect(after.world.focusedWindow == WindowId(2))
        #expect(after.world.isPinned(WindowId(2)))
        #expect(after.world.pinned(on: MonitorId(1), .left) == WindowId(2))
    }

    @Test func pinningHandsTheStripMemoryToTheColumnItLeft() {
        var s = Self.world()
        s.world.setFocus(WindowId(2))
        let (after, _) = Self.pin(s, .left)
        #expect(after.world.lastTiledFocus == WindowId(1))
    }

    @Test func pinOffPutsItBackOnTheStrip() {
        var s = Self.world()
        s.world.setFocus(WindowId(2))
        let (pinned, fx) = Self.pin(s, .left)
        let (after, _) = Self.pin(EngineFix.settle(pinned, fx), .off)
        #expect(after.world.participatesInTiling(WindowId(2)))
        #expect(after.layout.columnIndex(ofWindow: WindowId(2)) != nil)
        #expect(!after.world.isPinned(WindowId(2)))
    }

    @Test func pinOffFromTheStripReleasesWhatTheDisplayHolds() {
        var s = Self.world()
        s.world.setFocus(WindowId(2))
        let (pinned, fx) = Self.pin(s, .left)
        var settled = EngineFix.settle(pinned, fx)
        settled.world.setFocus(WindowId(1))
        let (after, _) = Self.pin(settled, .off)
        #expect(after.world.pins.isEmpty)
    }

    @Test func toggleLetsGoOfTheSideItIsAlreadyOn() {
        var s = Self.world()
        s.world.setFocus(WindowId(2))
        let (pinned, fx) = Self.pin(s, .toggleLeft)
        #expect(pinned.world.isPinned(WindowId(2)))
        let (after, _) = Self.pin(EngineFix.settle(pinned, fx), .toggleLeft)
        #expect(!after.world.isPinned(WindowId(2)))
    }

    @Test func pinningTheOtherSideMovesItRatherThanLettingItGo() {
        var s = Self.world()
        s.world.setFocus(WindowId(2))
        let (left, fx) = Self.pin(s, .left)
        let (after, _) = Self.pin(EngineFix.settle(left, fx), .right)
        #expect(after.world.pins[WindowId(2)]?.side == .right)
        #expect(after.world.pinned(on: MonitorId(1), .left) == nil)
    }

    @Test func claimingAHeldSideEvictsWhatWasThere() {
        var s = Self.world(3)
        s.world.setFocus(WindowId(2))
        let (first, fx) = Self.pin(s, .left)
        var settled = EngineFix.settle(first, fx)
        settled.world.setFocus(WindowId(3))
        let (after, _) = Self.pin(settled, .left)
        #expect(after.world.pinned(on: MonitorId(1), .left) == WindowId(3))
        #expect(!after.world.isPinned(WindowId(2)))
        #expect(after.world.participatesInTiling(WindowId(2)))
    }

    @Test func floatingAndPinningAreExclusive() {
        var s = Self.world()
        s.world.setFocus(WindowId(2))
        let (pinned, fx) = Self.pin(s, .left)
        var settled = EngineFix.settle(pinned, fx)
        settled.world.setFloating(WindowId(2), true)
        #expect(!settled.world.isPinned(WindowId(2)))

        settled.world.setPin(WindowId(2), on: MonitorId(1), side: .left)
        #expect(!settled.world.isFloatedByChoice(WindowId(2)))
    }

    // Placement

    @Test func thePinIsPlacedInItsBandAndTheStripBesideIt() {
        var s = Self.world()
        s.world.setFocus(WindowId(2))
        let (after, fx) = Self.pin(s, .left)
        let settled = EngineFix.settle(after, fx)
        let metrics = try! #require(settled.metrics())
        let band = try! #require(metrics.pinFrame(.left))
        #expect(EngineFix.approx(settled.world.windows[WindowId(2)]!.frame, band))
        #expect(EngineFix.approxScalar(settled.world.windows[WindowId(1)]!.frame.minX,
                                       metrics.contentArea.minX))
    }

    /// `hoistBindings` and `[focus] system-events` both read this set.
    @Test func aPinIsOnScreen() {
        var s = Self.world()
        s.world.setFocus(WindowId(2))
        let (after, fx) = Self.pin(s, .left)
        let settled = EngineFix.settle(after, fx)
        #expect(settled.world.placedOnScreen.contains(WindowId(2)))
        #expect(settled.world.isOnScreen(WindowId(2)))
    }

    @Test func aPinIsNeverHoisted() {
        var s = Self.world()
        s.world.setFocus(WindowId(2))
        let (after, fx) = Self.pin(s, .left)
        let settled = EngineFix.settle(after, fx)
        #expect(settled.hoistBindings().isEmpty)
    }

    // Focus

    @Test func focusLeftOffTheFirstColumnLandsOnALeftPin() {
        var s = Self.world(3)
        s.world.setFocus(WindowId(3))
        let (pinned, fx) = Self.pin(s, .left)
        var settled = EngineFix.settle(pinned, fx)
        settled.world.setFocus(WindowId(1))
        let (after, effects) = EngineFix.run(settled, [.command(.focus(.left))])
        #expect(after.world.focusedWindow == WindowId(3))
        #expect(effects.contains(.focus(WindowId(3))))
    }

    @Test func focusRightOffALeftPinComesBackToWhereTheUserWas() {
        var s = Self.world(3)
        s.world.setFocus(WindowId(2))
        let (pinned, fx) = Self.pin(s, .left)
        var settled = EngineFix.settle(pinned, fx)
        settled.world.setFocus(WindowId(3))
        settled.world.noteTiledFocus(WindowId(3))
        let (onPin, pfx) = EngineFix.run(settled, [.command(.focusPinned)])
        #expect(onPin.world.focusedWindow == WindowId(2))
        let (after, _) = EngineFix.run(EngineFix.settle(onPin, pfx), [.command(.focus(.right))])
        #expect(after.world.focusedWindow == WindowId(3))
    }

    @Test func focusOffTheOutsideOfAPinGoesNowhere() {
        var s = Self.world()
        s.world.setFocus(WindowId(2))
        let (pinned, fx) = Self.pin(s, .left)
        let settled = EngineFix.settle(pinned, fx)
        for direction in [Direction.left, .up, .down] {
            let (after, effects) = EngineFix.run(settled, [.command(.focus(direction))])
            #expect(after.world.focusedWindow == WindowId(2), "\(direction) moved focus")
            #expect(effects.isEmpty, "\(direction) did something")
        }
    }

    @Test func focusPinnedIsAToggleWithOnePinAndACycleWithTwo() {
        var s = Self.world(3)
        s.world.setFocus(WindowId(2))
        let (left, lfx) = Self.pin(s, .left)
        var settled = EngineFix.settle(left, lfx)
        settled.world.setFocus(WindowId(3))
        let (both, bfx) = Self.pin(settled, .right)
        var start = EngineFix.settle(both, bfx)

        start.world.setFocus(WindowId(1))
        let (onLeft, f1) = EngineFix.run(start, [.command(.focusPinned)])
        #expect(onLeft.world.focusedWindow == WindowId(2))
        let (onRight, f2) = EngineFix.run(EngineFix.settle(onLeft, f1), [.command(.focusPinned)])
        #expect(onRight.world.focusedWindow == WindowId(3))
        let (back, _) = EngineFix.run(EngineFix.settle(onRight, f2), [.command(.focusPinned)])
        #expect(back.world.focusedWindow == WindowId(1))
    }

    @Test func focusPinnedDoesNothingWithNoPin() {
        let (after, effects) = EngineFix.run(Self.world(), [.command(.focusPinned)])
        #expect(effects.isEmpty)
        #expect(after.world.focusedWindow == Self.world().world.focusedWindow)
    }

    // Where the strip is left

    /// Two 70% columns overflow what the pin leaves, so where the strip rests is a real choice.
    @Test func pinningLeavesTheStripWhereReturningToItWillFindIt() {
        let cfg = Config(widthPresets: PresetCycle([.proportion(0.7)]))
        var s = EngineFix.booted(config: cfg)
        for raw in 1...2 {
            let (next, fx) = Engine.reduce(s, .windowCreated(EngineFix.snapshot(UInt64(raw))))
            s = EngineFix.settle(next, fx)
        }
        let (right, rfx) = Engine.reduce(s, .command(.focus(.right)))
        s = EngineFix.settle(right, rfx)

        let (pinned, pfx) = Engine.reduce(s, .command(.pin(.left)))
        let settled = EngineFix.settle(pinned, pfx)
        let resting = settled.viewport.offset.current

        let (back, bfx) = Engine.reduce(settled, .command(.focusPinned))
        let returned = EngineFix.settle(back, bfx)
        #expect(returned.world.focusedWindow == WindowId(1), "focus-pinned did not reach the strip")
        #expect(EngineFix.approxScalar(returned.viewport.offset.current, resting),
                "the strip moved on the way back: \(resting) → \(returned.viewport.offset.current)")
    }

    @Test func theStripRestsBesideThePinRatherThanAcrossIt() {
        let cfg = Config(widthPresets: PresetCycle([.proportion(0.7)]))
        var s = EngineFix.booted(config: cfg)
        for raw in 1...2 {
            let (next, fx) = Engine.reduce(s, .windowCreated(EngineFix.snapshot(UInt64(raw))))
            s = EngineFix.settle(next, fx)
        }
        let (right, rfx) = Engine.reduce(s, .command(.focus(.right)))
        s = EngineFix.settle(right, rfx)
        let (pinned, pfx) = Engine.reduce(s, .command(.pin(.left)))
        let settled = EngineFix.settle(pinned, pfx)

        let band = try! #require(settled.metrics()?.pinFrame(.left))
        let onStrip = try! #require(settled.world.windows[WindowId(1)]?.frame)
        #expect(band.intersection(onStrip) == nil,
                "the strip rests across the pin: \(onStrip) over \(band)")
    }

    // Width

    @Test func aPinSeedsItsWidthFromTheColumnItLeft() {
        var s = EngineFix.world(2, config: Config(widthPresets: PresetCycle([.proportion(0.25)]),
                                                  transitionMode: .off))
        s.world.setFocus(WindowId(2))
        let (after, fx) = Self.pin(s, .left)
        let settled = EngineFix.settle(after, fx)
        #expect(EngineFix.approxScalar(settled.metrics()!.pinWidth(.left) ?? 0, 250))
    }

    @Test func growAndShrinkDriveTheFocusedPin() {
        var s = Self.world()
        s.world.setFocus(WindowId(2))
        let (pinned, fx) = Self.pin(s, .left)
        let settled = EngineFix.settle(pinned, fx)
        let before = settled.metrics()!.pinWidth(.left)!

        let (grown, gfx) = EngineFix.run(settled, [.command(.grow(.percent(10)))])
        #expect(EngineFix.approxScalar(EngineFix.settle(grown, gfx).metrics()!.pinWidth(.left)!,
                                       before + 100))
        let (shrunk, sfx) = EngineFix.run(settled, [.command(.shrink(.points(50)))])
        #expect(EngineFix.approxScalar(EngineFix.settle(shrunk, sfx).metrics()!.pinWidth(.left)!,
                                       before - 50))
    }

    @Test func cycleWidthWalksThePinsOwnLadder() {
        let cycle = PresetCycle([.proportion(0.25), .proportion(0.5)])
        var s = EngineFix.world(2, config: Config(widthPresets: cycle, transitionMode: .off))
        s.world.setFocus(WindowId(2))
        let (pinned, fx) = Self.pin(s, .left)
        let settled = EngineFix.settle(pinned, fx)
        let (cycled, cfx) = EngineFix.run(settled, [.command(.cycleWidth)])
        #expect(EngineFix.approxScalar(EngineFix.settle(cycled, cfx).metrics()!.pinWidth(.left)!, 500))
    }

    @Test func aPinCannotBeGrownPastTheStrip() {
        var s = Self.world()
        s.world.setFocus(WindowId(2))
        let (pinned, fx) = Self.pin(s, .left)
        var settled = EngineFix.settle(pinned, fx)
        for _ in 0..<20 {
            let (next, nfx) = EngineFix.run(settled, [.command(.grow(.percent(20)))])
            settled = EngineFix.settle(next, nfx)
        }
        #expect(settled.metrics()!.contentArea.width >= LayoutMetrics.minimumColumnWidth)
    }

    // The squeeze

    /// A ½ pin beside two full-width columns, which get the 500 it leaves.
    static func squeezed(ladder: [Double] = [0.5, 1.0]) -> State {
        let config = Config(widthPresets: PresetCycle(ladder.map { .proportion($0) }), transitionMode: .off)
        var s = EngineFix.world(3, config: config)
        let half = ladder.firstIndex(of: 0.5)!
        s.layout.setWidthPreset(half, ofColumn: s.layout.columns[0].id)
        for i in 1...2 { s.layout.setWidthOverride(.proportion(1.0), ofColumn: s.layout.columns[i].id) }
        s.world.setFocus(WindowId(1))
        let (pinned, fx) = Self.pin(s, .left)
        return EngineFix.settle(pinned, fx)
    }

    static func width(of id: WindowId, _ s: State) -> Double {
        s.workspaces.targetFrames(s.placements())[id]!.width
    }

    static func command(_ s: State, focusing id: WindowId, _ command: Command) -> State {
        var s = s
        s.world.setFocus(id)
        let (next, fx) = EngineFix.run(s, [.command(command)])
        return EngineFix.settle(next, fx)
    }

    static func released(_ s: State) -> State {
        command(s, focusing: WindowId(1), .pin(.off))
    }

    @Test func columnsWiderThanWhatThePinLeavesAreSqueezedIntoIt() {
        let s = Self.squeezed()
        #expect(EngineFix.approxScalar(Self.width(of: WindowId(2), s), 500))
        #expect(EngineFix.approxScalar(Self.width(of: WindowId(3), s), 500))
    }

    @Test func releasingThePinGivesTheWidthBack() {
        let s = Self.released(Self.squeezed())
        #expect(EngineFix.approxScalar(Self.width(of: WindowId(2), s), 1000))
        #expect(EngineFix.approxScalar(Self.width(of: WindowId(3), s), 1000))
    }

    @Test func growingASqueezedColumnKeepsTheWidthItGetsBack() {
        let grown = Self.command(Self.squeezed(), focusing: WindowId(2), .grow(.percent(10)))
        #expect(EngineFix.approxScalar(Self.width(of: WindowId(2), grown), 500))
        #expect(EngineFix.approxScalar(Self.width(of: WindowId(2), Self.released(grown)), 1000))
    }

    /// A `shrink` is a width the user chose off what they could see, so it is the width from then on.
    @Test func shrinkingASqueezedColumnIsTheNewWidth() {
        let shrunk = Self.command(Self.squeezed(), focusing: WindowId(2), .shrink(.percent(10)))
        #expect(EngineFix.approxScalar(Self.width(of: WindowId(2), shrunk), 400))
        #expect(EngineFix.approxScalar(Self.width(of: WindowId(2), Self.released(shrunk)), 400))
    }

    @Test func aDragOnASqueezedColumnRecordsOnlyWhatTheHandChanged() {
        let s = Self.squeezed()
        let frame = s.workspaces.targetFrames(s.placements())[WindowId(2)]!
        var wider = frame, narrower = frame
        wider.size.width = 700
        narrower.size.width = 300
        let drag = { (to: Rect) in
            EngineFix.settle(EngineFix.run(s, [.dragBegan, .windowFrameChanged(WindowId(2), to),
                                               .dragEnded]).0)
        }
        #expect(EngineFix.approxScalar(Self.width(of: WindowId(2), Self.released(drag(wider))), 1000))
        #expect(EngineFix.approxScalar(Self.width(of: WindowId(2), Self.released(drag(narrower))), 300))
    }

    @Test func pinningASqueezedColumnLendsItsUnsqueezedWidth() {
        let pinned = Self.command(Self.squeezed(), focusing: WindowId(2), .pin(.right))
        #expect(pinned.world.pins[WindowId(2)]?.widthOverride == .proportion(1.0))
    }

    /// From ½ beside a ½ pin, ⅔ and 1 both land on the clear 500, so the press goes on to ⅓.
    @Test func cycleWidthSkipsRungsTheSqueezeMakesAlike() {
        var s = Self.squeezed(ladder: [1.0 / 3.0, 0.5, 2.0 / 3.0, 1.0])
        s.layout.setWidthPreset(1, ofColumn: s.layout.columns[0].id)
        let cycled = Self.command(s, focusing: WindowId(2), .cycleWidth)
        #expect(cycled.layout.columns[0].widthPreset == 0)
        #expect(EngineFix.approxScalar(Self.width(of: WindowId(2), cycled), 1000.0 / 3.0))
    }

    @Test func cycleWidthPassesOverAlikeRungsWithNothingPinnedToo() {
        let config = Config(widthPresets: PresetCycle([.proportion(0.5), .proportion(0.5),
                                                       .proportion(1.0)]), transitionMode: .off)
        var s = EngineFix.world(2, config: config)
        s.layout.setWidthPreset(0, ofColumn: s.layout.columns[0].id)
        let cycled = Self.command(s, focusing: WindowId(1), .cycleWidth)
        #expect(cycled.layout.columns[0].widthPreset == 2)
    }

    // Lifetime

    @Test func aDestroyedPinTakesItsRecordWithIt() {
        var s = Self.world()
        s.world.setFocus(WindowId(2))
        let (pinned, fx) = Self.pin(s, .left)
        let settled = EngineFix.settle(pinned, fx)
        let (after, _) = EngineFix.run(settled, [.windowDestroyed(WindowId(2))])
        #expect(after.world.pins.isEmpty)
        #expect(after.metrics()?.contentArea == after.metrics()?.nominalArea)
    }

    @Test func aDepartedDisplaysPinFollowsTheUser() {
        let two = [MonitorInfo(id: MonitorId(1), frame: EngineFix.displayFrame),
                   MonitorInfo(id: MonitorId(2), frame: Rect(x: 1000, y: 0, width: 1000, height: 800))]
        var s = EngineFix.world(2, config: EngineFix.halfWidthSnap)
        let (attached, afx) = EngineFix.run(s, [.screensChanged(two)])
        s = EngineFix.settle(attached, afx)
        s.world.setPin(WindowId(2), on: MonitorId(2), side: .right)

        let (after, _) = EngineFix.run(s, [.screensChanged([two[0]])])
        #expect(after.world.pins[WindowId(2)]?.monitor == MonitorId(1))
        #expect(after.world.pins[WindowId(2)]?.side == .right)
    }
}

@Suite struct EnginePinCoverTests {

    /// The pin takes half the screen, so the two columns left don't fit beside it and a focus change
    /// scrolls.
    static let config = Config(widthPresets: PresetCycle([.proportion(0.5)]))

    static func pinnedWorld() -> (State, [Effect]) {
        var s = EngineFix.world(3, config: Self.config)
        s.world.setFocus(WindowId(3))
        let (pinned, fx) = EngineFix.run(s, [.command(.pin(.left))])
        return (EngineFix.settle(pinned, fx), fx)
    }

    static func clearings(_ fx: [Effect]) -> [[PinnedFrame]] {
        fx.compactMap { if case .setCoverClearing(_, let pins) = $0 { return pins } else { return nil } }
    }

    static func raised(_ start: State, _ effects: [Effect]) -> (State, [Effect]) {
        var s = start
        var queue = effects
        var all: [Effect] = []
        for _ in 0..<50 {
            var feedback: [Event] = []
            for effect in queue {
                switch effect {
                case .capture(_, let w, _): feedback.append(.captureReady(w))
                case .beginTransition(let m, _): feedback.append(.coverOnScreen(m))
                default: continue
                }
            }
            guard !feedback.isEmpty else { return (s, all) }
            queue = []
            for event in feedback {
                let (next, out) = Engine.reduce(s, event)
                s = next
                queue += out
                all += out
            }
        }
        return (s, all)
    }

    @Test func aDesktopWithNoPinNeverClearsAnything() {
        var s = EngineFix.world(3, config: Self.config)
        s.world.setFocus(WindowId(2))
        let (scrolling, command) = EngineFix.run(s, [.command(.focus(.left))])
        let (after, fx) = Self.raised(scrolling, command)
        #expect(after.motion.hasLayers(on: MonitorId(1)), "the scroll has to raise a cover to be a test")
        #expect(Self.clearings(fx).isEmpty)
        #expect(after.coverClearing.isEmpty)
    }

    @Test func aCoverClearsThePinItIsNotDrawing() {
        var (s, _) = Self.pinnedWorld()
        s.world.setFocus(WindowId(2))
        let pins = s.metrics()!.pinFrames
        let (scrolling, command) = EngineFix.run(s, [.command(.focus(.left))])
        #expect(Self.clearings(command).isEmpty)
        let (after, fx) = Self.raised(scrolling, command)
        #expect(Self.clearings(fx).contains(pins))
        #expect(after.coverClearing[MonitorId(1)] == pins)
        // The pin's frame, not its band: the margin beside it is the cover's to draw.
        #expect(pins == [PinnedFrame(window: WindowId(3), frame: s.metrics()!.pinFrame(.left)!)])
    }

    @Test func thePinIsHeldClearUntilTheCoverIsActuallyDown() {
        var (s, _) = Self.pinnedWorld()
        s.world.setFocus(WindowId(2))
        let pins = s.metrics()!.pinFrames
        let (moved, fx) = EngineFix.run(s, [.command(.focus(.left))])
        let settled = EngineFix.settle(moved, fx)

        let (covered, _) = Self.raised(moved, fx)
        let (_, blits) = Engine.reduce(covered, .tick(dt: 1.0 / 120))
        #expect(blits.contains { if case .setLayerFrame(_, let r) = $0 { return r.intersects(pins[0].frame) }
                                 else { return false } },
                "no stand-in reaches the pin, so this no longer tests what it was written for")

        // `settle` acks everything but the cross-fade, so this is the desktop mid-fade.
        #expect(settled.coverClearing[MonitorId(1)] == pins, "the pin was given back mid-fade")
        #expect(!settled.motion.isTransitioning)

        let (down, fx2) = Engine.reduce(settled, .crossfadeDone(MonitorId(1)))
        #expect(down.coverClearing.isEmpty)
        #expect(fx2.contains(.setCoverClearing(MonitorId(1), [])))
    }

    /// The superseded cover's late `crossfadeDone` must not hand the pin back.
    @Test func aCoverRaisedInsideTheFadeKeepsThePin() {
        var (s, _) = Self.pinnedWorld()
        s.world.setFocus(WindowId(2))
        let pins = s.metrics()!.pinFrames
        let (moved, fx) = EngineFix.run(s, [.command(.focus(.left))])
        var settled = EngineFix.settle(moved, fx)
        settled.world.setFocus(WindowId(1))
        let (again, afx) = EngineFix.run(settled, [.command(.focus(.right))])
        let (raised, _) = EnginePinCoverTests.raised(again, afx)
        #expect(raised.motion.hasLayers(on: MonitorId(1)))

        let (after, out) = Engine.reduce(raised, .crossfadeDone(MonitorId(1)))
        #expect(after.coverClearing[MonitorId(1)] == pins)
        #expect(out.isEmpty)
    }

    /// Left clear, the real pin would show teleporting beside its own layer.
    @Test func aPinBeingResizedIsCoveredRatherThanClearedFor() {
        let (s, _) = Self.pinnedWorld()
        #expect(s.world.focusedWindow == WindowId(3))
        let (after, fx) = EngineFix.run(s, [.command(.grow(.percent(10)))])
        #expect(after.motion.transition(of: MonitorId(1))?.windows.contains(WindowId(3)) == true)
        #expect(after.coverClearing[MonitorId(1)] == nil)
        #expect(Self.clearings(fx).allSatisfy { $0.isEmpty })
    }

    @Test func theStripStopsAtThePinsOwnEdge() {
        let (s, _) = Self.pinnedWorld()
        let metrics = s.metrics()!
        #expect(metrics.screenArea.minX == metrics.pinFrame(.left)!.maxX)
    }
}

@Suite struct EnginePinGateTests {

    static let config = Config(widthPresets: PresetCycle([.proportion(0.5)]))

    /// Window 2 stands over the pin's band.
    static func overlapping() -> State {
        var s = EngineFix.world(3, config: Self.config)
        s.world.setFocus(WindowId(3))
        let (pinned, fx) = EngineFix.run(s, [.command(.pin(.left))])
        var settled = EngineFix.settle(pinned, fx)
        settled.world.setFocus(WindowId(2))
        let (drifted, _) = EngineFix.run(settled, [
            .windowFrameChanged(WindowId(2), Rect(x: 100, y: 0, width: 500, height: 800)),
        ])
        return drifted
    }

    static func requests(_ fx: [Effect]) -> [WindowId] {
        fx.compactMap { if case .confirmFocus(let id, _, _) = $0 { return id } else { return nil } }
    }

    static func focuses(_ fx: [Effect]) -> [WindowId] {
        fx.compactMap { if case .focus(let id) = $0 { return id } else { return nil } }
    }

    @Test func noPinAsksForNothing() {
        var s = EngineFix.world(3, config: Self.config)
        s.world.setFocus(WindowId(2))
        let (_, fx) = EngineFix.run(s, [.command(.focus(.left))])
        #expect(Self.requests(fx).isEmpty)
    }

    @Test func aPinNothingOverlapsAsksForNothing() {
        var (s, _) = EnginePinCoverTests.pinnedWorld()
        s.world.setFocus(WindowId(2))
        let (_, fx) = EngineFix.run(s, [.command(.focus(.left))])
        #expect(Self.requests(fx).isEmpty)
    }

    @Test func aWindowOverTheBandIsAskedAboutInTheHeadBatch() {
        let s = Self.overlapping()
        let (_, fx) = EngineFix.run(s, [.command(.focus(.left))])
        #expect(Self.requests(fx) == [WindowId(3)])
        // Beside the captures, so the activation round trip overlaps the capture head.
        #expect(EngineFix.hasEffect(fx) { if case .capture = $0 { return true } else { return false } })
    }

    @Test func theCoverOnItsOwnDoesNotMoveAnything() {
        let start = Self.overlapping()
        let (s, command) = EngineFix.run(start, [.command(.focus(.left))])
        var state = s
        var effects: [Effect] = []
        for effect in command {
            if case .capture(_, let w, _) = effect {
                let (next, out) = Engine.reduce(state, .captureReady(w))
                state = next
                effects += out
            }
        }
        let raise = try! #require(effects.first { if case .beginTransition = $0 { return true } else { return false } })
        guard case .beginTransition(let monitor, _) = raise else { return }
        let (covered, teleport) = Engine.reduce(state, .coverOnScreen(monitor))
        #expect(covered.motion.isCovered(on: monitor))
        #expect(!covered.motion.mayPlace(on: monitor), "the pin has not come forward yet")
        #expect(!EngineFix.hasEffect(teleport) { if case .setFrame = $0 { return true } else { return false } })

        let (moved, fx) = Engine.reduce(covered, .focusConfirmed(WindowId(3)))
        #expect(moved.motion.mayPlace(on: monitor))
        #expect(EngineFix.hasEffect(fx) { if case .setFrame = $0 { return true } else { return false } })
    }

    @Test func theFocusTheCommandAskedForIsHeldBackAndThenPaid() {
        let start = Self.overlapping()
        let (s, command) = EngineFix.run(start, [.command(.focus(.left))])
        #expect(Self.focuses(command).isEmpty, "focus must not go out while the pin is coming forward")
        #expect(s.owedFocus[MonitorId(1)] == .window(WindowId(1)))
        #expect(s.world.focusedWindow == WindowId(1), "the core already believes the focus moved")

        let settled = EngineFix.settle(s, command)
        #expect(settled.owedFocus.isEmpty)
    }

    /// The fence's activation landing after the sink would leave the keyboard on the pin.
    @Test func focusOnNothingIsHeldBackAndThenPaid() {
        let (s, command) = EngineFix.run(Self.overlapping(),
                                         [.command(.focusWorkspace(.name(WorkspaceName("2")!)))])
        #expect(s.world.focusedWindow == nil)
        #expect(!command.contains(.focusNothing(MonitorId(1))), "nothing went out ahead of the pin")
        #expect(s.owedFocus[MonitorId(1)] == .nothing)

        let (after, paid) = Engine.reduce(s, .holdTimeout(MonitorId(1)))
        #expect(after.owedFocus.isEmpty)
        #expect(paid.contains(.focusNothing(MonitorId(1))))
    }

    @Test func aDebtOfNothingIsDroppedOnceAWindowHasFocus() {
        var (s, _) = EngineFix.run(Self.overlapping(),
                                   [.command(.focusWorkspace(.name(WorkspaceName("2")!)))])
        #expect(s.owedFocus[MonitorId(1)] == .nothing)
        s.world.setFocus(WindowId(3))

        let (after, paid) = Engine.reduce(s, .holdTimeout(MonitorId(1)))
        #expect(after.owedFocus.isEmpty)
        #expect(!paid.contains(.focusNothing(MonitorId(1))))
    }

    @Test func aTimedOutCoverStillPaysTheFocusItOwes() {
        let start = Self.overlapping()
        let (s, _) = EngineFix.run(start, [.command(.focus(.left))])
        #expect(s.owedFocus[MonitorId(1)] == .window(WindowId(1)))
        let (after, fx) = Engine.reduce(s, .holdTimeout(MonitorId(1)))
        #expect(after.owedFocus.isEmpty)
        #expect(Self.focuses(fx) == [WindowId(1)])
    }

    /// A late poll must not re-teleport or clear a landing wait still open.
    @Test func aDuplicateConfirmationChangesNothing() {
        let start = Self.overlapping()
        let (s, command) = EngineFix.run(start, [.command(.focus(.left))])
        let settled = EngineFix.settle(s, command)
        let (after, fx) = Engine.reduce(settled, .focusConfirmed(WindowId(3)))
        #expect(fx.isEmpty)
        #expect(after.motion.isTransitioning == settled.motion.isTransitioning)
    }
}

extension EnginePinGateTests {

    /// A 20% pin beside two 50% columns, each its own app: 2 × 50% of the nominal area overhangs the 80%
    /// the pin leaves.
    static func overhanging() -> State {
        let cfg = Config(widthPresets: PresetCycle([.proportion(0.5)]))
        var s = EngineFix.booted(config: cfg)
        for raw in 1...3 {
            let (next, fx) = Engine.reduce(s, .windowCreated(
                EngineFix.snapshot(UInt64(raw), bundle: "com.test.app\(raw)")))
            s = EngineFix.settle(next, fx)
        }
        s.world.setFocus(WindowId(3))
        let (pinned, pfx) = Engine.reduce(s, .command(.pin(.left)))
        var st = EngineFix.settle(pinned, pfx)
        st.world.setPinWidth(WindowId(3), preset: 0, override: .proportion(0.2))
        let (folded, ffx) = Engine.reduce(st, .configChanged(st.config))
        return EngineFix.settle(folded, ffx)
    }

    @Test func aColumnScrollingIntoTheBandEndsUpUnderThePin() {
        var st = Self.overhanging()
        let pin = try! #require(st.metrics()?.pinFrame(.left))
        for command in [Command.focusPinned, .focus(.left)] {
            let (next, fx) = Engine.reduce(st, .command(command))
            st = EngineFix.settle(next, fx)
        }

        let (moved, fx) = Engine.reduce(st, .command(.focus(.right)))
        #expect(Self.requests(fx) == [WindowId(3)])
        #expect(Self.focuses(fx).isEmpty)
        #expect(moved.owedFocus[MonitorId(1)] == .window(WindowId(2)))

        let settled = EngineFix.settle(moved, fx)
        let over = try! #require(settled.world.windows[WindowId(1)]?.frame)
        #expect(pin.intersection(over) != nil, "nothing overhangs, so this tests nothing")
        #expect(StackOrder(settled.world).isInFront(WindowId(3), of: WindowId(1)),
                "the pin was buried by the column that scrolled behind it")
        #expect(settled.world.focusedWindow == WindowId(2), "the focus the command asked for was not paid")
    }

    @Test func theAskNamesTheWindowAboutToCrossTheBand() {
        let st = Self.atTheNearEnd()
        let band = try! #require(st.metrics()?.pinFrame(.left))
        let near = try! #require(st.world.windows[WindowId(1)]?.frame)
        #expect(band.intersection(near) == nil, "already in the band, so this tests nothing")

        let (_, fx) = Engine.reduce(st, .command(.focus(.right)))
        let asked = fx.compactMap { effect -> Set<WindowId>? in
            if case .confirmFocus(WindowId(3), let over, _) = effect { return over } else { return nil }
        }
        #expect(asked == [[WindowId(1)]])
    }

    @Test func aPinReleasedMidFenceDoesNotWedgeTheTeleport() {
        let start = Self.overlapping()
        let (gated, command) = EngineFix.run(start, [.command(.focus(.left))])
        #expect(!gated.motion.isPinCleared(on: MonitorId(1)))

        var released = gated
        released.world.clearPin(WindowId(3))
        let (after, _) = Engine.reduce(released, .focusConfirmed(WindowId(3)))
        #expect(after.motion.isPinCleared(on: MonitorId(1)))
        #expect(EngineFix.settle(after, command).motion.isTransitioning == false)
    }
}

extension EnginePinGateTests {

    /// Up to the fence's release: nothing lands, so windows crossing the band are still in flight.
    static func confirmed(_ start: State, _ effects: [Effect]) -> State {
        var s = start
        var queue = effects
        for _ in 0..<50 {
            var feedback: [Event] = []
            for effect in queue {
                switch effect {
                case .capture(_, let w, _): feedback.append(.captureReady(w))
                case .beginTransition(let m, _): feedback.append(.coverOnScreen(m))
                case .confirmFocus(let w, _, _):
                    feedback.append(.focusChanged(w, origin: .ours))
                    feedback.append(.focusConfirmed(w))
                default: continue
                }
            }
            guard !feedback.isEmpty else { return s }
            queue = []
            for event in feedback {
                let (next, out) = Engine.reduce(s, event)
                s = next
                queue += out
            }
        }
        return s
    }

    static func atTheNearEnd() -> State {
        var s = Self.overhanging()
        for command in [Command.focusPinned, Command.focus(.left)] {
            let (next, fx) = Engine.reduce(s, .command(command))
            s = EngineFix.settle(next, fx)
        }
        return s
    }

    @Test func theFencesOwnWriteDoesNotMoveTheUsersFocus() {
        let (gated, fx) = Engine.reduce(Self.atTheNearEnd(), .command(.focus(.right)))
        #expect(Self.requests(fx) == [WindowId(3)])

        let (echoed, out) = Engine.reduce(gated, .focusChanged(WindowId(3), origin: .ours))
        #expect(out.isEmpty)
        #expect(echoed.world.focusedWindow == WindowId(2), "the user is where the command put them")
        #expect(echoed.owedFocus[MonitorId(1)] == .window(WindowId(2)))
        // The activation is still recorded — a float behind the pin is buried by it either way.
        #expect(StackOrder(echoed.world).isInFront(WindowId(3), of: WindowId(1)))
    }

    /// A held keybind's repeats land here.
    @Test func aCommandDuringTheGateActsOnTheStripAndNotThePin() {
        let (gated, _) = Engine.reduce(Self.atTheNearEnd(), .command(.focus(.right)))
        let (echoed, _) = Engine.reduce(gated, .focusChanged(WindowId(3), origin: .ours))

        let (again, _) = Engine.reduce(echoed, .command(.focus(.left)))
        #expect(again.world.focusedWindow == WindowId(1), "the press moved a column, not nowhere")

        let (pinned, _) = Engine.reduce(echoed, .command(.focusPinned))
        #expect(pinned.world.focusedWindow == WindowId(3), "the toggle went to the pin, not back")
    }

    @Test func theOwedFocusIsRecordedAsActivatedAfterThePin() {
        let (gated, fx) = Engine.reduce(Self.atTheNearEnd(), .command(.focus(.right)))
        let settled = EngineFix.settle(gated, fx)
        #expect(settled.owedFocus.isEmpty)
        #expect(StackOrder(settled.world).isInFront(WindowId(2), of: WindowId(3)),
                "the focus the command asked for ended up above the pin")
    }

    @Test func aGateHoldsOnlyItsOwnDisplaysFocus() {
        var s = EngineFix.booted(config: Self.config)
        let (wide, _) = Engine.reduce(s, .screensChanged([
            MonitorInfo(id: MonitorId(1), frame: EngineFix.displayFrame),
            MonitorInfo(id: MonitorId(2), frame: Rect(x: 1000, y: 0, width: 1000, height: 800))]))
        s = wide
        for raw in 1...3 {
            let (next, fx) = Engine.reduce(s, .windowCreated(EngineFix.snapshot(UInt64(raw))))
            s = EngineFix.settle(next, fx)
        }
        let (across, xfx) = Engine.reduce(s, .command(.focusMonitor(.direction(.right))))
        s = EngineFix.settle(across, xfx)
        let (made, cfx) = Engine.reduce(s, .windowCreated(EngineFix.snapshot(4)))
        s = EngineFix.settle(made, cfx)
        let (home, hfx) = Engine.reduce(s, .command(.focusMonitor(.direction(.left))))
        s = EngineFix.settle(home, hfx)

        s.world.setFocus(WindowId(3))
        let (pinned, pfx) = Engine.reduce(s, .command(.pin(.left)))
        s = EngineFix.settle(pinned, pfx)
        s.world.setFocus(WindowId(2))
        let (drifted, _) = Engine.reduce(s, .windowFrameChanged(
            WindowId(2), Rect(x: 100, y: 0, width: 500, height: 800)))
        let (gated, _) = Engine.reduce(drifted, .command(.focus(.left)))
        let owed = try! #require(gated.owedFocus[MonitorId(1)])

        let (jumped, fx) = Engine.reduce(gated, .command(.focusMonitor(.direction(.right))))
        #expect(Self.focuses(fx) == [WindowId(4)], "the other display's focus is not this gate's")
        #expect(jumped.owedFocus[MonitorId(1)] == owed, "and it did not overwrite the debt owed here")
    }

    @Test func aFocusArrivingWhileAWindowStillCrossesTheBandWaitsToo() {
        let (gated, fx) = Engine.reduce(Self.atTheNearEnd(), .command(.focus(.right)))
        let s = Self.confirmed(gated, fx)
        #expect(s.motion.isPinCleared(on: MonitorId(1)))
        #expect(!s.motion.pinClearance(on: MonitorId(1)).isEmpty, "still in flight over the band")

        // `focus-pinned` opens no transition, so nothing re-arms the gate on its behalf.
        let (asked, out) = Engine.reduce(s, .command(.focusPinned))
        #expect(Self.focuses(out).isEmpty)
        #expect(asked.owedFocus[MonitorId(1)] == .window(WindowId(3)), "the newer intent is what is owed")
    }

    @Test func aDepartedDisplayDoesNotLeaveItsCoverShapeBehind() {
        var (s, _) = EnginePinCoverTests.pinnedWorld()
        s.world.setFocus(WindowId(2))
        let (open, fx) = Engine.reduce(s, .command(.focus(.left)))
        let covered = Self.confirmed(open, fx)
        #expect(covered.coverClearing[MonitorId(1)] != nil)

        let (gone, _) = Engine.reduce(covered, .screensChanged([]))
        #expect(gone.coverClearing.isEmpty, "the shape went with the display")

        let (backAgain, bfx) = Engine.reduce(gone, .screensChanged([
            MonitorInfo(id: MonitorId(1), frame: EngineFix.displayFrame)]))
        let back = EngineFix.settle(backAgain, bfx)
        #expect(back.coverClearing.isEmpty)

        let (again, afx) = Engine.reduce(back, .command(.focus(.right)))
        let (after, emitted) = EnginePinCoverTests.raised(again, afx)
        #expect(after.motion.hasLayers(on: MonitorId(1)), "the scroll has to raise a cover to be a test")
        #expect(!EnginePinCoverTests.clearings(emitted).isEmpty,
                "the returning display's cover is cut back out")
    }
}
