import Foundation
import Testing
@testable import EmiraCore

@Suite struct StackTests {

    static let region = Rect(x: 0, y: 39, width: 1800, height: 1130)

    @Test func noTilesIsNoFrames() {
        #expect(Stack.frames(count: 0, in: Self.region).isEmpty)
        #expect(Stack.frames(count: -3, in: Self.region).isEmpty)
    }

    @Test func oneTileIsTheRegion() {
        #expect(Stack.frames(count: 1, in: Self.region) == [Self.region])
    }

    @Test func everyTileIsThirtyPointsDownAndRightOfTheLast() {
        let frames = Stack.frames(count: 4, in: Self.region)
        #expect(frames.count == 4)
        for (earlier, later) in zip(frames, frames.dropFirst()) {
            #expect(later.minX - earlier.minX == 30)
            #expect(later.minY - earlier.minY == 30)
        }
    }

    @Test func slotZeroSitsAtTheRegionsTopLeft() {
        let frames = Stack.frames(count: 4, in: Self.region)
        #expect(frames[0].minX == Self.region.minX)
        #expect(frames[0].minY == Self.region.minY)
    }

    @Test func everyTileIsTheSameSize() {
        let frames = Stack.frames(count: 5, in: Self.region)
        #expect(frames.allSatisfy { $0.size == frames[0].size })
    }

    @Test func theTileSizeShrinksByOneStaggerPerArrival() {
        let three = Stack.frames(count: 3, in: Self.region)[0].size
        let four = Stack.frames(count: 4, in: Self.region)[0].size
        #expect(three.width - four.width == 30)
        #expect(three.height - four.height == 30)
        #expect(four.width == Self.region.width - 3 * 30)
        #expect(four.height == Self.region.height - 3 * 30)
    }

    @Test func theDeepestTileEndsAtTheRegionsBottomRight() {
        let frames = Stack.frames(count: 6, in: Self.region)
        let last = try! #require(frames.last)
        #expect(abs(last.maxX - Self.region.maxX) < 1e-9)
        #expect(abs(last.maxY - Self.region.maxY) < 1e-9)
    }

    // The two floors

    @Test func theStaggerCompressesRatherThanLettingATileGoUnderTheFloor() {
        // Height is the tighter axis: 1130 − 320 = 810 of travel, against 1800 − 480 = 1320.
        let room = Self.region.height - Stack.minimumSize.height
        let count = Int((room / Stack.stagger).rounded(.down)) + 1

        #expect(Stack.step(count: count, in: Self.region) == Stack.stagger)
        // One deeper and there is no longer room for the full stagger, so it gives way first.
        let tighter = Stack.step(count: count + 1, in: Self.region)
        #expect(tighter < Stack.stagger)
        #expect(abs(tighter - room / Double(count)) < 1e-9)
        // …and the tile stops at the floor rather than carrying on down.
        let size = Stack.size(count: count + 1, in: Self.region)
        #expect(abs(size.height - Stack.minimumSize.height) < 1e-9)
    }

    @Test func compressionStopsAtTheIdentityFloor() {
        for count in [80, 200, 5_000] {
            #expect(Stack.step(count: count, in: Self.region) >= Stack.minimumStagger)
        }
        #expect(Stack.minimumStagger >= 4, "must clear WindowRegistry's ±2 pt tolerance both ways")
    }

    @Test func anAbsurdlyDeepStackStillAnswersWithRectangles() {
        let frames = Stack.frames(count: 400, in: Self.region)
        #expect(frames.count == 400)
        #expect(frames.allSatisfy { $0.width > 0 && $0.height > 0 })
        // Still distinguishable, which is the property the identity floor is protecting.
        for (earlier, later) in zip(frames, frames.dropFirst()) {
            #expect(later.minX - earlier.minX >= Stack.minimumStagger)
        }
    }

    /// The arithmetic stays total, and macOS clamps whatever it can't honour.
    @Test func aTinyRegionStillAnswers() {
        let cramped = Rect(x: 0, y: 0, width: 200, height: 120)
        let frames = Stack.frames(count: 3, in: cramped)
        #expect(frames.count == 3)
        #expect(frames.allSatisfy { $0.width > 0 && $0.height > 0 })
        #expect(frames[0].origin == cramped.origin)
    }
}
