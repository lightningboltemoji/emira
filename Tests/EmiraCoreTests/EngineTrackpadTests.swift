import Foundation
import Testing
import EmiraMotion
@testable import EmiraCore

// One full-width preset on a 1000×800 display, so the magnet rests are the column edges: 0, 1000, 2000,
// 3000 for four windows. `trackpadGain` is 3, so one unit of pad travel is 3000 points.

@Suite struct EngineTrackpadTests {

    static let monitor = MonitorId(1)
    static let unit = 3000.0

    static func world(_ count: UInt64 = 4, mode: TrackpadScrollMode = .magnet,
                      style: WindowStyle = .slide, cover: CoverMode = .exact, centered: Bool = false,
                      direction: TrackpadScrollDirection = .standard) -> State {
        EngineFix.world(count, config: Config(widthPresets: PresetCycle([.proportion(1.0)]),
                                              centerFocusedColumn: centered,
                                              windowStyle: style,
                                              coverMode: cover,
                                              trackpadScroll: mode,
                                              trackpadScrollDirection: direction))
    }

    /// The strip rests at 3000 with the last window focused.
    static func gesturing(_ start: State) -> (State, [Effect]) {
        var s = start
        var fx: [Effect] = []
        func feed(_ e: Event) { let (n, f) = Engine.reduce(s, e); s = n; fx += f }
        feed(.trackpadScrollBegan)
        for w in s.motion.transition(of: monitor)?.windows ?? [] { feed(.captureReady(w)) }
        feed(.coverOnScreen(monitor))
        return (s, fx)
    }

    static func offset(_ s: State) -> Animator { s.motion.offset(of: monitor) }

    static func focuses(_ fx: [Effect]) -> [WindowId] {
        fx.compactMap { if case .focus(let w) = $0 { return w }; return nil }
    }

    static func placements(_ fx: [Effect]) -> Int {
        fx.filter { if case .setFrame = $0 { return true }; if case .park = $0 { return true }
                    return false }.count
    }

    // The gesture, end to end

    @Test func aMagnetizedDragSettlesOnAColumnEdge() {
        let (open, _) = Self.gesturing(Self.world())
        #expect(open.trackpadScroll == .dragging(Self.monitor))
        #expect(open.motion.isCovered(on: Self.monitor))
        #expect(Self.offset(open).current == 3000)

        let (dragged, drag) = EngineFix.run(open, [.trackpadScrolled(by: -0.1),
                                                   .trackpadScrolled(by: -0.1)])
        #expect(Self.offset(dragged).current == 2400)
        #expect(Self.offset(dragged).target == 2400)
        #expect(Self.offset(dragged).velocity == 0)
        // No teleport per sample: the reals stay where the opening pass put them.
        #expect(Self.placements(drag) == 0)

        let (lifted, _) = Engine.reduce(dragged, .trackpadScrollEnded(velocity: 0))
        #expect(lifted.trackpadScroll == .idle)
        #expect(Self.offset(lifted).target == 2000)      // the nearer of {2000, 3000} to 2400
        #expect(lifted.motion.isTransitioning(on: Self.monitor))
    }

    @Test func theLiftIsTheOnlySessionOpened() {
        let (open, _) = Self.gesturing(Self.world())
        let (dragged, _) = EngineFix.run(open, (0..<8).map { _ in .trackpadScrolled(by: -0.05) })
        #expect(dragged.motion.transitioningMonitors == [Self.monitor])
        let (lifted, _) = Engine.reduce(dragged, .trackpadScrollEnded(velocity: 0))
        #expect(lifted.motion.transitioningMonitors == [Self.monitor])
        let (settled, _) = EngineFix.drive(lifted)
        #expect(!settled.motion.isTransitioning)
        #expect(Self.offset(settled).current == 2000)
    }

    @Test func freeRestsWhereTheMomentumRunsOut() {
        let (open, _) = Self.gesturing(Self.world(mode: .free))
        let (dragged, _) = Engine.reduce(open, .trackpadScrolled(by: -0.2))
        #expect(Self.offset(dragged).current == 2400)

        // ω = 10 on the default glide spring, so the throw is `v/ω` — half a pad per second is
        // −1500 pt/s, and 150 points of coast.
        let (lifted, _) = Engine.reduce(dragged, .trackpadScrollEnded(velocity: -0.5))
        #expect(Self.offset(lifted).target == 2250)
        #expect(Self.offset(lifted).velocity == -0.5 * Self.unit)
    }

    @Test func aFlickOffTheEndOfTheStripIsClamped() {
        let (open, _) = Self.gesturing(Self.world(mode: .free))
        let (dragged, _) = Engine.reduce(open, .trackpadScrolled(by: -0.2))
        // Ten pads a second would throw 3000 points past the origin.
        let (lifted, _) = Engine.reduce(dragged, .trackpadScrollEnded(velocity: -10))
        #expect(Self.offset(lifted).target == 0)

        let (settled, _) = EngineFix.drive(lifted)
        #expect(!settled.motion.isTransitioning)
        #expect(settled.trackpadScroll == .idle)
        #expect(Self.offset(settled).current == 0)
    }

    @Test func theDragItselfCannotLookPastEitherEnd() {
        let (open, _) = Self.gesturing(Self.world(mode: .free))
        let (dragged, _) = EngineFix.run(open, [.trackpadScrolled(by: -2),      // 6000 pt of travel
                                                .trackpadScrolled(by: +5)])
        #expect(Self.offset(dragged).current == 3000)      // maxOffset, not 9000
    }

    // What holds the cover up

    @Test func aCoverAHandIsStillOnNeverCloses() {
        let (open, _) = Self.gesturing(Self.world())
        var (s, _) = Engine.reduce(open, .trackpadScrolled(by: -0.2))
        // With every real landed and a driven viewport settled, only the hand holds this cover up.
        for w in s.motion.transition(of: Self.monitor)?.awaitingLanding ?? [] {
            s = Engine.reduce(s, .axLanded(w)).0
        }
        for _ in 0..<200 { s = Engine.reduce(s, .tick(dt: 1.0 / 120)).0 }
        #expect(s.motion.isCovered(on: Self.monitor))
        #expect(s.trackpadScroll == .dragging(Self.monitor))

        let (settled, _) = EngineFix.drive(Engine.reduce(s, .trackpadScrollEnded(velocity: 0)).0)
        #expect(!settled.motion.isTransitioning)
    }

    @Test func aPausedFingerStillGetsItsFrameBlitted() {
        let (open, _) = Self.gesturing(Self.world())
        let (dragged, _) = Engine.reduce(open, .trackpadScrolled(by: -0.2))
        let (_, fx) = Engine.reduce(dragged, .tick(dt: 1.0 / 120))
        // `isSettled` calls a driven viewport done, which is the one reading of it that would leave the
        // frame the drain just wrote unpainted.
        #expect(fx.contains { if case .setLayerFrame = $0 { return true }; return false })
    }

    // Every other way a session can end

    @Test func aCommandMidGestureTakesTheViewportAndDropsTheLatch() {
        let (open, _) = Self.gesturing(Self.world())
        let (dragged, _) = Engine.reduce(open, .trackpadScrolled(by: -0.2))
        #expect(Self.offset(dragged).current == 2400)

        let (commanded, _) = Engine.reduce(dragged, .command(.focus(.left)))
        #expect(commanded.trackpadScroll == .idle)
        #expect(Self.offset(commanded).target != 2400)

        let aimed = Self.offset(commanded).target
        let (after, fx) = EngineFix.run(commanded, [.trackpadScrolled(by: -0.5),
                                                    .trackpadScrollEnded(velocity: -2)])
        #expect(Self.offset(after).target == aimed)
        #expect(fx.isEmpty)
    }

    @Test func aReconfigurationDropsTheLatchWithTheSession() {
        let (open, _) = Self.gesturing(Self.world())
        let (dragged, _) = Engine.reduce(open, .trackpadScrolled(by: -0.2))

        let moved = MonitorInfo(id: Self.monitor, frame: Rect(x: 0, y: 0, width: 1200, height: 800))
        let (after, fx) = Engine.reduce(dragged, .screensChanged([moved]))
        #expect(after.trackpadScroll == .idle)
        #expect(!after.motion.isTransitioning)
        #expect(Self.placements(fx) > 0)

        let (later, tail) = Engine.reduce(after, .trackpadScrolled(by: -0.5))
        #expect(Self.offset(later).current == Self.offset(after).current)
        #expect(tail.isEmpty)
    }

    @Test func aCoverThatCouldNotBeMadeDropsTheLatchWithTheSession() {
        // Still capturing, so the abort path; the offset accumulates through the capture head regardless,
        // which leaves something to re-place.
        let (began, _) = Engine.reduce(Self.world(), .trackpadScrollBegan)
        #expect(began.trackpadScroll == .dragging(Self.monitor))
        let (dragged, _) = Engine.reduce(began, .trackpadScrolled(by: -0.2))
        #expect(Self.offset(dragged).current == 2400)

        let (after, fx) = Engine.reduce(dragged, .coverUnavailable(Self.monitor))
        #expect(after.trackpadScroll == .idle)
        #expect(!after.motion.isTransitioning)
        // No pixels to hide a write, so the desktop is put where the fingers left it, in the open.
        #expect(Self.placements(fx) > 0)

        let (later, tail) = Engine.reduce(after, .trackpadScrolled(by: -0.5))
        #expect(Self.offset(later).current == Self.offset(after).current)
        #expect(tail.isEmpty)
    }

    @Test func aHoldTimeoutDropsTheLatchToo() {
        let (open, _) = Self.gesturing(Self.world())
        let (dragged, _) = Engine.reduce(open, .trackpadScrolled(by: -0.2))
        let (after, _) = Engine.reduce(dragged, .holdTimeout(Self.monitor))
        #expect(after.trackpadScroll == .idle)
        #expect(!after.motion.isTransitioning)
    }

    // Focus follows on settle, and only when it has to

    @Test func focusStaysPutWhenItsColumnIsStillOnScreen() {
        let (open, _) = Self.gesturing(Self.world())
        let focused = open.world.focusedWindow
        // A nudge the magnet takes straight back to the edge it came from.
        let (dragged, _) = Engine.reduce(open, .trackpadScrolled(by: -0.05))
        let (lifted, fx) = Engine.reduce(dragged, .trackpadScrollEnded(velocity: 0))
        #expect(Self.offset(lifted).target == 3000)
        #expect(Self.focuses(fx).isEmpty)
        #expect(lifted.world.focusedWindow == focused)
    }

    @Test func scrollingAwayTakesFocusToTheMostCentralColumn() {
        let (open, _) = Self.gesturing(Self.world())
        // Down to 900, which the magnet takes to 1000 — the second column's own edge.
        let (dragged, _) = Engine.reduce(open, .trackpadScrolled(by: -0.7))
        #expect(Self.offset(dragged).current == 900)

        let (lifted, fx) = Engine.reduce(dragged, .trackpadScrollEnded(velocity: 0))
        #expect(Self.offset(lifted).target == 1000)
        #expect(Self.focuses(fx) == [WindowId(2)])
        #expect(lifted.world.focusedWindow == WindowId(2))
    }

    /// A magnetized rest isn't a minimal reveal, so the echo of its own `.focus` must not re-derive one.
    @Test func theSettlesOwnFocusEchoDoesNotUndoTheMagnet() {
        let (open, _) = Self.gesturing(Self.world())
        let (dragged, _) = Engine.reduce(open, .trackpadScrolled(by: -0.7))
        let (lifted, _) = Engine.reduce(dragged, .trackpadScrollEnded(velocity: 0))
        #expect(Self.offset(lifted).target == 1000)

        let (echoed, fx) = Engine.reduce(lifted, .focusChanged(WindowId(2), origin: .ours))
        #expect(Self.offset(echoed).target == 1000)
        #expect(!fx.contains { if case .capture = $0 { return true }; return false })
        let (settled, _) = EngineFix.drive(echoed)
        #expect(Self.offset(settled).current == 1000)
    }

    // Modes and refusals

    /// The lift is a window trip. A flick lands where it would have coasted to, at once.
    @Test func snapLandsTheLiftWhereTheFlickWouldHaveCoasted() {
        let (open, _) = Self.gesturing(Self.world(mode: .free, style: .snap))
        let (dragged, _) = Engine.reduce(open, .trackpadScrolled(by: -0.2))
        #expect(Self.offset(dragged).current == 2400)
        // −2 sweeps a second is 6000 pt/s, and the glide's ω is 10: 600 pt further on.
        let (lifted, _) = Engine.reduce(dragged, .trackpadScrollEnded(velocity: -2))
        #expect(EngineFix.approxScalar(Self.offset(lifted).target, 1800))
        #expect(EngineFix.approxScalar(Self.offset(lifted).current, 1800))
        #expect(Self.offset(lifted).velocity == 0)

        let (slid, _) = Engine.reduce(Engine.reduce(Self.gesturing(Self.world(mode: .free)).0,
                                                    .trackpadScrolled(by: -0.2)).0,
                                      .trackpadScrollEnded(velocity: -2))
        #expect(EngineFix.approxScalar(Self.offset(slid).target, 1800), "the same rest either way")
        #expect(Self.offset(slid).current == 2400)
    }

    @Test func snapLandsAMagnetOnTheColumnTheFlickChose() {
        let (open, _) = Self.gesturing(Self.world(mode: .magnet, style: .snap))
        let (dragged, _) = Engine.reduce(open, .trackpadScrolled(by: -0.2))
        let (lifted, _) = Engine.reduce(dragged, .trackpadScrollEnded(velocity: -2))
        #expect(Self.offset(lifted).current == 2000)
        #expect(Self.offset(lifted).target == 2000)
    }

    @Test func snapStillTracksTheFingersUnderTheCover() {
        let (open, _) = Self.gesturing(Self.world(mode: .magnet, style: .snap))
        let (dragged, fx) = Engine.reduce(open, .trackpadScrolled(by: -0.1))
        #expect(Self.offset(dragged).current == 2700)
        #expect(Self.placements(fx) == 0)
    }

    /// The reducer's own refusal; `applyEnvironment` also clamps the setting.
    @Test func withNoCoverToRunUnderTheGestureIsRefused() {
        let (s, fx) = Engine.reduce(Self.world(cover: .off), .trackpadScrollBegan)
        #expect(s.trackpadScroll == .idle)
        #expect(fx.isEmpty)
    }

    @Test func withTheSettingOffNothingLatches() {
        let (s, fx) = Engine.reduce(Self.world(mode: .off), .trackpadScrollBegan)
        #expect(s.trackpadScroll == .idle)
        #expect(fx.isEmpty)
    }

    @Test func aSecondBeginWhileAHandIsDownChangesNothing() {
        let (open, _) = Self.gesturing(Self.world())
        let (again, fx) = Engine.reduce(open, .trackpadScrollBegan)
        #expect(again.trackpadScroll == .dragging(Self.monitor))
        #expect(fx.isEmpty)
    }

    @Test func aLiftWithNoHandOnItIsInert() {
        let s = Self.world()
        let (after, fx) = Engine.reduce(s, .trackpadScrollEnded(velocity: -3))
        #expect(Self.offset(after).target == Self.offset(s).target)
        #expect(fx.isEmpty)
    }

    // Which way a swipe carries the strip

    /// `standard`: the viewport follows the fingers. `natural`: the content does.
    @Test func naturalReversesTheDrag() {
        let (standard, _) = Self.gesturing(Self.world(mode: .free))
        let (draggedRight, _) = Engine.reduce(standard, .trackpadScrolled(by: +0.1))
        #expect(Self.offset(draggedRight).current == 3000)      // already at maxOffset; it tried to go up

        let (natural, _) = Self.gesturing(Self.world(mode: .free, direction: .natural))
        let (draggedLeft, _) = Engine.reduce(natural, .trackpadScrolled(by: +0.1))
        #expect(Self.offset(draggedLeft).current == 2700)
    }

    @Test func naturalReversesTheProjectionWithIt() {
        let (open, _) = Self.gesturing(Self.world(mode: .free, direction: .natural))
        let (dragged, _) = Engine.reduce(open, .trackpadScrolled(by: +0.2))
        #expect(Self.offset(dragged).current == 2400)

        // ω = 10, so +0.5 of a pad per second throws 150 points — *backwards* down the strip.
        let (lifted, _) = Engine.reduce(dragged, .trackpadScrollEnded(velocity: +0.5))
        #expect(Self.offset(lifted).target == 2250)
        #expect(Self.offset(lifted).velocity == -0.5 * Self.unit)
    }

    @Test func naturalPicksTheMagnetEdgeOnTheOtherSide() {
        let (open, _) = Self.gesturing(Self.world(direction: .natural))
        let (dragged, _) = Engine.reduce(open, .trackpadScrolled(by: +0.7))
        #expect(Self.offset(dragged).current == 900)

        let (lifted, fx) = Engine.reduce(dragged, .trackpadScrollEnded(velocity: 0))
        #expect(Self.offset(lifted).target == 1000)
        #expect(Self.focuses(fx) == [WindowId(2)])
    }

    @Test func standardIsTheDefaultAndTheSignIsTheWholeSetting() {
        #expect(Config().trackpadScrollDirection == .standard)
        #expect(TrackpadScrollDirection.standard.sign == 1)
        #expect(TrackpadScrollDirection.natural.sign == -1)
    }

    @Test func centeringMagnetizesOntoColumnCentresInstead() {
        let (open, _) = Self.gesturing(Self.world(centered: true))
        let (dragged, _) = Engine.reduce(open, .trackpadScrolled(by: -0.2))
        let (lifted, _) = Engine.reduce(dragged, .trackpadScrollEnded(velocity: 0))
        // A full-width column centres at its own left edge, so the candidates are still 0…3000.
        #expect(Self.offset(lifted).target == 2000)
    }
}
