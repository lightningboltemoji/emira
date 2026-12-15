import Foundation
import Testing
@testable import EmiraCore

@Suite struct ColumnTests {

    private let box = Rect(x: 100, y: 50, width: 400, height: 900)

    @Test func singleAutoWindowFillsTheColumn() {
        let c = Column(frame: box, windowHeights: [.auto], gap: 10)
        #expect(c.resolvedHeights() == [900])
        #expect(c.frame(of: 0) == Rect(x: 100, y: 50, width: 400, height: 900))
        #expect(c.contentHeight == 900)
    }

    @Test func twoAutoWindowsSplitEquallyMinusTheGap() {
        let c = Column(frame: box, windowHeights: [.auto, .auto], gap: 10)
        #expect(c.resolvedHeights() == [445, 445])
        #expect(c.windowFrames() == [
            Rect(x: 100, y: 50, width: 400, height: 445),
            Rect(x: 100, y: 505, width: 400, height: 445),
        ])
        #expect(c.contentHeight == 900)
    }

    @Test func pinnedHeightIsHonoredAndAutoTakesTheRemainder() {
        let c = Column(frame: box, windowHeights: [.preset(.fixed(300)), .auto], gap: 10)
        #expect(c.resolvedHeights() == [300, 590])
        #expect(c.windowFrames() == [
            Rect(x: 100, y: 50, width: 400, height: 300),
            Rect(x: 100, y: 360, width: 400, height: 590),
        ])
        #expect(c.contentHeight == 900)
    }

    @Test func proportionPinsResolveAgainstTheColumnHeight() {
        // (900 + 10)·½ − 10
        let c = Column(frame: box, windowHeights: [.preset(.proportion(0.5))], gap: 10)
        #expect(c.resolvedHeights() == [445])
        #expect(c.contentHeight == 445)
    }

    @Test func pinnedProportionsSummingToOneFillTheBoxExactly() {
        let halves = Column(frame: box, windowHeights: [.preset(.proportion(0.5)),
                                                        .preset(.proportion(0.5))], gap: 10)
        #expect(halves.resolvedHeights() == [445, 445])
        #expect(halves.contentHeight == 900)
        #expect(halves.windowFrames().last?.maxY == box.maxY)

        let mixed = Column(frame: box, windowHeights: [.preset(.proportion(0.5)),
                                                       .preset(.proportion(0.25)),
                                                       .preset(.proportion(0.25))], gap: 10)
        #expect(mixed.contentHeight == 900)
        #expect(mixed.windowFrames().last?.maxY == box.maxY)
    }

    @Test func aPinnedProportionMatchesTheAutoShareItStandsInFor() {
        let autos = Column(frame: box, windowHeights: [.auto, .auto], gap: 10)
        let pinned = Column(frame: box, windowHeights: [.preset(.proportion(0.5)), .auto], gap: 10)
        #expect(autos.resolvedHeights() == [445, 445])
        #expect(pinned.resolvedHeights() == autos.resolvedHeights())
    }

    @Test func overPinnedColumnClampsAutoToZeroAndOverflows() {
        let c = Column(
            frame: box,
            windowHeights: [.preset(.fixed(700)), .preset(.fixed(700)), .auto],
            gap: 10)
        #expect(c.resolvedHeights() == [700, 700, 0])
        #expect(c.contentHeight == 1420)
    }

    // Height bounds

    @Test func aHeightFloorBelowTheShareChangesNothing() {
        let c = Column(frame: box, windowHeights: [.auto, .auto, .auto], gap: 10,
                       heightBounds: [.atLeast(200), nil, nil])
        let h = c.resolvedHeights()
        #expect(h.allSatisfy { abs($0 - 880.0 / 3) < 0.001 })
    }

    @Test func aHeightFloorAboveTheShareTakesItAndTheRestRedivide() {
        let c = Column(frame: box, windowHeights: [.auto, .auto, .auto], gap: 10,
                       heightBounds: [.atLeast(500), nil, nil])
        #expect(c.resolvedHeights() == [500, 190, 190])
        #expect(c.contentHeight == 900)
    }

    @Test func redividingCanPushAnotherWindowUnderItsFloorAndTheFillRepeats() {
        let c = Column(frame: box, windowHeights: [.auto, .auto, .auto], gap: 10,
                       heightBounds: [.atLeast(500), .atLeast(250), nil])
        #expect(c.resolvedHeights() == [500, 250, 130])
        #expect(c.contentHeight == 900)
    }

    @Test func floorsThatCannotFitOverflowTheBoxRatherThanGoingNegative() {
        let c = Column(frame: box, windowHeights: [.auto, .auto, .auto], gap: 10,
                       heightBounds: [.atLeast(700), .atLeast(700), nil])
        #expect(c.resolvedHeights() == [700, 700, 0])
        #expect(c.contentHeight == 1420)
    }

    @Test func aHeightFloorNeverOverridesAPinnedPreset() {
        let c = Column(frame: box, windowHeights: [.preset(.fixed(300)), .auto], gap: 10,
                       heightBounds: [.atLeast(800), nil])
        #expect(c.resolvedHeights() == [300, 590])
    }

    @Test func aShortOrAbsentFloorArrayIsTotal() {
        let c = Column(frame: box, windowHeights: [.auto, .auto], gap: 10, heightBounds: [.atLeast(600)])
        #expect(c.resolvedHeights() == [600, 290])
        #expect(Column(frame: box, windowHeights: [.auto, .auto], gap: 10, heightBounds: [])
            .resolvedHeights() == [445, 445])
    }

    @Test func aHeightCeilingAboveTheShareChangesNothing() {
        let c = Column(frame: box, windowHeights: [.auto, .auto, .auto], gap: 10,
                       heightBounds: [.atMost(600), nil, nil])
        #expect(c.resolvedHeights().allSatisfy { abs($0 - 880.0 / 3) < 0.001 })
    }

    @Test func aHeightCeilingBelowTheShareHandsTheSurplusBackToTheStack() {
        let c = Column(frame: box, windowHeights: [.auto, .auto, .auto], gap: 10,
                       heightBounds: [.atMost(150), nil, nil])
        #expect(c.resolvedHeights() == [150, 365, 365])
        #expect(c.contentHeight == 900)
    }

    @Test func aCeilingCanFreeEnoughRoomToSatisfyAFloorAndTheFillRepeats() {
        let c = Column(frame: box, windowHeights: [.auto, .auto, .auto], gap: 10,
                       heightBounds: [.atMost(150), .atLeast(400), nil])
        #expect(c.resolvedHeights() == [150, 400, 330])
        #expect(c.contentHeight == 900)
    }

    @Test func aColumnOfNothingButCeilingsUnderfillsItsBox() {
        let c = Column(frame: box, windowHeights: [.auto, .auto], gap: 10,
                       heightBounds: [.atMost(150), .atMost(200)])
        #expect(c.resolvedHeights() == [150, 200])
        #expect(c.contentHeight == 360)
        #expect(c.windowFrames().map(\.minY) == [box.minY, box.minY + 160])
    }

    @Test func aHeightCeilingNeverOverridesAPinnedPreset() {
        let c = Column(frame: box, windowHeights: [.preset(.fixed(300)), .auto], gap: 10,
                       heightBounds: [.atMost(100), nil])
        #expect(c.resolvedHeights() == [300, 590])
    }

    @Test func emptyColumnHasNoFramesAndZeroContent() {
        let c = Column(frame: box, windowHeights: [], gap: 10)
        #expect(c.isEmpty)
        #expect(c.resolvedHeights() == [])
        #expect(c.windowFrames() == [])
        #expect(c.frame(of: 0) == nil)
        #expect(c.contentHeight == 0)
    }

    @Test func frameOfIsTotalForOutOfRangeIndices() {
        let c = Column(frame: box, windowHeights: [.auto, .auto], gap: 10)
        #expect(c.frame(of: -1) == nil)
        #expect(c.frame(of: 2) == nil)
        #expect(c.frame(of: 1) == Rect(x: 100, y: 505, width: 400, height: 445))
    }

    @Test func everyWindowSharesTheColumnXAndWidth() {
        let c = Column(frame: box, windowHeights: [.auto, .auto, .auto], gap: 10)
        for f in c.windowFrames() {
            #expect(f.minX == 100)
            #expect(f.width == 400)
        }
    }
}
