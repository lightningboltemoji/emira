import Foundation
import Testing
@testable import EmiraCore

@Suite struct ParkTests {

    // 1 pt of sliver, 40 pt of chrome and an 8 pt stagger: floor((900 − 40) / 8) + 1 = 108 rows a lane.
    private let lot = ParkingLot(frame: Rect(x: 0, y: 0, width: 1440, height: 900))

    /// Two nubs of one app are told apart at rebind by the window-list join, which calls frames within
    /// `Tolerance.identity` one window. Every step the lot takes between nubs has to clear it.
    @Test func aNubStepClearsTheIdentityJoinsSlack() {
        #expect(lot.stagger > Tolerance.identity)
        #expect(lot.laneStep > Tolerance.identity)
        #expect(Stack.minimumStagger > Tolerance.identity, "a cascade's tiles are one size too")
    }
    private let size = Size(width: 400, height: 300)

    @Test func slotPokesACornerNubInFromTheBottomRight() {
        // window shoved right so only 1 pt of its left edge shows (x = 1440 − 1) and down so only
        // 40 pt of its top edge does (y = 900 − 40) — the title bar, the grabbable part.
        let s = lot.slot(ordinal: 0, size: size)
        #expect(s == Rect(x: 1439, y: 860, width: 400, height: 300))
        #expect(s.minX == lot.frame.maxX - lot.visibleSliver)   // exactly `visibleSliver` on-screen
        #expect(s.minY == lot.frame.maxY - lot.visibleChrome)   // exactly `visibleChrome` of it
    }

    @Test func onlyTheNubIsOnScreenNotTheWholeHeight() {
        #expect(lot.slot(ordinal: 0, size: size).intersection(lot.frame)
                == Rect(x: 1439, y: 860, width: 1, height: 40))
    }

    @Test func successiveSlotsGrowTheNubByStagger() {
        #expect(lot.slot(ordinal: 0, size: size).minY == 860)   // 40 pt of chrome showing
        #expect(lot.slot(ordinal: 1, size: size).minY == 852)   // 48
        #expect(lot.slot(ordinal: 2, size: size).minY == 844)   // 56
        // same lane → same x, only y moves
        #expect(lot.slot(ordinal: 1, size: size).minX == lot.slot(ordinal: 0, size: size).minX)
    }

    @Test func slotFramesAreUniqueAcrossManyOrdinals() {
        // `Rect` isn't Hashable; with one size, a distinct origin is a distinct frame.
        let frames = (0..<300).map { lot.slot(ordinal: $0, size: size) }
        let origins = Set(frames.map { "\($0.minX),\($0.minY)" })
        #expect(origins.count == frames.count)
    }

    @Test func slotsDifferByMoreThanTheIdentityBindingTolerance() {
        // Clearing the identity join's ±2 pt is why the stagger is 8 and not 1.
        for n in 0..<20 {
            let gap = abs(lot.slot(ordinal: n, size: size).minY - lot.slot(ordinal: n + 1, size: size).minY)
            #expect(gap > 2)
        }
    }

    @Test func lanesWrapALaneStepFurtherInWhenRowsAreExhausted() {
        // ordinal 108 == lane 1, row 0: the nub resets to 40 pt tall, x pokes one lane step further.
        let first = lot.slot(ordinal: 0, size: size)
        let wrapped = lot.slot(ordinal: 108, size: size)
        #expect(wrapped.minY == first.minY)                  // back to a bare-chrome nub
        #expect(wrapped.minX == first.minX - lot.laneStep)   // one lane step further on-screen
        #expect(wrapped != first)
    }

    /// Lane 1 row 0 differs from lane 0 row 0 only in `x`, so every pair is checked, not just neighbours
    /// in a lane.
    @Test func everyPairOfSlotsClearsTheIdentityBindingToleranceAcrossLanes() {
        let slots = (0..<250).map { lot.slot(ordinal: $0, size: size) }   // three lanes' worth
        func ambiguous(_ a: Rect, _ b: Rect) -> Bool {
            abs(a.minX - b.minX) <= 2 && abs(a.minY - b.minY) <= 2
                && abs(a.width - b.width) <= 2 && abs(a.height - b.height) <= 2
        }
        for i in slots.indices {
            for j in (i + 1)..<slots.count where ambiguous(slots[i], slots[j]) {
                Issue.record("ordinals \(i) and \(j) are indistinguishable at rebind")
            }
        }
    }

    @Test func aLaneNeverGrowsTheNubPastTheWorkingArea() {
        for n in 0..<108 {
            #expect(lot.slot(ordinal: n, size: size).minY >= lot.frame.minY)
        }
    }

    @Test func negativeOrdinalsSnapToTheFirstSlot() {
        #expect(lot.slot(ordinal: -5, size: size) == lot.slot(ordinal: 0, size: size))
    }

    @Test func slotKeepsTheWindowSizeAndStaysWarm() {
        let s = lot.slot(ordinal: 3, size: size)
        #expect(s.width == 400 && s.height == 300)              // reposition, never resize
        #expect(s.intersects(lot.frame))                        // a nub is genuinely on-screen
    }

    // Windows that refuse a short nub

    @Test func aFloorTakesTheFirstSlotOnTheLatticeThatClearsIt() {
        // 52 pt sits between rows 1 (48) and 2 (56). Rounding up onto the lattice keeps distinctness the
        // lattice's property rather than each app's.
        #expect(lot.ordinal(atLeast: 0, clearing: 52) == 2)
        #expect(lot.slot(ordinal: 2, size: size).minY == 844)   // 56 pt showing, not 52
        // Exactly on a row is that row, not the next one.
        #expect(lot.ordinal(atLeast: 0, clearing: 56) == 2)
    }

    @Test func aFloorTheBareNubAlreadyClearsChangesNothing() {
        #expect(lot.ordinal(atLeast: 0, clearing: 40) == 0)
        #expect(lot.ordinal(atLeast: 0, clearing: 0) == 0)
        #expect(lot.ordinal(atLeast: 7, clearing: 40) == 7)     // row 7 already shows 96
    }

    @Test func aRunOnlyEverMovesForward() {
        // A slot behind the cursor has already been handed to another window.
        for cursor in 0..<12 {
            #expect(lot.ordinal(atLeast: cursor, clearing: 52) >= cursor)
        }
        #expect(lot.ordinal(atLeast: 9, clearing: 52) == 9)     // past the floor already: unchanged
    }

    @Test func aFloorPastTheLastRowTakesTheTallestNubThereIs() {
        // An app that refuses to park at all gets the tallest slot and no more, or one refusal would walk
        // the whole run off the working area.
        let last = lot.ordinal(atLeast: 0, clearing: 100_000)
        #expect(lot.slot(ordinal: last, size: size).minY >= lot.frame.minY)
        #expect(lot.ordinal(atLeast: 0, clearing: 100_000) == lot.ordinal(atLeast: 0, clearing: 99_000))
    }

    @Test func twoWindowsWithTheSameFloorStillGetDistinctNubs() {
        // Why the floor moves a cursor rather than clamping each window: two windows refusing the same
        // nub would land on one frame, and the identity join refuses both.
        var cursor = 0
        let first = lot.ordinal(atLeast: cursor, clearing: 52)
        cursor = first + 1
        let second = lot.ordinal(atLeast: cursor, clearing: 52)
        #expect(first != second)
        #expect(abs(lot.slot(ordinal: first, size: size).minY
                    - lot.slot(ordinal: second, size: size).minY) > 2)
    }
}

@Suite struct DesktopParkingTests {

    private func display(_ raw: UInt64, _ frame: Rect, struts: EdgeInsets = .zero,
                         main: Bool = false) -> MonitorState {
        MonitorState(id: MonitorId(raw), frame: frame, struts: struts, isMain: main)
    }

    @Test func oneDisplayParksInItsOwnWorkingArea() {
        let laptop = display(1, Rect(x: 0, y: 0, width: 1440, height: 900),
                             struts: EdgeInsets(top: 25, bottom: 70), main: true)
        let lot = try! #require(ParkingLot(among: [laptop]))
        #expect(lot.frame == laptop.workingArea)
        // The working area, so the nub stays above the Dock where a hand can reach it.
        #expect(lot.slot(ordinal: 0, size: Size(width: 400, height: 300)).minY == 790)
    }

    @Test func noDisplayIsNoLot() {
        #expect(ParkingLot(among: []) == nil)
    }

    @Test func aDisplayBesideOneTakesTheLotOffIt() {
        // Clearance outranks main: at the laptop's corner a parked body would land on the monitor.
        let laptop = display(1, Rect(x: 0, y: 0, width: 1440, height: 900), main: true)
        let monitor = display(2, Rect(x: 1440, y: 0, width: 2560, height: 1440))
        #expect(ParkingLot(among: [laptop, monitor])?.frame == monitor.workingArea)
    }

    @Test func aParkedBodyReachesNoOtherScreen() {
        let laptop = display(1, Rect(x: 0, y: 0, width: 1440, height: 900), main: true)
        let monitor = display(2, Rect(x: 1440, y: 0, width: 2560, height: 1440))
        let lot = try! #require(ParkingLot(among: [laptop, monitor]))
        let slot = lot.slot(ordinal: 0, size: Size(width: 1200, height: 800))
        #expect(slot.intersection(laptop.frame) == nil)
        #expect(slot.intersection(monitor.frame) == Rect(x: 3999, y: 1400, width: 1, height: 40))
    }

    @Test func aDisplayBelowDisqualifiesTheOneAboveEvenSharingARightEdge() {
        // Nothing is to the *right* of the upper display, and its bodies still run down the shared
        // edge onto the lower one — a sliver-wide line of window, the full height of a screen.
        let upper = display(1, Rect(x: 0, y: 0, width: 1000, height: 800), main: true)
        let lower = display(2, Rect(x: 0, y: 800, width: 1000, height: 800))
        #expect(ParkingLot(among: [upper, lower])?.frame == lower.workingArea)
    }

    @Test func aDisplayAboveAndToTheRightIsNoObstacle() {
        // A body only ever hangs *down*, so a screen whose bottom edge is above the lot's top edge
        // cannot catch one, however far right it sits.
        let desk = display(1, Rect(x: 0, y: 0, width: 1000, height: 800), main: true)
        let shelf = display(2, Rect(x: 1000, y: -1000, width: 1000, height: 900))
        #expect(ParkingLot(among: [desk, shelf])?.frame == desk.workingArea)
    }

    @Test func theMainDisplayKeepsTheNubsWhenBothCornersAreClear() {
        // The laptop centred below the monitor: neither corner has anything beyond it.
        let monitor = display(1, Rect(x: 0, y: 0, width: 2560, height: 1440), main: true)
        let laptop = display(2, Rect(x: 524, y: 1440, width: 1512, height: 982))
        #expect(ParkingLot(among: [monitor, laptop])?.frame == monitor.workingArea)
        // …and with the role on the laptop, the nubs go with it.
        let docked = display(2, laptop.frame, main: true)
        #expect(ParkingLot(among: [display(1, monitor.frame), docked])?.frame == docked.workingArea)
    }

    @Test func mirroredDisplaysDoNotDisqualifyEachOther() {
        // Mirroring looks like two displays reporting one frame.
        let frame = Rect(x: 0, y: 0, width: 1440, height: 900)
        #expect(ParkingLot(among: [display(1, frame, main: true), display(2, frame)])?.frame == frame)
    }

    // The join: every display's metrics carry the one lot

    private static let left = MonitorInfo(id: MonitorId(1), frame: Rect(x: 0, y: 0, width: 1000, height: 800),
                                          isMain: true)
    private static let right = MonitorInfo(id: MonitorId(2),
                                           frame: Rect(x: 1000, y: 0, width: 1200, height: 900))

    private static func desktop() -> (State, WindowId) {
        var s = State(config: EngineFix.halfWidthSnap)
        (s, _) = Engine.reduce(s, .screensChanged([left, right]))
        for raw in UInt64(1)...3 {
            let (next, fx) = Engine.reduce(s, .windowCreated(EngineFix.snapshot(raw)))
            s = EngineFix.settle(next, fx)
        }
        let parked = s.workspaces.allWindowIds.first { !s.world.isOnScreen($0) }
        return (s, try! #require(parked, "the fixture is meant to leave a window parked"))
    }

    @Test func aStripParksInTheDesktopsLotAndNotItsOwnDisplays() {
        let (s, parked) = Self.desktop()
        let frame = try! #require(s.world.windows[parked]?.frame)
        #expect(frame.minX == 2199 && frame.minY == 860)      // the right display's corner
        #expect(frame.intersection(Self.left.frame) == nil,   // …and nothing of it on the left one
                "a nub at the left display's corner would hang its body across the right one")
    }

    @Test func aParkFloorIsMeasuredFromTheLotTheWindowIsParkedIn() {
        // Measured from its own display's bottom edge, a 56 pt answer would read as −44 and the refused
        // slot be asked for again.
        let (s, parked) = Self.desktop()
        let slot = try! #require(s.world.windows[parked]?.frame)
        let kept = Rect(x: slot.minX, y: 900 - 56, width: slot.width, height: slot.height)
        let (after, _) = Engine.reduce(s, .parkCorrected(parked, requested: slot, actual: kept))
        #expect(after.world.parkFloors[parked] == 56)
    }
}
