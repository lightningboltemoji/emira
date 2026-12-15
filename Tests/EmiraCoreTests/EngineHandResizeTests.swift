import Foundation
import Testing
import EmiraMotion
@testable import EmiraCore

@Suite struct EngineHandResizeTests {

    /// Columns are 500 wide, and a stack of two is 400 tall each.
    static func columns(_ count: UInt64, config: Config = EngineFix.halfWidthSnap) -> State {
        EngineFix.run(EngineFix.booted(config: config),
                      (1...count).map { .windowCreated(EngineFix.snapshot($0)) }).0
    }

    static func stack() -> State {
        var s = columns(2)
        (s, _) = Engine.reduce(s, .command(.consumeOrExpel(.left)))
        return s
    }

    static func drag(_ s: State, _ id: WindowId, to frame: Rect) -> (State, [Effect]) {
        EngineFix.run(s, [.dragBegan, .windowFrameChanged(id, frame), .dragEnded])
    }

    static func placed(_ s: State) -> [WindowId: Rect] {
        s.workspaces.targetFrames(s.placements())
    }

    static func rows(_ s: State) -> (top: WindowId, bottom: WindowId) {
        let stack = s.layout.columns[0].windowIds
        return (stack[0], stack[1])
    }

    static func widthShare(_ points: Double) -> PresetSize { .proportion(points / 1000) }

    static func heightShare(_ points: Double) -> PresetSize { .proportion(points / 800) }

    // The gate: a frame change is intent only under a hand

    /// Our own `setFrame` provokes the same `AXWindowResized` an app's clamp does, so with no button
    /// down a frame change teaches nothing.
    @Test func aFrameChangeWithNoButtonDownIsStillTakenBack() {
        var s = Self.columns(2)
        let before = Self.placed(s)[WindowId(2)]!

        var fx: [Effect] = []
        (s, fx) = EngineFix.run(s, [.windowFrameChanged(WindowId(2), Rect(x: 500, y: 0,
                                                                          width: 620, height: 800)),
                                    .dragEnded])
        #expect(s.layout.columns[1].widthOverride == nil)
        #expect(s.drag == .idle)
        #expect(EngineFix.approx(EngineFix.placement(of: WindowId(2), in: fx)!, before))
    }

    /// A placement mid-drag writes the stackmates, and a clamp on one reports with the button still
    /// down.
    @Test func onlyTheFirstWindowToMoveUnderOnePressIsAdopted() {
        var s = Self.columns(2)
        (s, _) = EngineFix.run(s, [
            .dragBegan,
            .windowFrameChanged(WindowId(1), Rect(x: 0, y: 0, width: 620, height: 800)),
            .windowFrameChanged(WindowId(2), Rect(x: 620, y: 0, width: 300, height: 800)),
        ])
        #expect(s.drag.subject == WindowId(1))
        (s, _) = Engine.reduce(s, .dragEnded)

        #expect(s.layout.columns[0].widthOverride == Self.widthShare(620))
        #expect(s.layout.columns[1].widthOverride == nil)
    }

    @Test func aWindowOffTheStripIsHeldButNeverAdopted() {
        var s = Self.columns(1)
        (s, _) = EngineFix.run(s, [.windowCreated(EngineFix.snapshot(9, role: .dialog))])
        let before = s.workspaces
        var fx: [Effect] = []
        (s, _) = EngineFix.run(s, [.dragBegan,
                                   .windowFrameChanged(WindowId(9), Rect(x: 10, y: 10,
                                                                          width: 300, height: 300))])
        #expect(s.drag.subject == WindowId(9))

        (s, fx) = Engine.reduce(s, .dragEnded)
        #expect(s.drag == .idle)
        #expect(s.workspaces == before)
        #expect(EngineFix.placement(of: WindowId(9), in: fx) == nil)
    }

    @Test func theSettingRefusesTheAdoptionOutright() {
        let config = Config(widthPresets: PresetCycle([.proportion(0.5)]),
                            interactiveResize: false, transitionMode: .off)
        var s = Self.columns(2, config: config)
        (s, _) = EngineFix.run(s, [.dragBegan, .windowFrameChanged(WindowId(2), Rect(x: 500, y: 0,
                                                                                      width: 620,
                                                                                      height: 800))])
        #expect(s.drag.subject == WindowId(2))
        (s, _) = Engine.reduce(s, .dragEnded)
        #expect(s.layout.columns[1].widthOverride == nil)
    }

    @Test func aMoveDragIsStillTakenBack() {
        var s = Self.columns(2)
        let before = Self.placed(s)[WindowId(2)]!

        var fx: [Effect] = []
        (s, fx) = Self.drag(s, WindowId(2), to: before.offsetBy(dx: 40, dy: 60))
        #expect(s.layout.columns[1].widthOverride == nil)
        #expect(s.workspaces.heightOverrides.isEmpty)
        #expect(EngineFix.approx(EngineFix.placement(of: WindowId(2), in: fx)!, before))
    }

    // Width

    @Test func aWidthDragBecomesTheColumnsOwnWidth() {
        var s = Self.columns(2)
        var fx: [Effect] = []
        (s, fx) = Self.drag(s, WindowId(2), to: Rect(x: 500, y: 0, width: 620, height: 800))

        #expect(s.layout.columns[1].widthOverride == Self.widthShare(620))
        #expect(EngineFix.approxScalar(Self.placed(s)[WindowId(2)]!.width, 620))
        // Already the size the layout wants.
        #expect(EngineFix.placement(of: WindowId(2), in: fx) == nil)

        (s, _) = Engine.reduce(s, .command(.cycleWidth))
        #expect(s.layout.columns[1].widthOverride == nil)
    }

    @Test func aWidthDragOnOneOfAStackWidensTheColumn() {
        var s = Self.stack()
        let (top, bottom) = Self.rows(s)
        (s, _) = Self.drag(s, bottom, to: Rect(x: 0, y: 400, width: 700, height: 400))

        #expect(s.layout.columns[0].widthOverride == Self.widthShare(700))
        #expect(EngineFix.approxScalar(Self.placed(s)[top]!.width, 700))
    }

    @Test func aStackmateThatRefusesTheWidthHoldsTheColumnOpen() {
        var s = Self.stack()
        let (top, bottom) = Self.rows(s)
        (s, _) = Self.drag(s, top, to: Rect(x: 0, y: 0, width: 200, height: 400))
        #expect(s.layout.columns[0].widthOverride == Self.widthShare(200))

        let asked = Self.placed(s)[bottom]!
        (s, _) = Engine.reduce(s, .placementCorrected(bottom, requested: asked,
                                                      actual: Rect(x: asked.minX, y: asked.minY,
                                                                   width: 340, height: asked.height)))
        #expect(EngineFix.approxScalar(
            s.layout.resolvedWidth(of: s.layout.columns[0], metrics: s.metrics()!), 340))
    }

    @Test func aLeftEdgeDragMovesTheViewportRatherThanTheRightEdge() {
        var s = Self.columns(2)
        #expect(s.viewport.offset.current == 0)

        (s, _) = Self.drag(s, WindowId(2), to: Rect(x: 400, y: 0, width: 600, height: 800))

        #expect(EngineFix.approxScalar(s.viewport.offset.current, 100))
        let placed = Self.placed(s)[WindowId(2)]!
        #expect(EngineFix.approxScalar(placed.minX, 400))
        #expect(EngineFix.approxScalar(placed.maxX, 1000))
    }

    @Test func aRightEdgeDragLeavesTheViewportAlone() {
        var s = Self.columns(2)
        (s, _) = Self.drag(s, WindowId(1), to: Rect(x: 0, y: 0, width: 300, height: 800))
        #expect(s.viewport.offset.current == 0)
    }

    // Height

    @Test func aHeightDragPinsTheWindowAndTheStackmateAbsorbsIt() {
        var s = Self.stack()
        let (top, bottom) = Self.rows(s)
        (s, _) = Self.drag(s, top, to: Rect(x: 0, y: 0, width: 500, height: 500))

        #expect(s.workspaces.heightOverrides[top] == Self.heightShare(500))
        #expect(EngineFix.approxScalar(Self.placed(s)[top]!.height, 500))
        let below = Self.placed(s)[bottom]!
        #expect(EngineFix.approxScalar(below.height, 300))
        #expect(EngineFix.approxScalar(below.minY, 500))
    }

    /// Otherwise a column of pinned heights has nobody to hand the difference to.
    @Test func theNeighbourOnTheDraggedEdgeGoesBackToAuto() {
        var s = Self.stack()
        let (top, bottom) = Self.rows(s)

        (s, _) = Engine.reduce(s, .focusChanged(bottom, origin: .system))
        (s, _) = Engine.reduce(s, .command(.cycleHeight))
        #expect(s.workspaces.heightSelections[bottom] != nil)

        (s, _) = Self.drag(s, top, to: Rect(x: 0, y: 0, width: 500, height: 500))

        #expect(s.workspaces.heightSelections[bottom] == nil)
        #expect(s.workspaces.heightOverrides[bottom] == nil)
        let heights = [top, bottom].map { Self.placed(s)[$0]!.height }
        #expect(EngineFix.approxScalar(heights.reduce(0, +), 800))
    }

    @Test func aHeightDragCannotSubscribeTheColumnPastItsOwnHeight() {
        var s = Self.stack()
        let (top, bottom) = Self.rows(s)
        (s, _) = Self.drag(s, top, to: Rect(x: 0, y: 0, width: 500, height: 900))

        #expect(s.workspaces.heightOverrides[top] == Self.heightShare(800 - Engine.minimumWindowHeight))
        #expect(EngineFix.approxScalar(Self.placed(s)[bottom]!.height, Engine.minimumWindowHeight))
    }

    @Test func aWindowAloneInItsColumnMayBeMadeShort() {
        var s = Self.columns(1)
        (s, _) = Self.drag(s, WindowId(1), to: Rect(x: 0, y: 0, width: 500, height: 500))

        #expect(s.workspaces.heightOverrides[WindowId(1)] == Self.heightShare(500))
        #expect(EngineFix.approxScalar(Self.placed(s)[WindowId(1)]!.height, 500))
    }

    @Test func cycleHeightClearsAnAdoptedHeight() {
        var s = Self.stack()
        let (top, _) = Self.rows(s)
        (s, _) = Self.drag(s, top, to: Rect(x: 0, y: 0, width: 500, height: 500))
        #expect(s.workspaces.heightOverrides[top] == Self.heightShare(500))

        (s, _) = Engine.reduce(s, .focusChanged(top, origin: .system))
        (s, _) = Engine.reduce(s, .command(.cycleHeight))
        #expect(s.workspaces.heightOverrides[top] == nil)
        #expect(s.workspaces.heightSelections[top] == 0)
    }

    @Test func aCornerDragIsAdoptedOnBothAxes() {
        var s = Self.stack()
        let (top, _) = Self.rows(s)
        (s, _) = Self.drag(s, top, to: Rect(x: 0, y: 0, width: 640, height: 520))

        #expect(s.layout.columns[0].widthOverride == Self.widthShare(640))
        #expect(s.workspaces.heightOverrides[top] == Self.heightShare(520))
    }

    @Test func anAdoptedHeightDoesNotOutliveItsWindow() {
        var s = Self.stack()
        let (top, _) = Self.rows(s)
        (s, _) = Self.drag(s, top, to: Rect(x: 0, y: 0, width: 500, height: 500))
        #expect(s.workspaces.heightOverrides[top] == Self.heightShare(500))

        (s, _) = Engine.reduce(s, .windowDestroyed(top))
        #expect(s.workspaces.heightOverrides[top] == nil)
    }

    // Across displays

    /// Half again as large on both axes, so a share and a point count can't be confused.
    static let tallerFrame = Rect(x: 1000, y: 0, width: 1600, height: 1200)

    static func twoDisplays(_ count: UInt64, config: Config = EngineFix.halfWidthSnap) -> State {
        var s = State(config: config)
        (s, _) = Engine.reduce(s, .screensChanged([
            MonitorInfo(id: MonitorId(1), frame: EngineFix.displayFrame),
            MonitorInfo(id: MonitorId(2), frame: tallerFrame),
        ]))
        return EngineFix.run(s, (1...count).map { .windowCreated(EngineFix.snapshot($0)) }).0
    }

    static func moveToTaller(_ s: State) -> State {
        let (next, fx) = Engine.reduce(s, .command(.moveWorkspaceToMonitorAndFocus(.index(2))))
        return EngineFix.settle(next, fx)
    }

    @Test func aWindowDrawnBackToFullHeightIsFullHeightOnEveryDisplay() {
        var s = Self.twoDisplays(1)
        let w = WindowId(1)
        (s, _) = Self.drag(s, w, to: Rect(x: 0, y: 0, width: 500, height: 400))
        #expect(s.workspaces.heightOverrides[w] == .proportion(0.5))

        (s, _) = Self.drag(s, w, to: Rect(x: 0, y: 0, width: 500, height: 800))
        #expect(s.workspaces.heightOverrides[w] == .proportion(1.0))

        s = Self.moveToTaller(s)
        #expect(EngineFix.approxScalar(Self.placed(s)[w]!.height, 1200))
    }

    @Test func aColumnDrawnToFullWidthIsFullWidthOnEveryDisplay() {
        var s = Self.twoDisplays(1, config: EngineFix.laddered(EngineFix.halfWidthSnap))
        (s, _) = Self.drag(s, WindowId(1), to: Rect(x: 0, y: 0, width: 1000, height: 800))
        #expect(s.layout.columns[0].widthOverride == .proportion(1.0))

        s = Self.moveToTaller(s)
        #expect(EngineFix.approxScalar(Self.placed(s)[WindowId(1)]!.width, 1600))
    }

    @Test func aStacksDraggedDividerKeepsItsPlaceOnTheNextDisplay() {
        var s = Self.twoDisplays(2)
        (s, _) = Engine.reduce(s, .command(.consumeOrExpel(.left)))
        let (top, bottom) = Self.rows(s)
        (s, _) = Self.drag(s, top, to: Rect(x: 0, y: 0, width: 500, height: 600))
        #expect(s.workspaces.heightOverrides[top] == .proportion(0.75))

        s = Self.moveToTaller(s)
        #expect(EngineFix.approxScalar(Self.placed(s)[top]!.height, 900))
        #expect(EngineFix.approxScalar(Self.placed(s)[bottom]!.height, 300))
    }

    @Test func aDragPastTheEdgeIsExactlyOneHundredPercent() {
        let config = Config(widthPresets: PresetCycle([.proportion(0.5)]),
                            columnGap: 12, windowGap: 8, transitionMode: .off)
        var s = Self.twoDisplays(1, config: config)
        (s, _) = Self.drag(s, WindowId(1), to: Rect(x: 0, y: 0, width: 1400, height: 1100))

        #expect(s.layout.columns[0].widthOverride == .proportion(1.0))
        #expect(s.workspaces.heightOverrides[WindowId(1)] == .proportion(1.0))
    }

    // The pin band

    static func pinned(_ side: PinIntent = .left, config: Config = EngineFix.halfWidthSnap) -> State {
        var s = EngineFix.world(2, config: config)
        s.world.setFocus(WindowId(2))
        let (after, fx) = EngineFix.run(s, [.command(.pin(side))])
        return EngineFix.settle(after, fx)
    }

    static func band(_ s: State, _ side: PinSide = .left) -> Rect {
        s.metrics()!.pinFrame(side)!
    }

    static func redrawn(_ band: Rect, to width: Double, _ side: PinSide = .left) -> Rect {
        Rect(x: side == .left ? band.minX : band.maxX - width, y: band.minY,
             width: width, height: band.height)
    }

    @Test func aDragOnAPinIsAdoptedAsTheBandsWidth() {
        var s = Self.pinned()
        let band = Self.band(s)
        #expect(EngineFix.approxScalar(band.width, 500))

        (s, _) = Self.drag(s, WindowId(2), to: Self.redrawn(band, to: 650))
        #expect(s.world.pins[WindowId(2)]?.widthOverride == Self.widthShare(650))
        #expect(EngineFix.approxScalar(Self.band(s).width, 650))
    }

    @Test func theStripStartsPastTheBandTheHandDrew() {
        var s = Self.pinned()
        (s, _) = Self.drag(s, WindowId(2), to: Self.redrawn(Self.band(s), to: 650))
        #expect(EngineFix.approxScalar(Self.placed(s)[WindowId(1)]!.minX, 650))
    }

    @Test func aDrawnBandIsStillOnTheLadderTheNextCycleWalks() {
        var s = Self.pinned()
        (s, _) = Self.drag(s, WindowId(2), to: Self.redrawn(Self.band(s), to: 650))
        #expect(s.world.pins[WindowId(2)]?.widthPreset == 0)

        var fx: [Effect] = []
        (s, fx) = Engine.reduce(s, .command(.cycleWidth))
        s = EngineFix.settle(s, fx)
        #expect(s.world.pins[WindowId(2)]?.widthOverride == nil)
        #expect(EngineFix.approxScalar(Self.band(s).width, 500))
    }

    @Test func aRightBandIsDrawnFromItsInnerEdgeAndKeepsTheDisplaysOwn() {
        var s = Self.pinned(.right)
        let band = Self.band(s, .right)
        #expect(EngineFix.approxScalar(band.maxX, 1000))

        (s, _) = Self.drag(s, WindowId(2), to: Self.redrawn(band, to: 650, .right))
        #expect(s.world.pins[WindowId(2)]?.widthOverride == Self.widthShare(650))
        #expect(EngineFix.approxScalar(Self.band(s, .right).maxX, 1000))
        #expect(EngineFix.approxScalar(Self.band(s, .right).minX, 350))
    }

    @Test func aDragThatOnlyMovesAPinIsStillTakenBack() {
        var s = Self.pinned()
        let band = Self.band(s)
        var fx: [Effect] = []
        (s, fx) = Self.drag(s, WindowId(2),
                            to: Rect(x: band.minX + 80, y: band.minY,
                                     width: band.width, height: band.height))
        #expect(s.world.pins[WindowId(2)]?.widthOverride == Self.widthShare(500))
        #expect(EngineFix.approx(EngineFix.placement(of: WindowId(2), in: fx)!, band))
    }

    @Test func aBandHasNoHeightRungSoADrawnHeightIsTakenBack() {
        var s = Self.pinned()
        let band = Self.band(s)
        var fx: [Effect] = []
        (s, fx) = Self.drag(s, WindowId(2),
                            to: Rect(x: band.minX, y: band.minY + 100,
                                     width: band.width, height: band.height - 200))
        #expect(s.workspaces.heightOverrides[WindowId(2)] == nil)
        #expect(EngineFix.approx(EngineFix.placement(of: WindowId(2), in: fx)!, band))
    }

    @Test func aBandDrawnPastTheRoomLeavesTheStripAColumn() {
        var s = Self.pinned()
        (s, _) = Self.drag(s, WindowId(2), to: Self.redrawn(Self.band(s), to: 1000))
        #expect(s.world.pins[WindowId(2)]?.widthOverride == Self.widthShare(1000))
        #expect(EngineFix.approxScalar(Self.band(s).width, 1000 - Engine.minimumColumnWidth))
    }

    @Test func interactiveResizeOffLeavesTheBandAlone() {
        var config = EngineFix.halfWidthSnap
        config.interactiveResize = false
        var s = Self.pinned(.left, config: config)
        let band = Self.band(s)

        var fx: [Effect] = []
        (s, fx) = Self.drag(s, WindowId(2), to: Self.redrawn(band, to: 650))
        #expect(s.world.pins[WindowId(2)]?.widthOverride == Self.widthShare(500))
        #expect(EngineFix.approx(EngineFix.placement(of: WindowId(2), in: fx)!, band))
    }
}
