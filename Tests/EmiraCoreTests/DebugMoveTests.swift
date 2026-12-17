import Foundation
import Testing
@testable import EmiraCore

@Suite struct DebugMoveTests {

    private let three = WorkspaceName("3")!

    /// Animated, so a debug move that opened a cover would show up as one.
    private func desktop(_ windows: [(UInt64, String)]) -> State {
        var s = EngineFix.booted(config: EngineFix.halfWidth)
        for (raw, bundle) in windows {
            let (next, fx) = Engine.reduce(s, .windowCreated(EngineFix.snapshot(raw, bundle: bundle)))
            s = EngineFix.settle(next, fx)
        }
        return s
    }

    private func move(_ selector: WindowSelector, to name: WorkspaceName) -> Event {
        .command(.debug(.move(selector, to: .workspace(name))))
    }

    @Test func aWindowByIdLandsOnTheWorkspaceWithoutACoverOrASwitch() {
        let s = desktop([(1, "com.a"), (2, "com.b"), (3, "com.c")])
        let (after, fx) = Engine.reduce(s, move(.id(WindowId(2)), to: three))

        #expect(after.workspaces[three].allWindowIds == [WindowId(2)])
        #expect(after.workspaces[.first].allWindowIds == [WindowId(1), WindowId(3)])
        #expect(after.monitors.shown == .first)
        #expect(!after.motion.isTransitioning)
        #expect(!fx.contains { if case .capture = $0 { return true }; return false })
        #expect(fx.contains { if case .park(WindowId(2), _) = $0 { return true }; return false })
    }

    @Test func anAppMovesEveryWindowItHasInStripOrder() {
        let s = desktop([(1, "com.term"), (2, "com.web"), (3, "com.term"), (4, "com.term")])
        let (after, _) = Engine.reduce(s, move(.app("com.term"), to: three))

        #expect(after.workspaces[three].allWindowIds == [WindowId(1), WindowId(3), WindowId(4)])
        #expect(after.workspaces[.first].allWindowIds == [WindowId(2)])
    }

    @Test func focusStaysUnlessItsWindowLeavesTheStripInView() throws {
        let s = desktop([(1, "com.a"), (2, "com.b"), (3, "com.c")])
        let focused = try #require(s.world.focusedWindow)
        let bystander = try #require([WindowId(1), WindowId(2), WindowId(3)].first { $0 != focused })

        let (kept, keptFx) = Engine.reduce(s, move(.id(bystander), to: three))
        #expect(kept.world.focusedWindow == focused)
        #expect(!keptFx.contains { if case .focus = $0 { return true }; return false })

        let (handed, handedFx) = Engine.reduce(s, move(.id(focused), to: three))
        let heir = try #require(handed.world.focusedWindow)
        #expect(heir != focused)
        #expect(handed.workspaces.workspace(of: heir) == .first)
        #expect(handedFx.contains { if case .focus(heir) = $0 { return true }; return false })
    }

    @Test func aWindowMovedOntoTheStripInViewIsPlacedThere() {
        var s = desktop([(1, "com.a"), (2, "com.b")])
        s = Engine.reduce(s, move(.id(WindowId(2)), to: three)).0
        let (after, fx) = Engine.reduce(s, move(.id(WindowId(2)), to: .first))

        #expect(after.workspaces[.first].allWindowIds.contains(WindowId(2)))
        #expect(fx.contains { if case .setFrame(WindowId(2), _) = $0 { return true }; return false })
        #expect(!after.motion.isTransitioning)
    }

    @Test func matchingNothingChangesNothing() {
        let s = desktop([(1, "com.a"), (2, "com.b")])
        for selector: WindowSelector in [.id(WindowId(99)), .app("com.nobody")] {
            let (after, fx) = Engine.reduce(s, move(selector, to: three))
            #expect(fx.isEmpty, "\(selector) emitted \(fx)")
            #expect(after == s, "\(selector) changed the state")
        }
        let (after, fx) = Engine.reduce(s, move(.app("com.a"), to: .first))
        #expect(fx.isEmpty)
        #expect(after == s)
    }
}
