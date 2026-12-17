import Foundation
import Testing
@testable import EmiraCore

@Suite struct MonitorRefTests {

    private let left = MonitorId(1), right = MonitorId(2), below = MonitorId(3)

    private func desktop() -> State {
        var s = State()
        s.setMonitors([
            MonitorInfo(id: left, frame: Rect(x: 0, y: 0, width: 1000, height: 800)),
            MonitorInfo(id: right, frame: Rect(x: 1000, y: 0, width: 1000, height: 800)),
            MonitorInfo(id: below, frame: Rect(x: 0, y: 800, width: 1000, height: 800)),
        ])
        return s
    }

    @Test func anIndexNamesTheNthDisplayOneBased() {
        let s = desktop()
        #expect(s.resolve(.index(1)) == left)
        #expect(s.resolve(.index(2)) == right)
        #expect(s.resolve(.index(3)) == below)
    }

    /// Resolving to the acting display is how "nowhere to go" is spelled, and every verb turns it into
    /// silence.
    @Test func nextAndPreviousClampAtTheEndsOfTheEnumeration() {
        var s = desktop()
        #expect(s.resolve(.previous) == left)         // already the first
        #expect(s.resolve(.next) == right)
        #expect(s.resolve(.index(99)) == below)       // past the end ⇒ the last
        s.monitors.focus(below)
        #expect(s.resolve(.next) == below)            // already the last
        #expect(s.resolve(.previous) == right)
    }

    @Test func theWrappingRefsComeRoundAtTheEnds() {
        var s = desktop()
        #expect(s.resolve(.previousWrapping) == below)
        #expect(s.resolve(.nextWrapping) == right)
        s.monitors.focus(below)
        #expect(s.resolve(.nextWrapping) == left)
        #expect(s.resolve(.previousWrapping) == right)
    }

    /// With two displays either one names the other, so a single key sends work back and forth.
    @Test func withTwoDisplaysEitherWrappingRefIsTheOther() {
        var s = State()
        s.setMonitors([
            MonitorInfo(id: left, frame: Rect(x: 0, y: 0, width: 1000, height: 800)),
            MonitorInfo(id: right, frame: Rect(x: 1000, y: 0, width: 1000, height: 800)),
        ])
        #expect(s.resolve(.nextWrapping) == right)
        #expect(s.resolve(.previousWrapping) == right)
        s.monitors.focus(right)
        #expect(s.resolve(.nextWrapping) == left)
        #expect(s.resolve(.previousWrapping) == left)
    }

    @Test func aLoneDisplayWrapsToItself() {
        var s = State()
        s.setMonitors([MonitorInfo(id: left, frame: Rect(x: 0, y: 0, width: 1000, height: 800))])
        #expect(s.resolve(.nextWrapping) == left)
        #expect(s.resolve(.previousWrapping) == left)
    }

    /// `below` enumerates after `right`, so reaching it with `down` is spatial, not positional.
    @Test func aDirectionFindsTheNearestDisplayThatWay() {
        var s = desktop()
        #expect(s.resolve(.direction(.right)) == right)
        #expect(s.resolve(.direction(.down)) == below)
        s.monitors.focus(below)
        #expect(s.resolve(.direction(.up)) == left)   // core y grows downward
    }

    @Test func aDirectionWithNothingThatWayResolvesToTheActingMonitor() {
        let s = desktop()
        #expect(s.resolve(.direction(.left)) == left)
        #expect(s.resolve(.direction(.up)) == left)
    }

    /// The direction's own axis decides; the cross axis only breaks ties.
    @Test func theNearerDisplayWinsEvenWhenItIsFurtherOffAxis() {
        var s = State()
        let near = MonitorId(7), far = MonitorId(8)
        s.setMonitors([
            MonitorInfo(id: left, frame: Rect(x: 0, y: 0, width: 1000, height: 800)),
            MonitorInfo(id: far, frame: Rect(x: 3000, y: 0, width: 1000, height: 800)),
            MonitorInfo(id: near, frame: Rect(x: 1000, y: 600, width: 1000, height: 800)),
        ])
        #expect(s.resolve(.direction(.right)) == near)
    }

    @Test func aRefNamesNothingWithNoDisplayAttached() {
        let s = State()
        #expect(s.resolve(.index(1)) == nil)
        #expect(s.resolve(.next) == nil)
        #expect(s.resolve(.nextWrapping) == nil)
        #expect(s.resolve(.direction(.right)) == nil)
    }
}

@Suite struct WorkspaceRefAcrossDisplaysTests {

    private let left = MonitorId(1), right = MonitorId(2)

    private func desktop() -> State {
        var s = State(config: EngineFix.halfWidthSnap)
        s.setMonitors([MonitorInfo(id: left, frame: Rect(x: 0, y: 0, width: 1000, height: 800)),
                       MonitorInfo(id: right, frame: Rect(x: 1000, y: 0, width: 1000, height: 800))])
        return s
    }

    @Test func oneDisplayReachesTheWholeDomain() {
        var s = State()
        s.setMonitors([MonitorInfo(id: left, frame: Rect(x: 0, y: 0, width: 1000, height: 800))])
        #expect(s.monitors.reachable == WorkspaceName.all)
    }

    @Test func relativeMotionStepsOverAnotherDisplaysAddresses() {
        let s = desktop()
        let here = s.monitors.shown
        let theirs = try! #require(s.monitors.shown(on: right))
        #expect(theirs == here.next, "the fixture wants the neighbouring address on the other screen")

        #expect(!s.monitors.reachable.contains(theirs))
        #expect(s.resolve(.next) == theirs.next)
    }

    @Test func anAbsoluteNameResolvesToItselfWhicheverDisplayHoldsIt() {
        let s = desktop()
        let theirs = try! #require(s.monitors.shown(on: right))
        #expect(s.resolve(.name(theirs)) == theirs)
    }
}

@Suite struct MonitorCommandTests {

    static let left = MonitorId(1), right = MonitorId(2)
    static let leftFrame = Rect(x: 0, y: 0, width: 1000, height: 800)
    static let rightFrame = Rect(x: 1000, y: 0, width: 1000, height: 800)

    static func desktop(_ count: UInt64, config: Config = EngineFix.halfWidthSnap) -> State {
        var s = State(config: config)
        (s, _) = Engine.reduce(s, .screensChanged([MonitorInfo(id: left, frame: leftFrame),
                                                   MonitorInfo(id: right, frame: rightFrame)]))
        for raw in 1...max(count, 1) where count > 0 {
            let (next, fx) = Engine.reduce(s, .windowCreated(EngineFix.snapshot(raw)))
            s = EngineFix.settle(next, fx)
        }
        return s
    }

    static func run(_ s: State, _ command: Command) -> State {
        let (next, fx) = Engine.reduce(s, .command(command))
        return EngineFix.settle(next, fx)
    }

    static func sits(_ s: State, _ id: WindowId, on frame: Rect) -> Bool {
        guard let window = s.world.windows[id]?.frame else { return false }
        return frame.contains(Point(x: window.midX, y: window.midY)) && s.world.isOnScreen(id)
    }

    // focus-workspace

    @Test func focusingAnAddressAnotherDisplayShowsMovesTheUserRatherThanTheWorkspace() {
        let s = Self.desktop(2)
        let here = s.monitors.shown
        let theirs = try! #require(s.monitors.shown(on: Self.right))

        let after = Self.run(s, .focusWorkspace(.name(theirs)))
        #expect(after.monitors.focused == Self.right)
        #expect(after.monitors.shown(on: Self.right) == theirs)
        #expect(after.monitors.shown(on: Self.left) == here, "the display we left kept its address")
    }

    @Test func focusingAnUnheldAddressSwitchesTheDisplayWeAreOn() {
        let s = Self.desktop(2)
        let free = try! #require(s.monitors.reachable.first { s.monitors.monitor(of: $0) == nil })

        let after = Self.run(s, .focusWorkspace(.name(free)))
        #expect(after.monitors.focused == Self.left)
        #expect(after.monitors.shown(on: Self.left) == free)
    }

    // focus-monitor

    @Test func focusMonitorMovesTheUserAndLeavesBothStripsAlone() {
        let s = Self.desktop(2)
        let here = s.monitors.shown
        let theirs = try! #require(s.monitors.shown(on: Self.right))

        let after = Self.run(s, .focusMonitor(.index(2)))
        #expect(after.monitors.focused == Self.right)
        #expect(after.monitors.shown == theirs)
        #expect(after.monitors.shown(on: Self.left) == here)
        // The second display is showing an empty address, so emira's focus rests on nothing at all.
        #expect(after.world.focusedWindow == nil)
    }

    /// Why `Monitors.focused` is stored rather than derived: an empty display can hold focus.
    @Test func aWindowOpenedAfterFocusingAnEmptyDisplayLandsOnIt() {
        var s = Self.run(Self.desktop(2), .focusMonitor(.index(2)))
        let theirs = try! #require(s.monitors.shown(on: Self.right))

        let (next, fx) = Engine.reduce(s, .windowCreated(EngineFix.snapshot(9)))
        s = EngineFix.settle(next, fx)

        #expect(s.workspaces.workspace(of: WindowId(9)) == theirs)
        #expect(Self.sits(s, WindowId(9), on: Self.rightFrame))
    }

    @Test func focusingTheDisplayWeAreOnIsSilent() {
        let s = Self.desktop(2)
        let (_, fx) = Engine.reduce(s, .command(.focusMonitor(.index(1))))
        #expect(fx.isEmpty)
    }

    // move-to-monitor

    @Test func moveToMonitorSendsTheWindowToWhatThatDisplayIsShowing() {
        let s = Self.desktop(2)
        let moved = try! #require(s.world.focusedWindow)
        let theirs = try! #require(s.monitors.shown(on: Self.right))

        let after = Self.run(s, .moveToMonitor(.index(2)))
        #expect(after.workspaces.workspace(of: moved) == theirs)
        #expect(Self.sits(after, moved, on: Self.rightFrame))
        // Focus stays behind, on this display, on the window the departure left in view.
        #expect(after.monitors.focused == Self.left)
        #expect(after.world.focusedWindow != moved)
        #expect(after.world.focusedWindow != nil)
    }

    @Test func moveToMonitorAndFocusFollowsTheWindowAcross() {
        let s = Self.desktop(2)
        let moved = try! #require(s.world.focusedWindow)

        let after = Self.run(s, .moveToMonitorAndFocus(.direction(.right)))
        #expect(after.monitors.focused == Self.right)
        #expect(after.world.focusedWindow == moved)
        #expect(Self.sits(after, moved, on: Self.rightFrame))
    }

    @Test func moveToWorkspaceAndFocusFollowsTheAddressToItsOwnDisplay() {
        let s = Self.desktop(2)
        let moved = try! #require(s.world.focusedWindow)
        let theirs = try! #require(s.monitors.shown(on: Self.right))

        let after = Self.run(s, .moveToWorkspaceAndFocus(.name(theirs)))
        #expect(after.monitors.focused == Self.right)
        #expect(after.world.focusedWindow == moved)
        #expect(Self.sits(after, moved, on: Self.rightFrame))
    }

    // move-workspace-to-monitor

    static func addresses(_ text: String) -> [WorkspaceName] { text.map { WorkspaceName($0)! } }

    /// The acting display showing `5`, with occupied `3` and `7` equidistant either side and `1` far
    /// off: a fallback with a choice to make, and a tie.
    static func occupiedEitherSide(config: Config = EngineFix.halfWidthSnap) -> State {
        var s = desktop(1, config: config)                  // window 1 on the launch address
        for (offset, name) in addresses("357").enumerated() {
            s = run(s, .focusWorkspace(.name(name)))
            let (next, fx) = Engine.reduce(s, .windowCreated(EngineFix.snapshot(UInt64(offset + 2))))
            s = EngineFix.settle(next, fx)
        }
        return run(s, .focusWorkspace(.name(WorkspaceName("5")!)))
    }

    @Test func moveWorkspaceToMonitorHandsTheAddressOverAndTheDestinationShowsIt() {
        let s = Self.desktop(2)
        let travelling = s.monitors.shown

        let after = Self.run(s, .moveWorkspaceToMonitor(.index(2)))
        #expect(after.monitors.shown(on: Self.right) == travelling)
        #expect(after.monitors.monitor(of: travelling) == Self.right)
        for id in after.workspaces[travelling].allWindowIds {
            #expect(Self.sits(after, id, on: Self.rightFrame), "\(id) is still on the old display")
        }
    }

    @Test func theSourceFallsBackToItsNearestOccupiedAddressForwardWinningTies() {
        let s = Self.occupiedEitherSide()
        #expect(s.monitors.owned(of: Self.left) == Self.addresses("1357"))

        let after = Self.run(s, .moveWorkspaceToMonitor(.index(2)))
        #expect(after.monitors.shown(on: Self.left) == WorkspaceName("7")!)
        #expect(after.monitors.focused == Self.left, "the plain verb leaves the keyboard where it was")
        #expect(after.world.focusedWindow == WindowId(4), "…on what that address was last looking at")
    }

    @Test func theAndFocusVariantFollowsTheWorkspaceToItsNewDisplay() {
        let s = Self.occupiedEitherSide()
        let travelling = s.monitors.shown
        let wasFocused = try! #require(s.world.focusedWindow)

        let after = Self.run(s, .moveWorkspaceToMonitorAndFocus(.index(2)))
        #expect(after.monitors.focused == Self.right)
        #expect(after.monitors.shown == travelling)
        #expect(after.world.focusedWindow == wasFocused)
    }

    @Test func theTravellingWorkspaceKeepsItsScrollOffset() {
        var s = Self.desktop(3, config: EngineFix.fullWidth)
        s = Self.run(s, .focus(.right))                 // scroll the strip off its origin
        let travelling = s.monitors.shown
        let scrolled = s.motion.offset(of: Self.left).current
        #expect(scrolled > 0)

        let after = Self.run(s, .moveWorkspaceToMonitor(.index(2)))
        #expect(EngineFix.approxScalar(after.workspaces[scrollOffsetOf: travelling], scrolled))
    }

    @Test func handingAWorkspaceToTheDisplayItIsAlreadyOnIsSilent() {
        let s = Self.desktop(2)
        let (_, fx) = Engine.reduce(s, .command(.moveWorkspaceToMonitor(.index(1))))
        #expect(fx.isEmpty)
    }

    // `focus <direction>` never crosses displays

    /// Crossing displays is `focus-monitor`'s job, so a direction keeps one meaning.
    @Test func focusDirectionStopsAtTheEndOfItsOwnStrip() {
        var s = Self.desktop(2, config: EngineFix.fullWidth)
        s = Self.run(s, .focus(.right))                 // onto the last column
        let last = s.world.focusedWindow

        let after = Self.run(s, .focus(.right))
        #expect(after.world.focusedWindow == last)
        #expect(after.monitors.focused == Self.left)
    }

    // How many covers each verb raises

    @Test func handingAWorkspaceOverOpensACoverOnEachDisplay() {
        let s = Self.occupiedEitherSide(config: EngineFix.fullWidth)
        let (after, _) = Engine.reduce(s, .command(.moveWorkspaceToMonitor(.index(2))))
        #expect(after.motion.transitioningMonitors == [Self.left, Self.right])
    }

    @Test func sendingAWindowToAParkedAddressCoversOneScreen() {
        let s = Self.desktop(3, config: EngineFix.fullWidth)
        let parked = s.resolve(WorkspaceRef.next)
        let (after, _) = Engine.reduce(s, .command(.moveToWorkspace(.name(parked))))
        #expect(after.motion.transitioningMonitors == [Self.left])
    }
}
