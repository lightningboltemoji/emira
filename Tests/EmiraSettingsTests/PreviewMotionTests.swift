import Testing
import EmiraCore
import EmiraMotion
@testable import EmiraSettings

@Suite struct PreviewMotionTests {

    /// One spring everywhere, for the tests about the machinery rather than about which spring drives
    /// what.
    static func uniform(_ spring: SpringParams) -> PreviewSprings {
        PreviewSprings(scroll: spring, resize: spring, movement: spring, glide: spring)
    }

    static let workingArea = PreviewModelTests.workingArea

    static func state(columnGap: Double, scene: Scene = Scenes.threeColumns,
                      widths: PresetCycle? = nil) -> PreviewState {
        var config = Config()
        config.columnGap = columnGap
        if let widths { config.widthPresets = widths }
        return PreviewModel.state(of: scene, config: config, workingArea: workingArea)
    }

    /// For the tests about which spring drives what: a proportion is a share of the gap as well as the
    /// extent, so under one a gap change is a resize too.
    static let pinned = PresetCycle([.fixed(500)])

    static let third = Scenes.threeColumns.columns[2].windows[0].id

    @Test func aSnapLeavesNothingInFlight() {
        var motion = PreviewMotion()
        motion.snap(to: Self.state(columnGap: 8))

        #expect(motion.windows.isEmpty)
        #expect(motion.isSettled())
        // A preview that sprang into place on being opened would be animating the act of opening.
        let frames = motion.frames(of: Self.state(columnGap: 8))
        #expect(frames[Self.third] == Self.state(columnGap: 8).frames[Self.third])
    }

    @Test func aRetargetSeedsTheDisplacementItJustLost() throws {
        var motion = PreviewMotion()
        motion.snap(to: Self.state(columnGap: 8))
        motion.retarget(to: Self.state(columnGap: 18), springs: Self.uniform(.smooth))

        // The first frame reproduces the old layout exactly, so there is no pop at the raise.
        let drawn = motion.frames(of: Self.state(columnGap: 18))
        let before = try #require(Self.state(columnGap: 8).frames[Self.third])
        let shown = try #require(drawn[Self.third])
        #expect(abs(shown.minX - before.minX) < 1e-9)
    }

    @Test func aRetargetMidFlightKeepsTheVelocityAlreadyBuilt() throws {
        var motion = PreviewMotion()
        motion.snap(to: Self.state(columnGap: 8))
        motion.retarget(to: Self.state(columnGap: 18), springs: Self.uniform(.smooth))
        motion.advance(by: 0.05)

        let travelling = try #require(motion.windows[Self.third]).x.velocity
        #expect(travelling != 0)

        motion.retarget(to: Self.state(columnGap: 28), springs: Self.uniform(.smooth))
        let after = try #require(motion.windows[Self.third]).x.velocity

        #expect(after == travelling)
    }

    @Test func retargetingToTheSameArrangementChangesNothing() {
        // The frame loop leans on this: it retargets every frame so that a beat firing since the last
        // one travels rather than cuts, which is only free if an unchanged arrangement is a no-op.
        var motion = PreviewMotion()
        motion.snap(to: Self.state(columnGap: 8))
        motion.retarget(to: Self.state(columnGap: 8), springs: Self.uniform(.smooth))
        #expect(motion.windows.isEmpty)

        motion.retarget(to: Self.state(columnGap: 18), springs: Self.uniform(.smooth))
        motion.advance(by: 0.05)
        let travelling = motion

        motion.retarget(to: Self.state(columnGap: 18), springs: Self.uniform(.smooth))
        #expect(motion == travelling)
    }

    @Test func everythingSettles() {
        var motion = PreviewMotion()
        motion.snap(to: Self.state(columnGap: 8))
        motion.retarget(to: Self.state(columnGap: 40), springs: Self.uniform(.smooth))
        #expect(!motion.isSettled())

        for _ in 0..<600 { motion.advance(by: 1.0 / 120.0) }

        #expect(motion.isSettled())
        let target = Self.state(columnGap: 40)
        let drawn = motion.frames(of: target)
        for (id, frame) in target.frames {
            let shown = drawn[id] ?? .zero
            #expect(abs(shown.minX - frame.minX) < 0.5)
            #expect(abs(shown.width - frame.width) < 0.5)
        }
    }

    @Test func pruningDropsWhatHasArrived() {
        var motion = PreviewMotion()
        motion.snap(to: Self.state(columnGap: 8))
        motion.retarget(to: Self.state(columnGap: 40), springs: Self.uniform(.smooth))
        #expect(!motion.windows.isEmpty)

        for _ in 0..<600 { motion.advance(by: 1.0 / 120.0) }
        motion.prune()

        // A long-running take must not accumulate one entry per window it ever moved.
        #expect(motion.windows.isEmpty)
    }

    @Test func aWindowThatLeftTheSetTakesItsAnimatorWithIt() {
        var motion = PreviewMotion()
        motion.snap(to: Self.state(columnGap: 8))
        motion.retarget(to: Self.state(columnGap: 18), springs: Self.uniform(.smooth))
        #expect(motion.windows[Self.third] != nil)

        // A different set entirely — none of the three columns' ids are in it.
        motion.retarget(to: Self.state(columnGap: 18, scene: Scenes.twoColumns), springs: Self.uniform(.smooth))
        #expect(motion.windows.isEmpty)
    }

    @Test func theSpringComesFromTheDraft() throws {
        func travelled(stiffness: Double) throws -> Double {
            var motion = PreviewMotion()
            motion.snap(to: Self.state(columnGap: 8))
            motion.retarget(to: Self.state(columnGap: 40),
                            springs: Self.uniform(SpringParams(stiffness: stiffness, dampingRatio: 1)))
            motion.advance(by: 0.1)
            return abs(try #require(motion.windows[Self.third]).x.current)
        }

        // Both are displacements decaying to zero, so the stiffer one has less of it left.
        #expect(try travelled(stiffness: 400) < travelled(stiffness: 80))
    }

    // Which spring drives what

    static let split = PreviewSprings(scroll: SpringParams(stiffness: 111, dampingRatio: 1),
                                      resize: SpringParams(stiffness: 222, dampingRatio: 1),
                                      movement: SpringParams(stiffness: 333, dampingRatio: 1),
                                      glide: SpringParams(stiffness: 444, dampingRatio: 1))

    static func played(_ take: Take, from: Double, to: Double,
                       config: Config = Config()) -> PreviewMotion {
        var motion = PreviewMotion()
        motion.snap(to: PreviewModel.state(of: take, at: from, config: config,
                                           workingArea: workingArea))
        motion.retarget(to: PreviewModel.state(of: take, at: to, config: config,
                                               workingArea: workingArea), springs: split)
        return motion
    }

    @Test func aWidthChangingTravelsUnderTheResizeSpring() throws {
        let take = Take(scene: Scenes.threeColumns, beats: [(1, .cycleWidth)], period: 10)
        let motion = Self.played(take, from: 0, to: 2)

        let cycled = try #require(motion.windows[WindowId(2)])
        #expect(cycled.width.params.stiffness == 222)
    }

    @Test func aViewportThatMovedTravelsUnderTheScrollSpring() throws {
        // Two half-width columns fill the strip exactly, so it takes the *third* to scroll it — and then
        // every window shifts by the same amount without changing size.
        var config = Config()
        config.columnGap = 8
        let take = Take(scene: Scenes.fourColumns,
                        beats: [(1, .focus(WindowId(13)))], period: 10)
        let motion = Self.played(take, from: 0, to: 2, config: config)

        let shifted = try #require(motion.windows[WindowId(12)])
        #expect(shifted.x.params.stiffness == 111)
        #expect(shifted.width.current == 0, "nothing resized, so this is a translation")
    }

    @Test func aRearrangementThatDidNotScrollTravelsUnderTheMovementSpring() throws {
        // A gap change slides the later columns along without resizing any of them and without moving
        // the viewport.
        var motion = PreviewMotion()
        motion.snap(to: Self.state(columnGap: 8, widths: Self.pinned))
        let after = Self.state(columnGap: 18, widths: Self.pinned)
        #expect(after.scrollOffset == Self.state(columnGap: 8, widths: Self.pinned).scrollOffset)
        motion.retarget(to: after, springs: Self.split)

        let slid = try #require(motion.windows[Self.third])
        #expect(slid.x.params.stiffness == 333)
    }

    // The mock pointer

    static func pointerState(follows: MouseFollowsFocus, focus: WindowId,
                             hides: Bool = false) -> PreviewState {
        var config = Config()
        config.mouseFollowsFocus = follows
        config.hidesCursor = hides
        return PreviewModel.state(of: Scenes.twoColumns.focusing(focus),
                                  config: config, workingArea: workingArea)
    }

    static func warping(_ follows: MouseFollowsFocus, at t: Double) -> PreviewState {
        var config = Config()
        config.mouseFollowsFocus = follows
        let take = Take(scene: Scenes.twoColumns,
                        beats: [(0.5, .focus(WindowId(22)))], period: 3)
        return PreviewModel.state(of: take, at: t, config: config, workingArea: workingArea)
    }

    @Test func thePointerTravelsOnFocusAndStaysPutWhenItIsOff() throws {
        let before = try #require(Self.warping(.force, at: 0.2).pointer)
        let after = try #require(Self.warping(.force, at: 1.0).pointer)
        #expect(before.x != after.x)

        #expect(try #require(Self.warping(.off, at: 0.2).pointer)
                    == #require(Self.warping(.off, at: 1.0).pointer))
    }

    @Test func aSetAtRestIsNotAFocusChange() throws {
        // Applied as an invariant instead, `follows-focus` would pin the cursor to the focused window
        // through every take that carries one, including a hand on a resize handle.
        let left = Self.pointerState(follows: .force, focus: WindowId(21))
        let right = Self.pointerState(follows: .force, focus: WindowId(22))
        #expect(left.pointer == right.pointer)
    }

    @Test func aCursorNeverDrawnIsNotACursorBeingHidden() throws {
        // With nothing having asked, turning `mouse.hide` on changes nothing at all.
        let shown = Self.pointerState(follows: .force, focus: WindowId(22))
        let on = Self.pointerState(follows: .force, focus: WindowId(22), hides: true)
        #expect(shown.isPointerShown)
        #expect(on.isPointerShown)
        // `hide` is about drawing, not about following — the two settings must stay separable.
        #expect(shown.pointer == on.pointer)
    }

    @Test func askingForTheCursorToGoIsOnlyGrantedWhenTheSettingIsOn() throws {
        let asked = Scenes.barePointer.moving { $0.isHidden = true }
        var off = Config()
        off.hidesCursor = false
        var on = Config()
        on.hidesCursor = true

        #expect(PreviewModel.state(of: asked, config: off,
                                   workingArea: Self.workingArea).isPointerShown)
        #expect(!PreviewModel.state(of: asked, config: on,
                                    workingArea: Self.workingArea).isPointerShown)
    }

    @Test func aSetWithNoPointerHasNone() {
        var config = Config()
        config.mouseFollowsFocus = .force
        let state = PreviewModel.state(of: Scenes.threeColumns, config: config,
                                       workingArea: Self.workingArea)
        #expect(state.pointer == nil)
    }

    @Test func aWarpIsAJumpAndTheSpringsKnowNothingAboutIt() throws {
        // The real `follows-focus` is one `CGWarpMouseCursorPosition`, which is a jump.
        var motion = PreviewMotion()
        motion.snap(to: Self.warping(.force, at: 0.2))
        let after = Self.warping(.force, at: 1.0)
        motion.retarget(to: after, springs: Self.uniform(.smooth))

        // Nothing is in flight on the pointer's account: the two states place the same windows.
        #expect(motion.isSettled())
        let landed = try #require(after.pointer)
        let target = try #require(after.frames[WindowId(22)])
        #expect(abs(landed.x - target.center.x) < 0.5)
    }

    // A scroll's pinch

    static func scrolling(_ config: Config) throws -> (before: PreviewState, after: PreviewState) {
        let take = try #require(Catalog.take(for: "animation.pinch.scroll-depth", config: config))
        func state(_ t: Double) -> PreviewState {
            PreviewModel.state(of: take, at: t, config: config, workingArea: workingArea)
        }
        let beat = try #require(take.beats.map(\.0).first { state($0 - 0.1).scrollOffset
                                                             != state($0 + 0.01).scrollOffset },
                                "no beat in the take scrolls")
        return (state(beat - 0.1), state(beat + 0.01))
    }

    @Test func aScrollPullsTheStripBackAndPopsItHome() throws {
        var config = Config()
        config.pinch.scrollDepth = 40
        let (before, after) = try Self.scrolling(config)
        var motion = PreviewMotion()
        motion.snap(to: before)
        motion.retarget(to: after, springs: PreviewSprings(config))
        #expect(motion.pinch != nil)
        var lowest = 1.0
        for _ in 0..<120 {
            motion.advance(by: 1.0 / 120)
            lowest = min(lowest, motion.scale)
        }
        #expect(lowest < 1 - 0.5 * 2 * 40 * 0.5 / Self.workingArea.width, "it barely pulled back: \(lowest)")
        #expect(motion.isSettled())
        motion.prune()
        #expect(motion.scale == 1)
    }

    @Test func withNoScrollDepthTheMockStaysFlat() throws {
        let (before, after) = try Self.scrolling(Config())
        var motion = PreviewMotion()
        motion.snap(to: before)
        motion.retarget(to: after, springs: PreviewSprings(Config()))
        #expect(motion.pinch == nil)
    }

    /// As on the desktop, a glide aims by another path.
    @Test func aGlideDoesNotPinch() throws {
        var config = HandTravelTests.config()
        config.pinch.scrollDepth = 40
        let hand = try HandTravelTests.swipe(config, at: 1.6)
        let glide = try HandTravelTests.swipe(config, at: 2.0)
        #expect(glide.travel == .glide)
        var motion = PreviewMotion()
        motion.snap(to: hand)
        motion.retarget(to: glide, springs: PreviewSprings(config))
        #expect(motion.pinch == nil)
    }
}
