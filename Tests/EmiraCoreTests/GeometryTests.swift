import Foundation
import Testing
@testable import EmiraCore

@Suite struct GeometryTests {

    @Test func pointOffsetMovesDownOnPositiveDy() {
        let p = Point(x: 10, y: 20).offsetBy(dx: 5, dy: 3)
        #expect(p == Point(x: 15, y: 23))
    }

    @Test func sizeAreaAndEmptiness() {
        #expect(Size(width: 4, height: 5).area == 20)
        #expect(Size.zero.isEmpty)
        #expect(Size(width: 0, height: 10).isEmpty)
        #expect(Size(width: -1, height: 10).isEmpty)
        #expect(!Size(width: 1, height: 1).isEmpty)
    }

    // Rect edges — the top-left convention

    @Test func edgesFollowTopLeftOrigin() {
        let r = Rect(x: 100, y: 200, width: 30, height: 40)
        #expect(r.minX == 100)
        #expect(r.maxX == 130)
        #expect(r.minY == 200)
        #expect(r.maxY == 240)
        #expect(r.width == 30)
        #expect(r.height == 40)
        #expect(r.midX == 115)
        #expect(r.midY == 220)
        #expect(r.center == Point(x: 115, y: 220))
        #expect(r.area == 1200)
    }

    @Test func offViewportRectInNegativeXBehavesNormally() {
        // Columns routinely sit at negative x on an endless strip.
        let r = Rect(x: -5000, y: 0, width: 1, height: 40)
        #expect(r.minX == -5000)
        #expect(r.maxX == -4999)
        #expect(!r.isEmpty)
    }

    // contains — half-open [min, max)

    @Test func containsIsHalfOpen() {
        let r = Rect(x: 0, y: 0, width: 10, height: 10)
        #expect(r.contains(Point(x: 0, y: 0)))          // min edge included
        #expect(r.contains(Point(x: 5, y: 5)))
        #expect(!r.contains(Point(x: 10, y: 5)))        // max edge excluded
        #expect(!r.contains(Point(x: 5, y: 10)))
        #expect(!r.contains(Point(x: -1, y: 5)))
    }

    @Test func emptyRectContainsNothing() {
        let r = Rect(x: 5, y: 5, width: 0, height: 0)
        #expect(!r.contains(Point(x: 5, y: 5)))
    }

    // intersects — strict positive-area overlap

    @Test func intersectsDetectsOverlap() {
        let a = Rect(x: 0, y: 0, width: 10, height: 10)
        #expect(a.intersects(Rect(x: 5, y: 5, width: 10, height: 10)))   // partial
        #expect(a.intersects(Rect(x: 2, y: 2, width: 3, height: 3)))     // contained
        #expect(a.intersects(a))                                         // self
    }

    @Test func edgeTouchingRectsDoNotIntersect() {
        let a = Rect(x: 0, y: 0, width: 10, height: 10)
        #expect(!a.intersects(Rect(x: 10, y: 0, width: 10, height: 10))) // shares right edge only
        #expect(!a.intersects(Rect(x: 0, y: 10, width: 10, height: 10))) // shares bottom edge only
        #expect(!a.intersects(Rect(x: 20, y: 0, width: 5, height: 5)))   // fully disjoint
    }

    @Test func intersectionReturnsOverlapRegion() {
        let a = Rect(x: 0, y: 0, width: 10, height: 10)
        let b = Rect(x: 5, y: 5, width: 10, height: 10)
        #expect(a.intersection(b) == Rect(x: 5, y: 5, width: 5, height: 5))
    }

    @Test func intersectionIsNilWhenNoPositiveArea() {
        let a = Rect(x: 0, y: 0, width: 10, height: 10)
        #expect(a.intersection(Rect(x: 10, y: 0, width: 5, height: 5)) == nil) // edge-touch
        #expect(a.intersection(Rect(x: 50, y: 50, width: 5, height: 5)) == nil) // disjoint
    }

    @Test func unionIsBoundingBox() {
        let a = Rect(x: 0, y: 0, width: 10, height: 10)
        let b = Rect(x: 20, y: 5, width: 10, height: 10)
        #expect(a.union(b) == Rect(x: 0, y: 0, width: 30, height: 15))
    }

    @Test func unionIgnoresEmptyOperand() {
        // Accumulating a bounding box from .zero must not drag the result to the origin.
        let r = Rect(x: 100, y: 100, width: 10, height: 10)
        #expect(Rect.zero.union(r) == r)
        #expect(r.union(.zero) == r)
    }

    @Test func offsetByTranslatesWithoutResizing() {
        let r = Rect(x: 10, y: 10, width: 30, height: 40).offsetBy(dx: 5, dy: -3)
        #expect(r == Rect(x: 15, y: 7, width: 30, height: 40))
    }

    @Test func insetBySymmetricShrinksAndGrows() {
        let r = Rect(x: 0, y: 0, width: 100, height: 100)
        #expect(r.insetBy(dx: 10, dy: 20) == Rect(x: 10, y: 20, width: 80, height: 60))
        #expect(r.insetBy(dx: -5, dy: -5) == Rect(x: -5, y: -5, width: 110, height: 110))
    }

    @Test func insetByEdgeInsetsReservesStruts() {
        let screen = Rect(x: 0, y: 0, width: 1440, height: 900)
        let usable = screen.inset(by: EdgeInsets(top: 25))
        #expect(usable == Rect(x: 0, y: 25, width: 1440, height: 875))
    }

    @Test func uniformEdgeInsetsAreAGap() {
        let r = Rect(x: 0, y: 0, width: 100, height: 100)
        #expect(r.inset(by: EdgeInsets(uniform: 8)) == Rect(x: 8, y: 8, width: 84, height: 84))
    }

    // Where `WindowAnimation.crop` pins a still

    @Test func aGrownWindowKeepsTheStillInItsTopLeftCorner() {
        let rect = Rect(x: 100, y: 50, width: 900, height: 500)
        #expect(rect.anchoring(Size(width: 600, height: 400))
                == Rect(x: 100, y: 50, width: 600, height: 400))
    }

    /// The cutting is the compositor's rounded clip, so a still trimmed to fit would keep a square edge.
    @Test func aShrunkWindowOverflowsInsteadOfBeingTrimmed() {
        let rect = Rect(x: 100, y: 50, width: 300, height: 400)
        let placed = rect.anchoring(Size(width: 600, height: 400))
        #expect(placed == Rect(x: 100, y: 50, width: 600, height: 400))
        #expect(placed.maxX > rect.maxX)
    }

    /// Hanging past the top would throw away the title bar.
    @Test func aWindowLosingHeightHangsPastTheBottomNotTheTop() {
        let rect = Rect(x: 0, y: 100, width: 900, height: 200)
        let placed = rect.anchoring(Size(width: 600, height: 400))
        #expect(placed.minY == rect.minY)
        #expect(placed.maxY > rect.maxY)
    }

    /// At the raise a layer sits at its capture frame, so `.stretch` and `.crop` show the same pixels
    /// and neither can pop.
    @Test func theCaptureFrameIsTheIdentity() {
        let frame = Rect(x: 37, y: 91, width: 600, height: 400)
        #expect(frame.anchoring(frame.size) == frame)
    }

    /// A `consume` grows a window's width while halving its height.
    @Test func theAxesAreIndependent() {
        let rect = Rect(x: 0, y: 0, width: 900, height: 200)
        let placed = rect.anchoring(Size(width: 600, height: 400))
        #expect(placed.maxX < rect.maxX)
        #expect(placed.maxY > rect.maxY)
    }

    @Test func rectRoundTripsThroughCodable() throws {
        let original = Rect(x: -12.5, y: 34, width: 100, height: 200)
        let data = try JSONEncoder().encode(original)
        let decoded = try JSONDecoder().decode(Rect.self, from: data)
        #expect(decoded == original)
    }

    /// Origin and size each to the nearest point, so no size moves by more than half of one: within
    /// `Tolerance.placement` of the layout's own.
    @Test func roundingTakesOriginAndSizeSeparately() {
        let rounded = Rect(x: -40.476, y: 8.5, width: 1310.476, height: 600.4).rounded()
        #expect(rounded == Rect(x: -40, y: 9, width: 1310, height: 600))
    }

    @Test func closenessIsPerEdgeAndInclusive() {
        let a = Rect(x: 10, y: 10, width: 100, height: 100)
        #expect(a.isClose(to: Rect(x: 10.5, y: 9.5, width: 100.5, height: 99.5), within: 0.5))
        #expect(!a.isClose(to: Rect(x: 11, y: 10, width: 100, height: 100), within: 0.5))
    }
}
