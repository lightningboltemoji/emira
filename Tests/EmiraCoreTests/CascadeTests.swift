import Foundation
import Testing
@testable import EmiraCore

@Suite struct CascadeTests {

    static let working = Rect(x: 0, y: 39, width: 1800, height: 1130)

    @Test func theStackOccupiesTheCentreThreeQuarters() {
        let region = Cascade.region(in: Self.working)

        #expect(region.width == 1350)
        #expect(region.height == 847.5)
        #expect(region.minX - Self.working.minX == Self.working.maxX - region.maxX)
        #expect(region.minY - Self.working.minY == Self.working.maxY - region.maxY)
    }

    @Test func everyWindowIsThirtyPointsDownAndRightOfTheLast() {
        let frames = Cascade.frames(count: 5, in: Self.working)
        #expect(frames.count == 5)

        for (earlier, later) in zip(frames, frames.dropFirst()) {
            #expect(later.minX - earlier.minX == 30)
            #expect(later.minY - earlier.minY == 30)
        }
    }

    @Test func everyBottomRightCornerLandsOnTheSamePoint() {
        let region = Cascade.region(in: Self.working)
        let frames = Cascade.frames(count: 8, in: Self.working)

        for frame in frames {
            #expect(frame.maxX == region.maxX)
            #expect(frame.maxY == region.maxY)
        }
        #expect(frames[0].size == region.size)
        #expect(frames[7].width == region.width - 7 * 30)
        #expect(frames[7].height == region.height - 7 * 30)
    }

    @Test func theFirstWindowFillsTheRegionAndTheStackShrinksInwards() {
        let region = Cascade.region(in: Self.working)
        let frames = Cascade.frames(count: 4, in: Self.working)

        #expect(frames[0] == region)
        for (earlier, later) in zip(frames, frames.dropFirst()) {
            #expect(later.width < earlier.width)
            #expect(later.height < earlier.height)
            #expect(later.minX > earlier.minX && later.maxX <= earlier.maxX)
        }
    }

    // Totality

    @Test func anEmptyDesktopCascadesNothing() {
        #expect(Cascade.frames(count: 0, in: Self.working).isEmpty)
    }

    @Test func aLoneWindowIsTheRegionItself() {
        #expect(Cascade.frames(count: 1, in: Self.working) == [Cascade.region(in: Self.working)])
    }

    @Test func aDeepStackCompressesTheStepInsteadOfCollapsing() {
        let frames = Cascade.frames(count: 40, in: Self.working)
        #expect(frames.count == 40)

        let step = frames[1].minY - frames[0].minY
        #expect(step < 30)
        #expect(step > 0)
        for (earlier, later) in zip(frames, frames.dropFirst()) {
            #expect(abs((later.minY - earlier.minY) - step) < 1e-9)
        }
        #expect(frames[39].width >= Cascade.minimumSize.width)
        #expect(frames[39].height >= Cascade.minimumSize.height)
    }

    @Test func theOrdinaryDesktopNeverReachesTheCompression() {
        for count in 2...18 {
            let frames = Cascade.frames(count: count, in: Self.working)
            #expect(frames[1].minY - frames[0].minY == 30, "count \(count)")
        }
    }

    @Test func aScreenTooSmallForACascadeStacksWithoutCollapsing() {
        let tiny = Rect(x: 0, y: 0, width: 400, height: 300)
        let frames = Cascade.frames(count: 6, in: tiny)

        #expect(frames.allSatisfy { $0 == Cascade.region(in: tiny) })
        #expect(frames.allSatisfy { !$0.isEmpty })
    }

    @Test func everyWindowStaysInsideTheWorkingArea() {
        for count in [1, 2, 7, 25, 60] {
            for frame in Cascade.frames(count: count, in: Self.working) {
                #expect(frame.minX >= Self.working.minX)
                #expect(frame.minY >= Self.working.minY)
                #expect(frame.maxX <= Self.working.maxX)
                #expect(frame.maxY <= Self.working.maxY)
                #expect(!frame.isEmpty)
            }
        }
    }

    // The effects

    @Test func everyManagedWindowIsPlacedExactlyOnce() {
        let state = EngineFix.world(4)
        let effects = state.cascadeEffects()

        let placements = effects.compactMap { effect -> WindowId? in
            if case .setFrame(let id, _) = effect { return id } else { return nil }
        }
        #expect(Set(placements) == Set(state.workspaces.allWindowIds))
        #expect(placements.count == 4)
        #expect(!effects.contains { if case .park = $0 { return true } else { return false } })
    }

    @Test func parkedWindowsAreRescuedToo() {
        let state = EngineFix.world(4, config: EngineFix.fullWidth)
        let region = Cascade.region(in: state.metrics()!.workingArea)

        for effect in state.cascadeEffects() {
            guard case .setFrame(_, let frame) = effect else { continue }
            #expect(frame.width >= Cascade.minimumSize.width)
            #expect(frame.maxX == region.maxX)
        }
    }

    @Test func theFocusedWindowEndsUpOnTop() {
        var state = EngineFix.world(4)
        let wanted = WindowId(2)
        state.world.setFocus(wanted)

        let effects = state.cascadeEffects()
        let order = effects.compactMap { effect -> WindowId? in
            if case .setFrame(let id, _) = effect { return id } else { return nil }
        }

        #expect(order.last == wanted)
        #expect(order == [WindowId(1), WindowId(3), WindowId(4), wanted])
        #expect(effects.last == .focus(wanted))
    }

    @Test func theStackIsRaisedFromTheBackForwards() {
        let state = EngineFix.world(3)
        let effects = state.cascadeEffects()

        let placed = effects.compactMap { effect -> WindowId? in
            if case .setFrame(let id, _) = effect { return id } else { return nil }
        }
        let raised = effects.compactMap { effect -> WindowId? in
            if case .raise(let id) = effect { return id } else { return nil }
        }
        #expect(raised == placed)
    }

    @Test func aWorldWithNoDisplayOrNoWindowsCascadesNothing() {
        #expect(State().cascadeEffects().isEmpty)
        #expect(EngineFix.booted().cascadeEffects().isEmpty)
    }
}

@Suite struct CascadePinTests {

    @Test func aPinnedWindowIsRescuedLikeAParkedOne() {
        var s = EngineFix.world(3, config: EngineFix.halfWidthSnap)
        s.world.setFocus(WindowId(2))
        let (pinned, fx) = EngineFix.run(s, [.command(.pin(.left))])
        let settled = EngineFix.settle(pinned, fx)

        let placed = settled.cascadeEffects().compactMap { effect -> WindowId? in
            if case .setFrame(let id, _) = effect { return id } else { return nil }
        }
        #expect(Set(placed) == Set(settled.world.windows.keys))
        let region = Cascade.region(in: try! #require(settled.metrics()).workingArea)
        for effect in settled.cascadeEffects() {
            guard case .setFrame(let id, let frame) = effect, id == WindowId(2) else { continue }
            #expect(region.contains(frame.center), "the pin was left in its band")
        }
    }

    @Test func aFocusedPinIsPlacedLastAndFrontmost() {
        var s = EngineFix.world(3, config: EngineFix.halfWidthSnap)
        s.world.setFocus(WindowId(2))
        let (pinned, fx) = EngineFix.run(s, [.command(.pin(.left))])
        let settled = EngineFix.settle(pinned, fx)
        #expect(settled.world.focusedWindow == WindowId(2))

        let effects = settled.cascadeEffects()
        let placed = effects.compactMap { effect -> WindowId? in
            if case .setFrame(let id, _) = effect { return id } else { return nil }
        }
        #expect(placed.last == WindowId(2), "later means smaller means on top")
        #expect(effects.last == .focus(WindowId(2)))
    }
}
