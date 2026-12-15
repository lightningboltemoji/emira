import Foundation
import Testing
import EmiraMotion
@testable import EmiraCore

// A window's own move and a hand resize send identical reports, so the second suite here is the gate
// between them.

@Suite struct EngineSelfPlacementTests {

    static func columns(_ count: UInt64) -> State {
        EngineFix.run(EngineFix.booted(config: EngineFix.halfWidthSnap),
                      (1...count).map { .windowCreated(EngineFix.snapshot($0)) }).0
    }

    static func placed(_ s: State) -> [WindowId: Rect] { s.workspaces.targetFrames(s.placements()) }

    @Test func aWindowThatResizedItselfIsPutBack() throws {
        var s = Self.columns(2)
        let belongs = Self.placed(s)[WindowId(2)]!
        let own = Rect(x: belongs.minX, y: belongs.minY, width: 300, height: 250)

        var fx: [Effect] = []
        (s, fx) = Engine.reduce(s, .windowFrameChanged(WindowId(2), own))
        #expect(fx.isEmpty)                                   // nothing is fought mid-move
        (s, fx) = Engine.reduce(s, .windowSelfPlaced(WindowId(2)))

        #expect(EngineFix.approx(try #require(EngineFix.placement(of: WindowId(2), in: fx)), belongs))
        #expect(s.layout.columns[1].widthOverride == nil)
    }

    @Test func aWindowThatMovedItselfIsPutBack() throws {
        var s = Self.columns(2)
        let belongs = Self.placed(s)[WindowId(2)]!
        let own = Rect(x: belongs.minX - 300, y: belongs.minY, width: belongs.width,
                       height: belongs.height)

        var fx: [Effect] = []
        (s, _) = Engine.reduce(s, .windowFrameChanged(WindowId(2), own))
        (s, fx) = Engine.reduce(s, .windowSelfPlaced(WindowId(2)))

        #expect(EngineFix.approx(try #require(EngineFix.placement(of: WindowId(2), in: fx)), belongs))
    }

    /// A fractional target would read back as a window that placed itself. A 10 pt gap puts a ⅓ column
    /// on a fraction: 1010/3 − 10.
    @Test func everyFrameTheTruthPlaneWritesIsWhole() {
        var config = EngineFix.laddered(Config(transitionMode: .off))
        config.columnGap = 10
        let (_, fx) = EngineFix.run(EngineFix.booted(config: config),
                                    (1...4).map { .windowCreated(EngineFix.snapshot($0)) })
        let written = fx.compactMap { effect -> Rect? in
            switch effect {
            case .setFrame(_, let frame), .park(_, let frame): frame
            default: nil
            }
        }
        #expect(!written.isEmpty)
        #expect(written.allSatisfy { $0 == $0.rounded() })
    }

    /// Most of what this event reports is our own placement echoing back.
    @Test func aWindowThatIsWhereItBelongsCostsNoWrite() {
        var s = Self.columns(2)

        let fx: [Effect]
        (s, fx) = Engine.reduce(s, .windowSelfPlaced(WindowId(2)))

        #expect(fx.isEmpty)
    }

    /// A position teaches the geometry nothing, so asking again would be a standing exchange.
    @Test func aPlaceAnAppAlreadyRefusedIsNotAskedForAgain() throws {
        var s = Self.columns(2)
        let belongs = Self.placed(s)[WindowId(2)]!
        let elsewhere = Rect(x: belongs.minX + 200, y: belongs.minY,
                             width: belongs.width, height: belongs.height)

        (s, _) = Engine.reduce(s, .placementCorrected(WindowId(2), requested: belongs,
                                                      actual: elsewhere))
        #expect(s.world.refusedFrames[WindowId(2)] == belongs)

        var fx: [Effect] = []
        (s, fx) = Engine.reduce(s, .windowSelfPlaced(WindowId(2)))
        #expect(fx.isEmpty, "the same question is not asked twice")
    }

    @Test func aRefusalSaysNothingAboutADifferentFrame() throws {
        var s = Self.columns(2)
        let belongs = Self.placed(s)[WindowId(2)]!
        let stale = Rect(x: belongs.minX - 400, y: belongs.minY,
                         width: belongs.width, height: belongs.height)

        (s, _) = Engine.reduce(s, .placementCorrected(WindowId(2), requested: stale, actual: belongs))
        #expect(s.world.refusedFrames[WindowId(2)] == stale)

        var fx: [Effect] = []
        (s, _) = Engine.reduce(s, .windowFrameChanged(WindowId(2), Rect(
            x: belongs.minX, y: belongs.minY, width: 300, height: 250)))
        (s, fx) = Engine.reduce(s, .windowSelfPlaced(WindowId(2)))

        #expect(EngineFix.approx(try #require(EngineFix.placement(of: WindowId(2), in: fx)), belongs))
    }

    @Test func aFloatIsTheAppsToPlace() {
        var s = Self.columns(1)
        (s, _) = Engine.reduce(s, .windowCreated(EngineFix.snapshot(9, role: .dialog)))
        let own = Rect(x: 10, y: 10, width: 300, height: 300)

        var fx: [Effect] = []
        (s, _) = Engine.reduce(s, .windowFrameChanged(WindowId(9), own))
        (s, fx) = Engine.reduce(s, .windowSelfPlaced(WindowId(9)))

        #expect(fx.isEmpty)
        #expect(s.world.windows[WindowId(9)]?.frame == own)
    }
}

// A hand draws a size while the button is down; the wait after the release is for its frames to finish
// draining, and a window that starts moving inside it is the app.

@Suite struct EngineDragBracketTests {

    /// A click on a button that makes its window change shape.
    @Test func aWindowThatResizesItselfAfterTheReleaseIsNotAdopted() throws {
        var s = EngineSelfPlacementTests.columns(2)
        let belongs = EngineSelfPlacementTests.placed(s)[WindowId(2)]!
        let own = Rect(x: belongs.minX, y: belongs.minY, width: 300, height: 250)

        var fx: [Effect] = []
        (s, fx) = EngineFix.run(s, [.dragBegan, .dragReleased,
                                    .windowFrameChanged(WindowId(2), own), .dragEnded])

        #expect(s.drag == .idle)
        #expect(s.layout.columns[1].widthOverride == nil)
        #expect(EngineFix.approx(try #require(EngineFix.placement(of: WindowId(2), in: fx)), belongs))
    }

    @Test func aWindowThatMovesUnderThePressIsStillAdopted() {
        var s = EngineSelfPlacementTests.columns(2)
        let belongs = EngineSelfPlacementTests.placed(s)[WindowId(2)]!
        let drawn = Rect(x: belongs.minX, y: belongs.minY, width: 620, height: belongs.height)

        (s, _) = EngineFix.run(s, [.dragBegan, .windowFrameChanged(WindowId(2), drawn)])
        #expect(s.drag.subject == WindowId(2))

        // Frames still draining after the release.
        (s, _) = EngineFix.run(s, [.dragReleased,
                                   .windowFrameChanged(WindowId(2), drawn), .dragEnded])

        #expect(s.layout.columns[1].widthOverride == .proportion(0.62))
    }

    /// Each frame lands inside the wait and restarts it; without the gate a column would take a width
    /// the window is only passing through.
    @Test func noFrameOfASelfAnimatedResizeIsAdopted() {
        var s = EngineSelfPlacementTests.columns(2)
        let belongs = EngineSelfPlacementTests.placed(s)[WindowId(2)]!
        func frame(_ width: Double) -> Rect {
            Rect(x: belongs.minX, y: belongs.minY, width: width, height: belongs.height)
        }

        (s, _) = EngineFix.run(s, [.dragBegan, .dragReleased] +
                               [440.0, 380, 320, 300].map { .windowFrameChanged(WindowId(2), frame($0)) } +
                               [.dragEnded])

        #expect(s.layout.columns[1].widthOverride == nil)
    }

    /// Otherwise the wait after the release could latch a window the user never touched.
    @Test func theReleaseDisarmsAPressThatMovedNothing() {
        var s = EngineSelfPlacementTests.columns(1)
        (s, _) = Engine.reduce(s, .dragBegan)
        #expect(s.drag == .armed)

        (s, _) = Engine.reduce(s, .dragReleased)
        #expect(s.drag == .idle)
    }
}
