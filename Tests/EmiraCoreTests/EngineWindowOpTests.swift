import Foundation
import Testing
import EmiraMotion
@testable import EmiraCore

@Suite struct EngineWindowOpTests {

    /// 800 pt of column height, two windows, no gaps: 400 each until one is pinned.
    static func stackedPair() -> State {
        var s = EngineFix.run(EngineFix.booted(config: EngineFix.halfWidthSnap),
                              [.windowCreated(EngineFix.snapshot(1)), .windowCreated(EngineFix.snapshot(2))]).0
        (s, _) = Engine.reduce(s, .command(.consumeOrExpel(.left)))   // w2 joins w1's column
        return s
    }

    static func heights(_ s: State) -> [WindowId: Double] {
        s.layout.targetFrames(scrollOffset: 0, metrics: s.metrics()!).mapValues(\.height)
    }

    @Test func cyclingHeightPinsTheFocusedWindowAndTheStackmateRedivides() {
        var s = Self.stackedPair()
        #expect(Self.heights(s)[WindowId(2)] == 400)

        (s, _) = Engine.reduce(s, .command(.cycleHeight))             // w2 → ⅓
        #expect(s.workspaces.heightSelections[WindowId(2)] == 0)
        let after = Self.heights(s)
        #expect(EngineFix.approxScalar(after[WindowId(2)]!, 800.0 / 3.0))
        #expect(EngineFix.approxScalar(after[WindowId(1)]!, 800 - 800.0 / 3.0))
        #expect(EngineFix.approxScalar(after[WindowId(1)]! + after[WindowId(2)]!, 800))
    }

    /// Auto is a rung, so one verb reaches every selection and gets home again.
    @Test func theHeightCycleWrapsBackThroughAuto() {
        var s = Self.stackedPair()
        var seen: [Int?] = [s.workspaces.heightSelections[WindowId(2)]]
        for _ in 0..<4 {
            (s, _) = Engine.reduce(s, .command(.cycleHeight))
            seen.append(s.workspaces.heightSelections[WindowId(2)])
        }
        #expect(seen == [nil, 0, 1, 2, nil])
        #expect(Self.heights(s)[WindowId(2)] == 400)
    }

    @Test func aPinnedHeightFollowsItsWindowToAnotherWorkspace() {
        var s = Self.stackedPair()
        (s, _) = Engine.reduce(s, .command(.cycleHeight))
        #expect(s.workspaces.heightSelections[WindowId(2)] == 0)

        (s, _) = Engine.reduce(s, .command(.moveToWorkspaceAndFocus(.name(WorkspaceName("2")!))))
        #expect(s.workspaces.workspace(of: WindowId(2)) == WorkspaceName("2")!)
        #expect(s.workspaces.heightSelections[WindowId(2)] == 0)
    }

    @Test func aPinnedHeightDoesNotOutliveItsWindow() {
        var s = Self.stackedPair()
        (s, _) = Engine.reduce(s, .command(.cycleHeight))
        (s, _) = Engine.reduce(s, .windowDestroyed(WindowId(2)))
        #expect(s.workspaces.heightSelections[WindowId(2)] == nil)
    }

    @Test func aHeightCycleWithNothingToActOnIsSilent() {
        let s = EngineFix.booted()
        let (after, fx) = Engine.reduce(s, .command(.cycleHeight))
        #expect(fx.isEmpty)
        #expect(after == s)

        let blind = State(config: Config())                           // no `screensChanged` yet
        let (still, bfx) = Engine.reduce(blind, .command(.cycleHeight))
        #expect(bfx.isEmpty)
        #expect(still == blind)
    }

    @Test func floatingTakesAWindowOffTheStripAndKeepsFocusOnIt() {
        var s = EngineFix.world(2)                       // w2 focused, two columns
        let fx: [Effect]
        (s, fx) = Engine.reduce(s, .command(.float(.toggle)))

        #expect(s.world.isFloating(WindowId(2)))
        #expect(!s.world.participatesInTiling(WindowId(2)))
        #expect(s.layout.columns.count == 1)
        #expect(s.world.focusedWindow == WindowId(2))
        #expect(!fx.contains(.focus(WindowId(1))))
    }

    @Test func tilingAFloatedWindowPutsItBackOnTheStrip() {
        var s = EngineFix.world(2)
        (s, _) = Engine.reduce(s, .command(.float(.on)))
        s = EngineFix.settle(s)
        #expect(s.layout.columns.count == 1)

        let fx: [Effect]
        (s, fx) = Engine.reduce(s, .command(.float(.off)))
        #expect(!s.world.isFloating(WindowId(2)))
        #expect(s.layout.columns.count == 2)
        #expect(s.world.focusedWindow == WindowId(2))
        // It already holds focus; re-asserting it is an AX set that can make an app raise something else.
        #expect(!fx.contains(.focus(WindowId(2))))
    }

    /// `AXDialog` is a claim about presentation (a full-screen Safari window reports it), not a verdict
    /// the user can't overrule.
    @Test func floatOffTilesAWindowWhoseRoleSaysItShouldFloat() {
        var s = EngineFix.booted()
        (s, _) = Engine.reduce(s, .windowCreated(EngineFix.snapshot(1)))
        s = EngineFix.settle(s)
        (s, _) = Engine.reduce(s, .windowCreated(EngineFix.snapshot(2, role: .dialog)))
        s = EngineFix.settle(s)

        #expect(s.world.isFloating(WindowId(2)))
        #expect(s.layout.columns.count == 1)

        s.world.setFocus(WindowId(2))
        (s, _) = Engine.reduce(s, .command(.float(.off)))
        #expect(!s.world.isFloating(WindowId(2)))
        #expect(s.layout.columns.count == 2)
    }

    /// A re-scan rebuilds the window's record wholesale, so the answer is kept beside it.
    @Test func theFloatAnswerSurvivesAReScanAndDiesWithTheWindow() {
        var s = EngineFix.world(1)
        (s, _) = Engine.reduce(s, .command(.float(.on)))

        s.world.insert(EngineFix.snapshot(1))
        #expect(s.world.isFloating(WindowId(1)))

        s.world.remove(WindowId(1))
        #expect(s.world.floating[WindowId(1)] == nil)
    }

    @Test func aFloatThatChangesNothingIsSilent() {
        var s = EngineFix.world(1)
        let (same, fx) = Engine.reduce(s, .command(.float(.off)))    // already tiled
        #expect(fx.isEmpty)
        #expect(same == s)

        s = EngineFix.booted()
        let (empty, efx) = Engine.reduce(s, .command(.float(.toggle)))
        #expect(efx.isEmpty)
        #expect(empty == s)
    }

    /// An unsaved document is entitled to put up a sheet and stay, so the strip waits for
    /// `windowDestroyed`.
    @Test func closingAsksTheAppAndLeavesTheStripAlone() {
        let s = EngineFix.world(2)                       // w2 focused
        let (after, fx) = Engine.reduce(s, .command(.closeWindow))

        #expect(fx == [.closeWindow(WindowId(2))])
        #expect(after == s)
    }

    @Test func theStripClosesRanksOnlyWhenTheDestroyArrives() {
        var s = EngineFix.world(2)
        (s, _) = Engine.reduce(s, .command(.closeWindow))
        #expect(s.layout.columns.count == 2)

        let fx: [Effect]
        (s, fx) = Engine.reduce(s, .windowDestroyed(WindowId(2)))
        #expect(s.layout.columns.count == 1)
        #expect(s.world.focusedWindow == WindowId(1))
        #expect(fx.contains(.focus(WindowId(1))))
    }

    @Test func closingWithNothingFocusedIsSilent() {
        let (s, fx) = Engine.reduce(EngineFix.booted(), .command(.closeWindow))
        #expect(fx.isEmpty)
        #expect(s == EngineFix.booted())
    }

    @Test func execEmitsOneEffectAndChangesNothing() {
        let s = EngineFix.world(2)
        let line = "osascript -e 'tell application \"Ghostty\" to new window'"
        let (after, fx) = Engine.reduce(s, .command(.exec(line)))

        #expect(fx == [.exec(line)])
        #expect(after == s)
        #expect(!after.motion.isTransitioning)
    }

    /// A keybind that launches a terminal has to work on an empty desktop most of all.
    @Test func execWorksWithAnEmptyDesktop() {
        let (s, fx) = Engine.reduce(State(), .command(.exec("ghostty")))
        #expect(fx == [.exec("ghostty")])
        #expect(s == State())
    }

    /// The layer is the shell's, and the setting comes back as `configChanged`.
    @Test func overrideEmitsOneEffectAndChangesNothing() {
        let s = EngineFix.world(2)
        let intent = OverrideIntent.toggle(key: "focus.unfocused-opacity", value: "1")
        let (after, fx) = Engine.reduce(s, .command(.override(intent)))

        #expect(fx == [.override(intent)])
        #expect(after == s)
        #expect(!after.motion.isTransitioning)
        let (empty, resetFx) = Engine.reduce(State(), .command(.override(.reset(key: nil))))
        #expect(resetFx == [.override(.reset(key: nil))])
        #expect(empty == State())
    }

    @Test func destroyingFocusedWindowRefocusesAndReflows() {
        var (s, _) = EngineFix.run(EngineFix.booted(), [
            .windowCreated(EngineFix.snapshot(1)),
            .windowCreated(EngineFix.snapshot(2)),   // focus w2
        ])
        let fx: [Effect]
        (s, fx) = Engine.reduce(s, .windowDestroyed(WindowId(2)))
        #expect(s.world.windows[WindowId(2)] == nil)
        #expect(s.layout.columns.count == 1)
        #expect(s.world.focusedWindow == WindowId(1))
        #expect(fx.contains(.focus(WindowId(1))))
    }

    @Test func destroyingUnfocusedWindowKeepsFocusAndReflows() {
        var (s, _) = EngineFix.run(EngineFix.booted(), [
            .windowCreated(EngineFix.snapshot(1)),
            .windowCreated(EngineFix.snapshot(2)),   // focus w2
        ])
        let fx: [Effect]
        (s, fx) = Engine.reduce(s, .windowDestroyed(WindowId(1)))
        #expect(s.world.focusedWindow == WindowId(2))
        #expect(s.layout.columns.count == 1)
        #expect(!fx.contains(.focus(WindowId(2))))
    }

    @Test func minimizeLeavesTheStripAndRefocuses() {
        var (s, _) = EngineFix.run(EngineFix.booted(), [
            .windowCreated(EngineFix.snapshot(1)),
            .windowCreated(EngineFix.snapshot(2)),   // focus w2
        ])
        let fx: [Effect]
        (s, fx) = Engine.reduce(s, .windowMinimized(WindowId(2)))
        #expect(s.world.tiledWindowIds == [WindowId(1)])
        #expect(s.layout.columns.count == 1)
        #expect(s.world.focusedWindow == WindowId(1))
        #expect(fx.contains(.focus(WindowId(1))))
    }

    @Test func deminimizeRejoinsTheStripAndFocuses() {
        var (s, _) = EngineFix.run(EngineFix.booted(), [
            .windowCreated(EngineFix.snapshot(1)),
            .windowCreated(EngineFix.snapshot(2)),
        ])
        (s, _) = Engine.reduce(s, .windowMinimized(WindowId(2)))
        let fx: [Effect]
        (s, fx) = Engine.reduce(s, .windowDeminimized(WindowId(2)))
        #expect(s.world.tiledWindowIds.contains(WindowId(2)))
        #expect(s.world.focusedWindow == WindowId(2))
        #expect(fx.contains(.focus(WindowId(2))))
    }

    // Native full screen

    static func moves(_ effects: [Effect]) -> [Effect] {
        effects.filter {
            switch $0 {
            case .setFrame, .park, .capture, .beginTransition: true
            default: false
            }
        }
    }

    static func touches(_ effects: [Effect], _ id: WindowId) -> Bool {
        effects.contains {
            switch $0 {
            case .setFrame(let w, _), .park(let w, _), .capture(_, let w, _): w == id
            default: false
            }
        }
    }

    /// Handing focus on would take the user straight back out of full screen.
    @Test func fullScreenKeepsTheColumnAndTheKeyboardAndMovesNothing() {
        var (s, _) = EngineFix.run(EngineFix.booted(), [
            .windowCreated(EngineFix.snapshot(1)),
            .windowCreated(EngineFix.snapshot(2)),   // focus w2
        ])
        let columns = s.layout.columns
        let fx: [Effect]
        (s, fx) = Engine.reduce(s, .windowFullScreen(WindowId(2), true))
        #expect(s.layout.columns == columns)
        #expect(s.world.focusedWindow == WindowId(2))
        #expect(Self.moves(fx).isEmpty)
        #expect(!s.world.isOnScreen(WindowId(2)))
    }

    @Test func aWindowInFullScreenIsNotPlaced() {
        var (s, _) = EngineFix.run(EngineFix.booted(), [
            .windowCreated(EngineFix.snapshot(1)),
            .windowCreated(EngineFix.snapshot(2)),
        ])
        s = EngineFix.settle(Engine.reduce(s, .windowFullScreen(WindowId(2), true)).0)
        let display = Rect(x: 0, y: 0, width: 1000, height: 800)
        let (_, fx) = EngineFix.run(s, [.windowFrameChanged(WindowId(2), display),
                                        .windowSelfPlaced(WindowId(2))])
        #expect(!fx.contains { if case .setFrame(WindowId(2), _) = $0 { true } else { false } })
    }

    /// The app restores the slot nothing moved, and the window is already the one in front.
    @Test func leavingFullScreenMovesNothing() throws {
        var (s, _) = EngineFix.run(EngineFix.booted(), [
            .windowCreated(EngineFix.snapshot(1)),
            .windowCreated(EngineFix.snapshot(2)),
        ])
        let slot = try #require(s.world.windows[WindowId(2)]?.frame)
        s = EngineFix.settle(Engine.reduce(s, .windowFullScreen(WindowId(2), true)).0)
        s = EngineFix.run(s, [.windowFrameChanged(WindowId(2), Rect(x: 0, y: 0, width: 1000, height: 800)),
                              .windowFrameChanged(WindowId(2), slot)]).0
        let (next, fx) = Engine.reduce(s, .windowFullScreen(WindowId(2), false))
        #expect(Self.moves(fx).isEmpty)
        #expect(!fx.contains(.focus(WindowId(2))))
        #expect(next.world.isOnScreen(WindowId(2)))
    }

    @Test func aColumnMovedWhileAwayIsWhereTheWindowIsPutBack() throws {
        var (s, _) = EngineFix.run(EngineFix.booted(), [
            .windowCreated(EngineFix.snapshot(1)),
            .windowCreated(EngineFix.snapshot(2)),   // focus w2
        ])
        let left = try #require(s.world.windows[WindowId(2)]?.frame)
        s = EngineFix.settle(Engine.reduce(s, .windowFullScreen(WindowId(2), true)).0)

        let (moved, moving) = Engine.reduce(s, .command(.moveWindow(.left)))
        let (settled, sequence) = EngineFix.settleRecording(moved, moving)
        s = settled
        #expect(sequence.contains { if case .beginTransition = $0 { true } else { false } })
        #expect(!Self.touches(sequence, WindowId(2)))
        #expect(s.layout.columnIndex(ofWindow: WindowId(2)) == 0)

        s = EngineFix.run(s, [.windowFrameChanged(WindowId(2), left)]).0
        let (_, fx) = Engine.reduce(s, .windowFullScreen(WindowId(2), false))
        let target = try #require(fx.compactMap { effect -> Rect? in
            if case .setFrame(WindowId(2), let frame) = effect { frame } else { nil }
        }.first)
        #expect(target != left)
    }

    @Test func theColumnKeepsItsWidthWhileTheWindowIsAway() throws {
        var s = EngineFix.world(3)                                    // w1 | w2 | w3, w3 focused
        s = EngineFix.settle(Engine.reduce(s, .command(.grow(.percent(20)))).0)
        let before = try #require(s.layout.columns.last)
        #expect(before.windowIds == [WindowId(3)])

        s = EngineFix.settle(Engine.reduce(s, .windowFullScreen(WindowId(3), true)).0)
        #expect(s.layout.columns.last == before)
        s = EngineFix.settle(Engine.reduce(s, .windowFullScreen(WindowId(3), false)).0)
        #expect(s.layout.columns.last == before)
        #expect(s.workspaces.awayPlaces.isEmpty)
    }

    @Test func aWindowOpenedWhileAnotherIsFullScreenStartsOnTheLadder() throws {
        var s = EngineFix.world(2)
        s = EngineFix.settle(Engine.reduce(s, .command(.grow(.percent(20)))).0)
        let grown = try #require(s.layout.columns.last?.widthOverride)
        s = EngineFix.settle(Engine.reduce(s, .windowFullScreen(WindowId(2), true)).0)
        s = EngineFix.settle(Engine.reduce(s, .windowCreated(EngineFix.snapshot(3))).0)

        let fresh = try #require(s.layout.columns.first { $0.windowIds == [WindowId(3)] })
        #expect(fresh.widthOverride == nil)
        #expect(fresh.widthPreset == 0)
        #expect(s.layout.columns.first { $0.windowIds == [WindowId(2)] }?.widthOverride == grown)
    }

    @Test func aWindowClosedInFullScreenTakesItsColumn() {
        var s = EngineFix.world(3)
        s = EngineFix.settle(Engine.reduce(s, .windowFullScreen(WindowId(3), true)).0)
        s = EngineFix.settle(Engine.reduce(s, .windowDestroyed(WindowId(3))).0)
        #expect(s.layout.allWindowIds == [WindowId(1), WindowId(2)])
        #expect(s.workspaces.awayPlaces.isEmpty)
    }

    // Away and back

    private func apps(_ bundles: [String]) -> State {
        var s = EngineFix.booted()
        for (i, bundle) in bundles.enumerated() {
            s = EngineFix.run(s, [.windowCreated(EngineFix.snapshot(UInt64(i + 1), bundle: bundle))]).0
            s = EngineFix.settle(s)
        }
        return s
    }

    /// ⌘H arrives a window at a time, and focusing a hidden app's window unhides it.
    @Test func hidingAnAppHandsFocusPastItsOtherWindows() {
        var s = focusing(apps(["a", "b", "b", "c"]), 2)
        let first: [Effect]
        (s, first) = EngineFix.run(s, [.windowHidden(WindowId(2))])
        #expect(!first.contains(.focus(WindowId(3))))
        #expect(first.contains(.focus(WindowId(4))))
        let second: [Effect]
        (s, second) = EngineFix.run(s, [.windowHidden(WindowId(3))])
        #expect(!second.contains { if case .focus = $0 { true } else { false } })
        #expect(s.layout.allWindowIds == [WindowId(1), WindowId(4)])

        for id: UInt64 in [2, 3] { s = EngineFix.settle(EngineFix.run(s, [.windowUnhidden(WindowId(id))]).0) }
        #expect(s.layout.allWindowIds == [WindowId(1), WindowId(2), WindowId(3), WindowId(4)])
        #expect(s.world.focusedWindow == WindowId(4))
    }

    /// The Dock takes one window, not an app.
    @Test func minimizingHandsFocusToTheNeighbourOfTheSameApp() {
        var s = focusing(apps(["a", "b", "b", "c"]), 2)
        let fx: [Effect]
        (s, fx) = EngineFix.run(s, [.windowMinimized(WindowId(2))])
        #expect(fx.contains(.focus(WindowId(3))))
    }

    private func focusing(_ s: State, _ id: UInt64) -> State {
        var s = s
        while let focused = s.world.focusedWindow, focused != WindowId(id) {
            s = EngineFix.settle(Engine.reduce(s, .command(.focus(.left))).0)
        }
        return s
    }

    @Test func aRestoredWindowComesBackWhereItStoodAtItsWidth() throws {
        var s = focusing(EngineFix.world(3), 2)
        s = EngineFix.settle(Engine.reduce(s, .command(.grow(.percent(20)))).0)
        let grown = try #require(s.layout.columns[1].widthOverride)

        s = EngineFix.settle(Engine.reduce(s, .windowMinimized(WindowId(2))).0)
        #expect(s.layout.allWindowIds == [WindowId(1), WindowId(3)])
        let fx: [Effect]
        (s, fx) = EngineFix.run(s, [.windowDeminimized(WindowId(2))])

        #expect(s.layout.allWindowIds == [WindowId(1), WindowId(2), WindowId(3)])
        #expect(s.layout.columns[1].widthOverride == grown)
        #expect(s.world.focusedWindow == WindowId(2))
        #expect(fx.contains(.focus(WindowId(2))))
        #expect(s.workspaces.awayPlaces.isEmpty)
    }

    /// Focus is the app's to say.
    @Test func anUnhiddenWindowComesBackWithoutTakingFocus() throws {
        var s = focusing(apps(["a", "b", "c"]), 2)
        s = EngineFix.settle(Engine.reduce(s, .command(.grow(.percent(20)))).0)
        let grown = try #require(s.layout.columns[1].widthOverride)
        s = EngineFix.settle(Engine.reduce(s, .windowHidden(WindowId(2))).0)
        s = EngineFix.settle(Engine.reduce(s, .focusChanged(WindowId(1), origin: .system)).0)

        let fx: [Effect]
        (s, fx) = EngineFix.run(s, [.windowUnhidden(WindowId(2))])
        #expect(s.layout.allWindowIds == [WindowId(1), WindowId(2), WindowId(3)])
        #expect(s.layout.columns[1].widthOverride == grown)
        #expect(s.world.focusedWindow == WindowId(1))
        #expect(!fx.contains(.focus(WindowId(2))))
    }

    /// The second to leave stood beside a window already gone.
    @Test(arguments: [[2, 3], [3, 2]], [[2, 3], [3, 2]])
    func neighboursComeBackInTheirOrder(leaving: [UInt64], returning: [UInt64]) {
        var s = EngineFix.world(4)                                    // w1 | w2 | w3 | w4
        for id in leaving {
            s = EngineFix.settle(Engine.reduce(s, .windowMinimized(WindowId(id))).0)
        }
        #expect(s.layout.allWindowIds == [WindowId(1), WindowId(4)])
        for id in returning {
            s = EngineFix.run(s, [.windowDeminimized(WindowId(id))]).0
            s = EngineFix.settle(s)
        }
        #expect(s.layout.allWindowIds == [WindowId(1), WindowId(2), WindowId(3), WindowId(4)])
    }

    @Test func aWindowComesBackIntoTheStackItLeft() throws {
        var s = EngineFix.world(3)                                    // w3 focused
        s = EngineFix.settle(Engine.reduce(s, .command(.consumeOrExpel(.left))).0)
        let stack = try #require(s.layout.columns.last)
        #expect(stack.windowIds == [WindowId(2), WindowId(3)])

        s = EngineFix.settle(Engine.reduce(s, .windowMinimized(WindowId(2))).0)
        #expect(s.layout.columns.last?.windowIds == [WindowId(3)])
        s = EngineFix.run(s, [.windowDeminimized(WindowId(2))]).0
        #expect(s.layout.columns.count == 2)
        #expect(s.layout.columns.last?.id == stack.id)
        #expect(s.layout.columns.last?.windowIds == [WindowId(2), WindowId(3)])
    }

    // Away from a workspace the user has left.

    private static let two = WorkspaceName("2")!

    /// w1 on workspace 1, w2 on workspace 2, the user on 1 and w2 away.
    private func awayOnTwo(hidden: Bool = false) -> State {
        var s = apps(["a", "b"])
        s = EngineFix.settle(Engine.reduce(s, .command(.moveToWorkspaceAndFocus(.name(Self.two)))).0)
        let leave: Event = hidden ? .windowHidden(WindowId(2)) : .windowMinimized(WindowId(2))
        s = EngineFix.settle(Engine.reduce(s, leave).0)
        s = EngineFix.settle(Engine.reduce(s, .command(.focusWorkspace(.name(.first)))).0)
        return s
    }

    /// The user asked for that window.
    @Test func aWindowRestoredFromAnotherWorkspaceTakesTheUserToIt() {
        var s = awayOnTwo()
        #expect(s.monitors.shown == .first)
        s = EngineFix.settle(EngineFix.run(s, [.windowDeminimized(WindowId(2))]).0)
        #expect(s.workspaces.workspace(of: WindowId(2)) == Self.two)
        #expect(s.monitors.shown == Self.two)
        #expect(s.world.focusedWindow == WindowId(2))
    }

    @Test func anUnhiddenWindowOutOfViewStaysThere() {
        var s = awayOnTwo(hidden: true)
        s = EngineFix.settle(EngineFix.run(s, [.windowUnhidden(WindowId(2))]).0)
        #expect(s.workspaces.workspace(of: WindowId(2)) == Self.two)
        #expect(s.monitors.shown == .first)
        #expect(s.world.focusedWindow == WindowId(1))
    }

    /// The app's focus report decides, in either order: before the window is back, or after.
    @Test(arguments: [true, false])
    func anUnhiddenWindowTheAppFocusesTakesTheUserToIt(focusFirst: Bool) {
        var s = awayOnTwo(hidden: true)
        let focus = Event.focusChanged(WindowId(2), origin: .system)
        let events: [Event] = focusFirst ? [focus, .windowUnhidden(WindowId(2))]
                                         : [.windowUnhidden(WindowId(2)), focus]
        for event in events { s = EngineFix.settle(Engine.reduce(s, event).0) }
        #expect(s.workspaces.workspace(of: WindowId(2)) == Self.two)
        #expect(s.monitors.shown == Self.two)
        #expect(s.world.focusedWindow == WindowId(2))
    }

    // Where focus goes when a window with no place on the strip leaves it

    @Test func closingAFloatFocusesTheStripPlaceItLeftRatherThanTheStripsFront() {
        var s = EngineFix.world(3)                          // w1 | w2 | w3, w3 focused
        (s, _) = Engine.reduce(s, .command(.float(.on)))    // w3 floats, still focused
        s = EngineFix.settle(s)
        #expect(s.layout.allWindowIds == [WindowId(1), WindowId(2)])
        #expect(s.world.lastTiledFocus == WindowId(2))

        let fx: [Effect]
        (s, fx) = Engine.reduce(s, .windowDestroyed(WindowId(3)))
        #expect(s.world.focusedWindow == WindowId(2))       // *not* w1
        #expect(fx.contains(.focus(WindowId(2))))
    }

    @Test func closingADialogFocusesTheWindowItOpenedOver() {
        var s = EngineFix.world(2)                          // w1 | w2, w2 focused
        (s, _) = Engine.reduce(s, .windowCreated(EngineFix.snapshot(3, role: .dialog)))
        (s, _) = Engine.reduce(s, .focusChanged(WindowId(3), origin: .system))
        s = EngineFix.settle(s)
        #expect(s.world.focusedWindow == WindowId(3))
        #expect(s.layout.columns.count == 2)

        let fx: [Effect]
        (s, fx) = Engine.reduce(s, .windowDestroyed(WindowId(3)))
        #expect(s.world.focusedWindow == WindowId(2))
        #expect(fx.contains(.focus(WindowId(2))))
    }

    @Test func theStripMemoryWalksToTheSuccessorWhenItsWindowCloses() {
        var s = EngineFix.world(3)                          // w1 | w2 | w3
        (s, _) = Engine.reduce(s, .command(.float(.on)))    // w3 floats; the memory becomes w2
        s = EngineFix.settle(s)

        (s, _) = Engine.reduce(s, .windowDestroyed(WindowId(2)))
        #expect(s.world.focusedWindow == WindowId(3))
        #expect(s.world.lastTiledFocus == WindowId(1))      // w2's place, now w1's

        let fx: [Effect]
        (s, fx) = Engine.reduce(s, .windowDestroyed(WindowId(3)))
        #expect(s.world.focusedWindow == WindowId(1))
        #expect(fx.contains(.focus(WindowId(1))))
    }

    /// What the focus stack buys over `lastTiledFocus`, which never names a window off the strip.
    @Test func closingADialogReturnsToTheDialogItOpenedOutOf() {
        var s = EngineFix.world(2)                          // w1 | w2, w2 focused
        (s, _) = Engine.reduce(s, .windowCreated(EngineFix.snapshot(3, role: .dialog)))
        (s, _) = Engine.reduce(s, .focusChanged(WindowId(3), origin: .system))
        (s, _) = Engine.reduce(s, .windowCreated(EngineFix.snapshot(4, role: .dialog)))
        (s, _) = Engine.reduce(s, .focusChanged(WindowId(4), origin: .system))
        s = EngineFix.settle(s)
        #expect(s.layout.columns.count == 2)

        let fx: [Effect]
        (s, fx) = Engine.reduce(s, .windowDestroyed(WindowId(4)))
        #expect(s.world.focusedWindow == WindowId(3))       // *not* w2, the strip place behind both
        #expect(fx.contains(.focus(WindowId(3))))
    }

    @Test func theStackSkipsAWindowInTheDock() {
        var s = EngineFix.world(2)                          // w1 | w2, w2 focused
        (s, _) = Engine.reduce(s, .windowCreated(EngineFix.snapshot(3, role: .dialog)))
        (s, _) = Engine.reduce(s, .focusChanged(WindowId(3), origin: .system))
        (s, _) = Engine.reduce(s, .windowMinimized(WindowId(2)))   // newer than w1, and unreachable
        s = EngineFix.settle(s)
        #expect(s.world.focusedWindow == WindowId(3))

        let fx: [Effect]
        (s, fx) = Engine.reduce(s, .windowDestroyed(WindowId(3)))
        #expect(s.world.focusedWindow == WindowId(1))
        #expect(fx.contains(.focus(WindowId(1))))
    }

    @Test func theLastColumnClosingHandsFocusToAFloatStandingInTheOpen() {
        var s = EngineFix.world(2)                          // w1 | w2, w2 focused
        (s, _) = Engine.reduce(s, .command(.float(.on)))    // w2 floats, still focused
        (s, _) = Engine.reduce(s, .focusChanged(WindowId(1), origin: .system))
        s = EngineFix.settle(s)
        #expect(s.layout.allWindowIds == [WindowId(1)])

        let fx: [Effect]
        (s, fx) = Engine.reduce(s, .windowDestroyed(WindowId(1)))
        #expect(s.layout.columns.isEmpty)
        #expect(s.world.focusedWindow == WindowId(2))
        #expect(fx.contains(.focus(WindowId(2))))
    }

    @Test func closingTheLastFloatLeavesFocusNowhere() {
        var s = EngineFix.world(1)
        (s, _) = Engine.reduce(s, .command(.float(.on)))
        s = EngineFix.settle(s)
        #expect(s.layout.columns.isEmpty)

        let fx: [Effect]
        (s, fx) = Engine.reduce(s, .windowDestroyed(WindowId(1)))
        #expect(s.world.focusedWindow == nil)
        #expect(!fx.contains { if case .focus = $0 { return true }; return false })
    }

    @Test func geometryCommandsNoOpWithNoDisplay() {
        // No `screensChanged` yet: truth still folds, but nothing can be placed.
        var s = State()
        let fx1: [Effect]
        (s, fx1) = Engine.reduce(s, .windowCreated(EngineFix.snapshot(1)))
        #expect(s.world.windows[WindowId(1)] != nil)
        #expect(s.world.focusedWindow == WindowId(1))
        #expect(fx1.isEmpty)

        let fx2: [Effect]
        (s, fx2) = Engine.reduce(s, .command(.focus(.left)))
        #expect(fx2.isEmpty)

        let fx3: [Effect]
        (s, fx3) = Engine.reduce(s, .screensChanged([MonitorInfo(id: MonitorId(1), frame: EngineFix.displayFrame)]))
        #expect(EngineFix.placement(of: WindowId(1), in: fx3) != nil)
    }

    @Test func transitionFeedbackEventsAreInertWhenIdle() {
        // `axFailed` alone changes state: it records that a frame never happened, which changes only
        // what the next placement asks. Re-placing here would busy-loop a hung app.
        let (s0, _) = EngineFix.run(EngineFix.booted(), [.windowCreated(EngineFix.snapshot(1))])
        for event: Event in [.tick(dt: 0.016), .axLanded(WindowId(1)),
                             .captureReady(WindowId(1)), .crossfadeDone(MonitorId(1)), .holdTimeout(MonitorId(1))] {
            let (s1, fx) = Engine.reduce(s0, event)
            #expect(fx.isEmpty)
            #expect(s1 == s0)
        }

        let (failed, fx) = Engine.reduce(s0, .axFailed(WindowId(1)))
        #expect(fx.isEmpty, "still emits nothing — the retry is the next real event, not this one")
        #expect(failed.world.unverified == [WindowId(1)])
    }

}
