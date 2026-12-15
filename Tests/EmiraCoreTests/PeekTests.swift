import Foundation
import Testing
@testable import EmiraCore

@Suite struct PeekTests {

    static let left = MonitorId(1), right = MonitorId(2)
    static let leftFrame = Rect(x: 0, y: 0, width: 1000, height: 800)
    static let rightFrame = Rect(x: 1000, y: 0, width: 1200, height: 900)
    static let wide = EngineFix.laddered(Config(widthPresets: PresetCycle([.proportion(0.7)])))

    static func desktop(_ count: UInt64, config: Config = wide, alone: Bool = false) -> State {
        var s = State(config: config)
        let displays = alone ? [MonitorInfo(id: left, frame: leftFrame)]
            : [MonitorInfo(id: left, frame: leftFrame), MonitorInfo(id: right, frame: rightFrame)]
        (s, _) = Engine.reduce(s, .screensChanged(displays))
        for raw in 1...count {
            let (next, fx) = Engine.reduce(s, .windowCreated(EngineFix.snapshot(raw)))
            s = EngineFix.settle(next, fx)
        }
        return s
    }

    /// The first of two 0.7-wide columns framed, so the second stands 300 on the left display and 400 on
    /// the right.
    static func peeking(config: Config = wide) -> State {
        let s = desktop(2, config: config)
        let (next, fx) = Engine.reduce(s, .command(.focus(.left)))
        return EngineFix.settle(next, fx)
    }

    static let peeker = WindowId(2)

    // What the window server draws where

    @Test func aDisplayDrawsAWindowItHoldsMoreOfThanAnyOther() {
        let here = Neighbourhood(frame: Self.leftFrame, others: [Self.rightFrame])
        #expect(here.draws(Rect(x: 600, y: 0, width: 700, height: 800)), "400 here, 300 there")
        #expect(!here.draws(Rect(x: 700, y: 0, width: 700, height: 800)), "300 here, 400 there")
        #expect(!here.draws(Rect(x: 650, y: 0, width: 700, height: 800)),
                "a tie is macOS's to break, so it is not counted as drawn here")
        #expect(here.draws(Rect(x: -400, y: 0, width: 700, height: 800)),
                "past an edge with nothing beyond, the window is drawn here, cut at the edge")
        #expect(Neighbourhood(frame: Self.leftFrame, others: [Self.leftFrame]).draws(
            Rect(x: 700, y: 0, width: 700, height: 800)), "a mirror is this display, not a neighbour")
    }

    /// Area, not width and not the centre: a window whose centre sits over the shorter display can
    /// still hold more of itself on the taller one.
    @Test func theDrawingDisplayIsTheLargestShareOfTheWindow() {
        var world = World()
        world.setMonitors([MonitorInfo(id: Self.left, frame: Self.leftFrame),
                           MonitorInfo(id: Self.right, frame: Rect(x: 1000, y: 0, width: 1200, height: 300))])
        // 250 wide on the left at the full 400 height, 150 wide on the right but only 300 of it tall.
        let window = Rect(x: 750, y: 0, width: 400, height: 400)
        #expect(world.monitor(drawing: window) == Self.left)
        #expect(world.monitor(drawing: Rect(x: 950, y: 0, width: 400, height: 200)) == Self.right)
        #expect(world.monitor(drawing: Rect(x: 5000, y: 0, width: 10, height: 10)) == nil)
    }

    // The placement pass

    @Test func aColumnHangingMostlyOverTheNeighbourIsParkedAndPeeks() {
        let s = Self.peeking()
        let peek = try! #require(s.world.peeks[Self.peeker])
        #expect(peek.monitor == Self.left)
        #expect(peek.frame.minX < Self.leftFrame.maxX && peek.frame.maxX > Self.leftFrame.maxX)
        #expect(!Neighbourhood(frame: Self.leftFrame, others: [Self.rightFrame]).draws(peek.frame))
        #expect(!s.world.placedOnScreen.contains(Self.peeker), "the real window is not on the glass…")
        #expect(s.world.parkedSlots[Self.peeker] != nil, "…it is in the lot…")
        #expect(s.world.isOnScreen(Self.peeker), "…and the user can still see its column")
        #expect(s.peeks == [peek], "and the shell has been told")
    }

    @Test func aColumnHangingMostlyOverItsOwnDisplayIsPlaced() {
        let config = EngineFix.laddered(Config(widthPresets: PresetCycle([.proportion(0.55)])))
        let s = Self.peeking(config: config)
        #expect(s.world.placedOnScreen.contains(Self.peeker))
        #expect(s.world.peeks.isEmpty)
        #expect(s.peeks.isEmpty)
    }

    @Test func aColumnHangingOffADisplayWithNothingBeyondIsPlaced() {
        let s = EngineFix.settle(Engine.reduce(Self.desktop(2, alone: true), .command(.focus(.left))).0)
        #expect(s.world.placedOnScreen.contains(Self.peeker))
        #expect(s.world.peeks.isEmpty)
    }

    @Test func thePointerFindsAPeekWhereItsPictureIs() {
        let s = Self.peeking()
        #expect(s.world.window(at: Point(x: 900, y: 400)) == Self.peeker)
        #expect(s.world.window(at: Point(x: 1100, y: 400)) == nil, "past the display's edge it is not drawn")
        let nub = try! #require(s.world.parkedSlots[Self.peeker])
        #expect(s.world.window(at: Point(x: nub.minX, y: nub.minY + 1)) != Self.peeker)
    }

    @Test func thePeekIsVeiledOnItsOwnDisplay() {
        var config = Self.wide
        config.unfocusedOpacity = 0.5
        let s = Self.peeking(config: config)
        #expect(s.scrimBindings()[Self.left]?.map(\.window) == [Self.peeker])
        #expect(s.scrimBindings()[Self.right] == nil)
    }

    // Leaving a peek

    @Test func clickingAPeekFocusesAndRevealsItsColumn() {
        let s = Self.peeking()
        let (clicked, fx) = Engine.reduce(s, .peekClicked(Self.peeker))
        #expect(fx.contains(.focus(Self.peeker)))
        let settled = EngineFix.settle(clicked, fx)
        #expect(settled.world.focusedWindow == Self.peeker)
        #expect(settled.world.placedOnScreen.contains(Self.peeker))
        #expect(settled.world.peeks.isEmpty && settled.peeks.isEmpty)
    }

    @Test func clickingAPeekOnTheOtherDisplayTakesTheUserThere() {
        var s = Self.peeking()
        s.monitors.focus(Self.right)
        s.world.setFocus(nil)
        let (clicked, fx) = Engine.reduce(s, .peekClicked(Self.peeker))
        let settled = EngineFix.settle(clicked, fx)
        #expect(settled.monitors.focused == Self.left)
        #expect(settled.world.focusedWindow == Self.peeker)
        #expect(settled.world.placedOnScreen.contains(Self.peeker))
        #expect(settled.peeks.isEmpty)
    }

    /// The picture the click landed on is already gone.
    @Test func aClickOnNoPeekDoesNothing() {
        let s = Self.desktop(2)
        #expect(Engine.reduce(s, .peekClicked(WindowId(1))).1.isEmpty)
    }

    /// The peek is behind every window, so taken down before its window lands over it, it leaves a hole.
    @Test func aPeekStandsUntilItsWindowIsBackOnTheGlass() {
        var config = Self.wide
        config.transitionMode = .off
        let s = Self.peeking(config: config)
        let (revealed, fx) = Engine.reduce(s, .peekClicked(Self.peeker))
        #expect(fx.contains { if case .setFrame(Self.peeker, _) = $0 { true } else { false } })
        #expect(revealed.world.peeks.isEmpty, "the placement pass has put it back…")
        #expect(revealed.peeks.map(\.window) == [Self.peeker], "…and the picture waits for it to land")

        let (landed, out) = Engine.reduce(revealed, .axLanded(Self.peeker))
        #expect(landed.peeks.isEmpty)
        #expect(out.contains(.setPeeks([])))
    }

    /// A column parked from lot to lot has nothing landing over its picture, so the picture goes at once.
    @Test func aPeekScrolledAwayGoesAtOnce() {
        var s = Self.peeking()
        let peek = try! #require(s.world.peeks[Self.peeker])
        // A pass that parks it for good, with the write still out.
        s.world.notePlaced(onScreen: s.world.placedOnScreen, parked: s.world.parkedSlots, peeking: [:])
        s.world.noteWrite(Self.peeker, to: Rect(x: 990, y: 790, width: 700, height: 800))
        #expect(s.peeks == [peek], "what the shell is drawing…")
        #expect(s.peekBindings().isEmpty, "…comes down with the pass")
        // The same write putting it on the glass is what the picture waits for.
        s.world.notePlaced(onScreen: s.world.placedOnScreen.union([Self.peeker]), parked: [:], peeking: [:])
        #expect(s.peekBindings() == [peek])
    }

    // A window carried to another display

    @Test func aWindowPutDownOnAnotherDisplayMovesThere() {
        let s = Self.desktop(2)
        let carried = WindowId(1)
        let dropped = Rect(x: 1300, y: 100, width: 700, height: 700)
        let (after, fx) = EngineFix.run(s, [.dragBegan, .windowFrameChanged(carried, dropped),
                                             .dragReleased, .dragEnded])
        let settled = EngineFix.settle(after, fx)
        let home = try! #require(settled.workspaces.workspace(of: carried))
        #expect(settled.monitors.monitor(of: home) == Self.right)
        #expect(settled.monitors.focused == Self.right)
        #expect(settled.world.focusedWindow == carried)
        let frame = try! #require(settled.world.windows[carried]?.frame)
        #expect(Self.rightFrame.contains(frame.center), "placed on the strip it was dropped on")
        #expect(settled.workspaces.workspace(of: Self.peeker).flatMap(settled.monitors.monitor(of:))
                == Self.left, "and its neighbour stays where it was")
    }

    /// macOS may fit a carried window to the screen it's put down on, and that size isn't one the user
    /// drew: no edge stayed where it was.
    @Test func aCarriedWindowsSizeIsNotADrawnOne() {
        var config = Self.wide
        config.transitionMode = .off
        let s = Self.desktop(2, config: config)
        let carried = Self.peeker
        let grabbed = try! #require(s.world.windows[carried]?.frame)
        // Moved down and left on its own display, and shortened by the move.
        let dropped = Rect(x: grabbed.minX - 100, y: grabbed.minY + 50, width: grabbed.width,
                           height: grabbed.height - 120)
        let (after, fx) = EngineFix.run(s, [.dragBegan, .windowFrameChanged(carried, dropped),
                                             .dragReleased, .dragEnded])
        #expect(after.workspaces.heightOverrides[carried] == nil, "no height was drawn")
        #expect(EngineFix.placement(of: carried, in: fx) == grabbed, "and the window goes back")
    }

    /// The same edge test keeps a real resize a resize: dragging the bottom edge holds the top one.
    @Test func aDraggedEdgeIsStillADrawnSize() {
        var config = Self.wide
        config.transitionMode = .off
        let s = Self.desktop(2, config: config)
        let grabbed = try! #require(s.world.windows[Self.peeker]?.frame)
        let drawn = Rect(x: grabbed.minX, y: grabbed.minY, width: grabbed.width, height: grabbed.height - 120)
        let (after, _) = EngineFix.run(s, [.dragBegan, .windowFrameChanged(Self.peeker, drawn),
                                            .dragReleased, .dragEnded])
        #expect(after.workspaces.heightOverrides[Self.peeker] != nil)
    }

    // The display a window leaves

    /// Focus goes with the window, so nothing else brings the display it left back inside its strip.
    @Test func theDisplayAWindowLeftComesToRestInsideItsStrip() {
        let s = Self.desktop(2, config: EngineFix.fullWidth)
        #expect(s.motion.offset(of: Self.left).current > 0, "framing the second of two full columns")
        let (moved, fx) = Engine.reduce(s, .command(.moveToMonitorAndFocus(.direction(.right))))
        let settled = EngineFix.settle(moved, fx)
        #expect(settled.monitors.focused == Self.right)
        #expect(settled.motion.offset(of: Self.left).current == 0)
        #expect(settled.world.placedOnScreen.contains(WindowId(1)), "the column left behind is in view")
    }
}
