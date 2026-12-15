import CoreGraphics
import Foundation
import QuartzCore
import Testing
import EmiraCore
@testable import EmiraGuide

// A tile outlives its content: a window's still reaches `SurfaceCache` only when the cover it was
// filmed for comes down, strictly later than the frame that built the tile.

@MainActor
@Suite struct GuideTileTests {

    static func image(_ side: Int = 8) -> CGImage {
        let context = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8,
                                bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue)!
        context.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: side, height: side))
        return context.makeImage()!
    }

    static func tile() -> RoundedLayer {
        let tile = RoundedLayer(contentsScale: 2)
        tile.style(fill: CGColor(gray: 0, alpha: 1), edge: nil)
        return tile
    }

    static let square = CGRect(x: 10, y: 20, width: 100, height: 60)

    /// The one sublayer a tile ever has — its picture — or `nil` while it carries nothing.
    static func picture(of tile: RoundedLayer) -> CALayer? { tile.layer.sublayers?.first }

    // What a tile carries can change under it

    @Test func aTileBornBlankTakesAStillThatArrivesLater() throws {
        let tile = Self.tile()
        tile.place(Self.square, corners: .uniform(4))
        #expect(Self.picture(of: tile) == nil)

        tile.carry(.still(Self.image()))

        let picture = try #require(Self.picture(of: tile))
        #expect(picture.contents != nil)
        #expect(picture.contentsGravity == .resize)
        // A content swap gets no `place` of its own, so an unfitted picture would draw at zero size
        // until the strip next changed shape.
        #expect(picture.frame == CGRect(origin: .zero, size: Self.square.size))
    }

    @Test func aStillReplacesThePlaceholderItStoodBehind() throws {
        let tile = Self.tile()
        tile.carry(.icon(Self.image()))
        tile.place(Self.square, corners: .uniform(4))

        let inscribed = try #require(Self.picture(of: tile))
        #expect(inscribed.contentsGravity == .resizeAspect)
        // Padded well clear of the corners, which is what lets an icon go without a mask.
        #expect(inscribed.frame.width == inscribed.frame.height)
        #expect(inscribed.frame.width < Self.square.width)
        #expect(inscribed.mask == nil)

        tile.carry(.still(Self.image()))

        // The same layer, refitted: rebuilding it would throw away a path about to be drawn identically.
        let filling = try #require(Self.picture(of: tile))
        #expect(filling === inscribed)
        #expect(filling.contentsGravity == .resize)
        #expect(filling.frame == CGRect(origin: .zero, size: Self.square.size))
        #expect(filling.mask != nil)
    }

    @Test func onlyAStillWearsAMask() throws {
        let tile = Self.tile()
        tile.place(Self.square, corners: .uniform(4))

        tile.carry(.still(Self.image()))
        #expect(try #require(Self.picture(of: tile)).mask != nil)
        // An offscreen pass per tile that buys an inscribed icon nothing.
        tile.carry(.icon(Self.image()))
        #expect(try #require(Self.picture(of: tile)).mask == nil)
    }

    @Test func aTileThatLosesItsContentPaintsOnlyItself() {
        let tile = Self.tile()
        tile.place(Self.square, corners: .uniform(4))
        tile.carry(.still(Self.image()))
        #expect(Self.picture(of: tile) != nil)

        tile.carry(.blank)

        #expect(Self.picture(of: tile) == nil)
        #expect(tile.layer.path != nil)
    }

    /// Content is offered every frame, so the frame that changes nothing has to cost nothing.
    @Test func reofferingTheContentOnScreenTouchesNoLayer() throws {
        let tile = Self.tile()
        tile.place(Self.square, corners: .uniform(4))
        let still = Self.image()
        tile.carry(.still(still))

        let picture = try #require(Self.picture(of: tile))
        let mask = picture.mask
        picture.frame = .zero   // a sentinel no re-fit would leave standing

        tile.carry(.still(still))

        #expect(Self.picture(of: tile) === picture)
        #expect(picture.mask === mask)
        #expect(picture.frame == .zero)
    }

    // Fitting follows the shape

    @Test func aResizedTileRefitsWhatItCarries() throws {
        let tile = Self.tile()
        tile.place(Self.square, corners: .uniform(4))
        tile.carry(.still(Self.image()))

        let wider = CGRect(x: 10, y: 20, width: 300, height: 60)
        tile.place(wider, corners: .uniform(4))

        let picture = try #require(Self.picture(of: tile))
        #expect(picture.frame == CGRect(origin: .zero, size: wider.size))
        #expect(picture.mask?.frame == CGRect(origin: .zero, size: wider.size))
    }

    /// A scroll translates a tile without resizing it — the case that must stay free.
    @Test func aMovedTileRebuildsNoPath() {
        let tile = Self.tile()
        tile.place(Self.square, corners: .uniform(4))
        let path = tile.layer.path

        tile.place(Self.square.offsetBy(dx: 40, dy: 0), corners: .uniform(4))

        #expect(tile.layer.path === path)
    }
}
