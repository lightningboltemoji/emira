import Foundation
import Testing
@testable import EmiraCore

@Suite struct HoistTests {

    /// Every on-screen float is named, so "not hoisted" is a claim about `.covered`, not an empty
    /// list.
    static func shown(_ s: State) -> [WindowId] {
        s.hoists.filter { $0.state == .covered }.map(\.window)
    }

    /// A float keeps the frame it had, the tiled one, so the `windowFrameChanged` is its app putting
    /// it back to its own size.
    static func floatOverATile() -> State {
        var s = EngineFix.booted(config: EngineFix.fullWidth)
        s = EngineFix.run(s, [.windowCreated(EngineFix.snapshot(1)),
                              .windowCreated(EngineFix.snapshot(2))]).0
        // Focusing the tiled window is what buries the float on a real desktop.
        s = EngineFix.run(s, [.command(.float(.on)), .windowFrameChanged(WindowId(2), float)]).0
        return EngineFix.run(s, [.focusChanged(WindowId(1), origin: .system)]).0
    }

    /// Inside the 1000×800 display, and inside a full-width column's frame.
    static let float = Rect(x: 200, y: 200, width: 300, height: 200)

    @Test func aFloatBuriedByATiledWindowIsHoistedWhereItStands() {
        let s = Self.floatOverATile()
        #expect(Self.shown(s) == [WindowId(2)])
        #expect(s.hoists.first?.frame == Self.float)
        #expect(s.hoists.first?.monitor == MonitorId(1))
    }

    /// A hoist is a photograph that can't be dragged or scrolled.
    @Test func aFloatNothingCoversIsNotHoisted() {
        var s = EngineFix.booted(config: EngineFix.fullWidth)
        s = EngineFix.run(s, [.windowCreated(EngineFix.snapshot(1)),
                              .windowCreated(EngineFix.snapshot(2))]).0
        s = EngineFix.run(s, [.command(.float(.on)), .windowFrameChanged(WindowId(2), Self.float)]).0
        #expect(Self.shown(s).isEmpty)
        #expect(s.hoists.map(\.state) == [.standby])
    }

    @Test func focusingAHoistedFloatTakesItsHoistDown() {
        var s = Self.floatOverATile()
        #expect(!s.hoists.isEmpty)

        let (after, fx) = Engine.reduce(s, .hoistClicked(WindowId(2)))
        #expect(fx.prefix(2) == [.focus(WindowId(2)), .raise(WindowId(2))])
        // Written ahead of its echo, since an app need not post one.
        #expect(after.world.focusedWindow == WindowId(2))
        #expect(Self.shown(after).isEmpty)

        s = EngineFix.run(after, [.focusChanged(WindowId(2), origin: .ours)]).0
        #expect(Self.shown(s).isEmpty)
    }

    @Test func aFloatTheTaxonomyChoseIsNotHoisted() {
        var s = EngineFix.booted(config: EngineFix.fullWidth)
        s = EngineFix.run(s, [.windowCreated(EngineFix.snapshot(1)),
                              .windowCreated(EngineFix.snapshot(2, role: .dialog, frame: Self.float))]).0
        s = EngineFix.run(s, [.focusChanged(WindowId(1), origin: .system)]).0
        #expect(s.world.isFloating(WindowId(2)))
        #expect(s.hoists.isEmpty)
    }

    @Test func aDialogARoleRuleFloatsIsHoisted() {
        var config = EngineFix.fullWidth
        config.windowRules = [WindowRule(role: .dialog, float: true)]
        var s = EngineFix.booted(config: config)
        s = EngineFix.run(s, [.windowCreated(EngineFix.snapshot(1)),
                              .windowCreated(EngineFix.snapshot(2, bundle: "com.example.vpn", role: .dialog,
                                                                frame: Self.float))]).0
        s = EngineFix.run(s, [.focusChanged(WindowId(2), origin: .system),
                              .focusChanged(WindowId(1), origin: .system)]).0
        #expect(s.world.isFloatedByChoice(WindowId(2)))
        #expect(Self.shown(s) == [WindowId(2)])
    }

    @Test func floatOnAdoptsAWindowTheTaxonomyFloated() {
        var s = EngineFix.booted(config: EngineFix.fullWidth)
        s = EngineFix.run(s, [.windowCreated(EngineFix.snapshot(1)),
                              .windowCreated(EngineFix.snapshot(2, role: .dialog, frame: Self.float))]).0
        s = EngineFix.run(s, [.focusChanged(WindowId(2), origin: .system),
                              .command(.float(.on)),
                              .focusChanged(WindowId(1), origin: .system)]).0
        #expect(s.world.isFloatedByChoice(WindowId(2)))
        #expect(Self.shown(s) == [WindowId(2)])
    }

    @Test func aFloatOffTheStripsWayIsNotHoisted() {
        // `halfWidth`, so the one remaining column is 500 wide and there is screen to the right of it.
        var s = EngineFix.booted(config: EngineFix.halfWidth)
        s = EngineFix.run(s, [.windowCreated(EngineFix.snapshot(1)),
                              .windowCreated(EngineFix.snapshot(2))]).0
        s = EngineFix.run(s, [.command(.float(.on)),
                              // Beside the column, not over it.
                              .windowFrameChanged(WindowId(2), Rect(x: 600, y: 200,
                                                                    width: 300, height: 200)),
                              .focusChanged(WindowId(1), origin: .system)]).0
        #expect(Self.shown(s).isEmpty)
        // Standby is on screen, not "something could cover it", or a float would leave and re-enter the
        // set as the strip scrolled under it, filming each way for a picture nobody saw.
        #expect(s.hoists.map(\.state) == [.standby])
    }

    @Test func aMinimizedFloatIsNotHoisted() {
        var s = Self.floatOverATile()
        #expect(!Self.shown(s).isEmpty)
        s = EngineFix.run(s, [.windowMinimized(WindowId(2))]).0
        #expect(s.hoists.isEmpty)
    }

    /// Ordered out or faded to nothing, and kept: a picture of it would show a window nobody can see.
    @Test func aFloatTheServerStoppedDrawingIsNotHoisted() {
        var s = Self.floatOverATile()
        s = EngineFix.run(s, [.windowShown(WindowId(2), false)]).0
        #expect(s.hoists.isEmpty)
        #expect(Engine.reduce(s, .hoistClicked(WindowId(2))).1.isEmpty, "and nothing is left to click")

        // A reminder that comes back is the window that left.
        s = EngineFix.run(s, [.windowShown(WindowId(2), true)]).0
        #expect(Self.shown(s) == [WindowId(2)])
    }

    /// A tiled window's place is the strip's, which the last placement pass already answered.
    @Test func aTiledWindowTheServerStoppedDrawingKeepsItsPlace() {
        var s = Self.floatOverATile()
        s = EngineFix.run(s, [.windowShown(WindowId(1), false)]).0
        #expect(s.world.isOnScreen(WindowId(1)))
        #expect(Self.shown(s) == [WindowId(2)])
    }

    @Test func aDestroyedFloatIsUnhoistedByTheSameEffect() {
        let s = Self.floatOverATile()
        let (after, fx) = Engine.reduce(s, .windowDestroyed(WindowId(2)))
        #expect(after.hoists.isEmpty)
        #expect(fx.contains(.setHoists([])))
    }

    @Test func anUnchangedAnswerEmitsNothing() {
        let s = Self.floatOverATile()
        let (_, fx) = Engine.reduce(s, .tick(dt: 1.0 / 120))
        #expect(!fx.contains { if case .setHoists = $0 { true } else { false } })
    }

    /// Only the lower float is covered by a tiled window, and hoisting it alone would draw it over a
    /// float really in front of it.
    @Test func overlappingHoistsKeepTheirOwnOrder() {
        // `halfWidth`: w1's column is 500 wide, so w3 can overlap w2 while clearing the strip entirely.
        var s = EngineFix.booted(config: EngineFix.halfWidth)
        s = EngineFix.run(s, [.windowCreated(EngineFix.snapshot(1)),
                              .windowCreated(EngineFix.snapshot(2)),
                              .windowCreated(EngineFix.snapshot(3))]).0
        // w2 straddles the column; w3 clears it and is pulled in only by the closure.
        s = EngineFix.run(s, [.focusChanged(WindowId(2), origin: .system), .command(.float(.on)),
                              .windowFrameChanged(WindowId(2), Rect(x: 400, y: 200,
                                                                    width: 300, height: 200)),
                              .focusChanged(WindowId(3), origin: .system), .command(.float(.on)),
                              .windowFrameChanged(WindowId(3), Rect(x: 600, y: 250,
                                                                    width: 300, height: 200)),
                              .focusChanged(WindowId(1), origin: .system)]).0
        #expect(Self.shown(s) == [WindowId(2), WindowId(3)])
    }

    /// With no `focusedAt` entry of its own, a float would rank behind the window it opened out of and
    /// go up as a picture filmed before its app had drawn anything into it.
    @Test func aFloatIsNotHoistedByTheWindowItOpenedOutOf() {
        var config = EngineFix.fullWidth
        config.windowRules = [WindowRule(smallerThanFocused: 0.8, fromFocusedApp: true, float: true)]
        var s = EngineFix.booted(config: config)
        s = EngineFix.run(s, [.windowCreated(EngineFix.snapshot(1))]).0
        // Small enough for the rule, and over the full-width column it opened out of.
        s = EngineFix.run(s, [.windowCreated(EngineFix.snapshot(2, frame: Self.float))]).0

        #expect(s.world.isFloatedByChoice(WindowId(2)))
        #expect(s.world.focusedWindow == WindowId(1))
        #expect(Self.shown(s).isEmpty)
        #expect(s.hoists.map(\.state) == [.standby])
    }

    /// An app reports focus on nothing while opening a window emira hasn't bound yet.
    @Test func aStaleNilFocusReportDoesNotBuryAFreshFloat() {
        var config = EngineFix.fullWidth
        config.windowRules = [WindowRule(smallerThanFocused: 0.8, fromFocusedApp: true, float: true)]
        var s = EngineFix.booted(config: config)
        s = EngineFix.run(s, [.windowCreated(EngineFix.snapshot(1)),
                              .windowCreated(EngineFix.snapshot(2, frame: Self.float))]).0
        s = EngineFix.run(s, [.focusChanged(nil, origin: .system)]).0
        #expect(Self.shown(s).isEmpty)
    }

    @Test func aMinimizedArrivalIsOnTopOfNothing() {
        var s = EngineFix.booted(config: EngineFix.fullWidth)
        s = EngineFix.run(s, [.windowCreated(EngineFix.snapshot(1))]).0
        let minimized = WindowSnapshot(id: WindowId(2), bundleId: "com.test.app", title: "w",
                                       role: .standard, frame: Self.float, isMinimized: true)
        s = EngineFix.run(s, [.windowCreated(minimized)]).0
        #expect(s.world.focusedAt[WindowId(2)] == nil)
    }

    @Test func aDesktopNothingHasFocusedShowsNothing() {
        var s = EngineFix.booted(config: EngineFix.fullWidth)
        s.world.insert(EngineFix.snapshot(1))
        s.world.insert(EngineFix.snapshot(2, frame: Self.float))
        s.world.setFloating(WindowId(2), true)
        #expect(s.hoistBindings().map(\.state) == [.standby])
    }

    /// An app may raise its main window over a dialog it keeps focused, and the server's reading is
    /// then the only news.
    @Test func clickingAFloatBuriedWhileFocusedRaisesIt() {
        var s = EngineFix.booted(config: EngineFix.fullWidth)
        s = EngineFix.run(s, [.windowCreated(EngineFix.snapshot(1)),
                              .windowCreated(EngineFix.snapshot(2))]).0
        s = EngineFix.run(s, [.command(.float(.on)), .windowFrameChanged(WindowId(2), Self.float),
                              .stackRead(WindowId(2), over: [WindowId(1)])]).0
        #expect(s.world.focusedWindow == WindowId(2))
        #expect(Self.shown(s) == [WindowId(2)])

        s = EngineFix.run(s, [.hoistClicked(WindowId(2))]).0
        #expect(Self.shown(s).isEmpty)
    }

    // The window server's reading (`Event.stackRead`)

    @Test func aFloatTheServerShowsInFrontIsNotHoisted() {
        var s = Self.floatOverATile()
        #expect(Self.shown(s) == [WindowId(2)])
        s = EngineFix.run(s, [.stackRead(WindowId(2), over: [])]).0
        #expect(Self.shown(s).isEmpty)
        #expect(s.hoists.map(\.state) == [.standby])
        // Nobody's focus moved.
        #expect(s.world.focusedWindow == WindowId(1))
    }

    @Test func aFloatTheServerShowsBuriedIsHoisted() {
        var s = EngineFix.booted(config: EngineFix.fullWidth)
        s = EngineFix.run(s, [.windowCreated(EngineFix.snapshot(1)),
                              .windowCreated(EngineFix.snapshot(2))]).0
        s = EngineFix.run(s, [.command(.float(.on)), .windowFrameChanged(WindowId(2), Self.float)]).0
        #expect(Self.shown(s).isEmpty)

        s = EngineFix.run(s, [.stackRead(WindowId(2), over: [WindowId(1)])]).0
        #expect(Self.shown(s) == [WindowId(2)])
        #expect(s.world.focusedWindow == WindowId(2))
    }

    @Test func aReadingThatAgreesOrDoesNotApplyChangesNothing() {
        let s = Self.floatOverATile()
        let (agreed, _) = Engine.reduce(s, .stackRead(WindowId(2), over: [WindowId(1)]))
        #expect(agreed == s)

        var t = EngineFix.booted(config: EngineFix.fullWidth)
        t = EngineFix.run(t, [.windowCreated(EngineFix.snapshot(1)),
                              .windowCreated(EngineFix.snapshot(2, role: .dialog, frame: Self.float))]).0
        let (declined, fx) = Engine.reduce(t, .stackRead(WindowId(2), over: [WindowId(1)]))
        #expect(declined == t)
        #expect(fx.isEmpty)
    }

    @Test func aReadingNamesOnlyWindowsEmiraPlacedAsBuryingOne() {
        var s = Self.floatOverATile()
        s = EngineFix.run(s, [.windowCreated(EngineFix.snapshot(3, role: .dialog,
                                                                frame: Rect(x: 250, y: 250, width: 100, height: 100)))]).0
        s = EngineFix.run(s, [.stackRead(WindowId(2), over: [WindowId(3)])]).0
        #expect(Self.shown(s).isEmpty)
    }
}
