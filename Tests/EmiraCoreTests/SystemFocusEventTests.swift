import Foundation
import Testing
@testable import EmiraCore

@Suite struct SystemFocusEventTests {

    /// Two ½-width columns fill the 1000-pt viewport exactly, so a two-window world is entirely on
    /// screen and a third column is unambiguously off it.
    static let twoUp = EngineFix.halfWidthSnap

    /// One full-width column *is* the viewport, so column *n* is on screen only at offset 1000*n*.
    static let oneColumn = Config(widthPresets: PresetCycle([.proportion(1.0)]),
                                  transitionMode: .off)

    private static func policy(_ mode: SystemFocusEvents, _ base: Config) -> Config {
        var config = base
        config.systemFocusEvents = mode
        return config
    }

    private func world(_ count: UInt64, _ mode: SystemFocusEvents, _ base: Config = twoUp) -> State {
        EngineFix.world(count, config: Self.policy(mode, base))
    }

    private func run(_ s: State, _ events: [Event]) -> (State, [Effect]) {
        EngineFix.run(s, events)
    }

    private func systemEvent(_ id: WindowId?) -> Event { .focusChanged(id, origin: .system) }

    private func moveToWorkspace(_ name: Character) -> Event {
        .command(.moveToWorkspace(.name(WorkspaceName(name)!)))
    }

    private func focused(in fx: [Effect]) -> [WindowId] {
        fx.compactMap { if case .focus(let w) = $0 { return w }; return nil }
    }

    private func onScreen(_ s: State) -> Set<WindowId> {
        Set(s.layout.visibleWindowIds(scrollOffset: s.viewport.offset.current,
                                      metrics: s.metrics()!))
    }

    private func expectRefused(_ before: State, _ report: Event,
                               sourceLocation: SourceLocation = #_sourceLocation) {
        let restore = before.world.focusedWindow
        let (after, fx) = Engine.reduce(before, report)
        #expect(fx == [.restoreFocus(restore!)], "expected one restoring focus, got \(fx)",
                sourceLocation: sourceLocation)
        #expect(after == before, "a refusal changed the state", sourceLocation: sourceLocation)
    }

    private func expectAdmitted(_ before: State, _ report: Event, _ id: WindowId,
                                sourceLocation: SourceLocation = #_sourceLocation) {
        let (after, _) = Engine.reduce(before, report)
        #expect(after.world.focusedWindow == id, sourceLocation: sourceLocation)
    }

    // An app raising itself on another workspace

    /// Dismissing a floating reminder is enough to make an app raise its window on another workspace.
    @Test func anAppRaisingItselfOnAnotherWorkspaceIsRefusedUnderOnScreen() {
        var s = world(2, .onScreen, Self.oneColumn)
        s = run(s, [moveToWorkspace("3")]).0        // window 2 leaves; focus falls to window 1
        let away = WindowId(2)
        #expect(s.workspaces.workspace(of: away) == WorkspaceName("3")!)
        #expect(s.monitors.shown == .first)
        #expect(s.world.focusedWindow == WindowId(1))

        expectRefused(s, systemEvent(away))
    }

    @Test func theSameReportUnderRespectStillSwitchesWorkspaces() {
        var s = world(2, .respect, Self.oneColumn)
        s = run(s, [moveToWorkspace("3")]).0
        let away = WindowId(2)

        let (after, fx) = Engine.reduce(s, systemEvent(away))
        #expect(after.monitors.shown == WorkspaceName("3")!)
        #expect(after.world.focusedWindow == away)
        #expect(focused(in: fx).isEmpty, "the shell already moved focus; asking again is an echo")
    }

    @Test func respectAdmitsEveryReportTheOtherModesRefuse() {
        var s = world(3, .respect, Self.oneColumn)
        s = run(s, [moveToWorkspace("3")]).0
        for id in s.world.windows.keys.sorted() {
            expectAdmitted(s, systemEvent(id), id)
        }
    }

    // `on-screen`: honoured iff you can already see it

    @Test func onScreenAdmitsAClickOnAWindowThatIsAlreadyVisible() {
        let s = world(2, .onScreen)
        #expect(onScreen(s) == [WindowId(1), WindowId(2)])
        #expect(s.world.focusedWindow == WindowId(2))

        expectAdmitted(s, systemEvent(WindowId(1)), WindowId(1))
    }

    /// Why the predicate asks about the viewport and not the address: parked is parked either way.
    @Test func onScreenRefusesAColumnScrolledOffTheViewport() {
        let s = world(3, .onScreen, Self.oneColumn)      // one column fills the screen
        #expect(onScreen(s) == [WindowId(3)])
        #expect(s.world.focusedWindow == WindowId(3))

        expectRefused(s, systemEvent(WindowId(1)))
    }

    @Test func onScreenAdmitsAFloatBecauseAFloatIsInView() {
        var s = world(2, .onScreen, Self.oneColumn)
        let dialog = WindowId(9)
        s = run(s, [.windowCreated(EngineFix.snapshot(9, role: .dialog))]).0
        #expect(s.world.isFloating(dialog))
        #expect(s.workspaces.workspace(of: dialog) == nil, "a float is on no strip")
        s = run(s, [systemEvent(WindowId(2))]).0        // put focus somewhere refusable-from

        expectAdmitted(s, systemEvent(dialog), dialog)
    }

    /// `participatesInTiling` alone would admit this for the float's reason, so the predicate tests
    /// minimized and hidden first.
    @Test func onScreenRefusesAMinimizedWindowEvenThoughItIsOffTheStripLikeAFloat() {
        var s = world(2, .onScreen)
        let hidden = WindowId(1)
        s = run(s, [.windowMinimized(hidden)]).0
        #expect(s.world.windows[hidden]?.isMinimized == true)
        #expect(s.workspaces.workspace(of: hidden) == nil, "off the strip, exactly like a float")
        #expect(s.world.focusedWindow == WindowId(2))

        expectRefused(s, systemEvent(hidden))
    }

    @Test func onScreenRefusesAWindowOfAnAppThatIsHidden() {
        var s = world(2, .onScreen)
        s = run(s, [systemEvent(WindowId(2))]).0
        s.world.setAppHidden("com.test.app", true)
        s.workspaces.reconcile(tiledWindowIds: s.world.tiledWindowIds, onto: s.monitors.shown)
        #expect(!s.world.participatesInTiling(WindowId(1)))

        expectRefused(s, systemEvent(WindowId(1)))
    }

    // `ignore`: honoured only for windows emira does not place

    @Test func ignoreRefusesEvenAWindowThatIsPlainlyOnScreen() {
        let s = world(2, .ignore)
        #expect(onScreen(s) == [WindowId(1), WindowId(2)])

        expectRefused(s, systemEvent(WindowId(1)))
    }

    /// emira has no opinion on where a float sits, and at this layer a modal dialog and a Cmd-Tab are one
    /// notification.
    @Test func ignoreStillAdmitsAWindowEmiraDoesNotPlace() {
        var s = world(2, .ignore)
        let dialog = WindowId(9)
        s = run(s, [.windowCreated(EngineFix.snapshot(9, role: .dialog))]).0
        #expect(s.world.isFloating(dialog))

        expectAdmitted(s, systemEvent(dialog), dialog)
    }

    /// Focus is set up by the arrangement, never by a report: a report is under test, and one refused
    /// mid-setup would leave the three runs standing somewhere different.
    @Test func theThreeModesFormANestedLadder() {
        let focus = WindowId(3)

        func admitted(_ mode: SystemFocusEvents) -> Set<WindowId> {
            var s = world(4, mode, Self.twoUp)
            s = run(s, [moveToWorkspace("3")]).0                             // window 4 goes away
            s = run(s, [.windowCreated(EngineFix.snapshot(9, role: .dialog))]).0   // a float
            s = run(s, [.windowMinimized(WindowId(1))]).0                    // and one in the Dock
            #expect(s.world.focusedWindow == focus, "\(mode) lost its footing")
            #expect(onScreen(s) == [WindowId(2), focus], "\(mode): \(onScreen(s))")
            return Set(s.world.windows.keys.filter { id in
                id != focus && Engine.reduce(s, systemEvent(id)).0.world.focusedWindow == id
            })
        }

        let strictest = admitted(.ignore)
        let middle = admitted(.onScreen)
        let loosest = admitted(.respect)
        #expect(strictest == [WindowId(9)], "\(strictest)")                  // the float alone
        #expect(middle == [WindowId(9), WindowId(2)], "\(middle)")           // …plus the neighbour
        #expect(loosest == [WindowId(9), WindowId(2), WindowId(1), WindowId(4)], "\(loosest)")
        #expect(strictest.isSubset(of: middle) && middle.isSubset(of: loosest))
    }

    // What is never refused, whatever the policy

    @Test func ourOwnFocusIsNeverRefusedEvenUnderIgnore() {
        let s = world(3, .ignore, Self.oneColumn)
        #expect(s.world.focusedWindow == WindowId(3))

        // The command moves focus and announces it…
        let (moved, fx) = Engine.reduce(s, .command(.focus(.left)))
        #expect(moved.world.focusedWindow == WindowId(2))
        #expect(focused(in: fx) == [WindowId(2)])
        // …and the AX echo of that announcement comes back, naming a window `ignore` would refuse from
        // any other source. Absorbed, not fought.
        let settled = EngineFix.settle(moved, fx)
        let (echoed, echoFx) = Engine.reduce(settled, .focusChanged(WindowId(2), origin: .ours))
        #expect(echoFx.isEmpty, "the echo produced \(echoFx)")
        #expect(echoed.world.focusedWindow == WindowId(2))
    }

    /// Refusing it would break ⌘N: an app focuses its new window before emira adopts it.
    @Test func focusLeavingEveryManagedWindowIsNeverRefused() {
        for mode in SystemFocusEvents.allCases {
            let s = world(2, mode)
            let (after, fx) = Engine.reduce(s, systemEvent(nil))
            #expect(after.world.focusedWindow == nil, "\(mode) held on to focus")
            #expect(fx.isEmpty, "\(mode) emitted \(fx)")
        }
    }

    @Test func aNewWindowStillTakesFocusUnderIgnore() {
        var s = world(2, .ignore)
        s = run(s, [systemEvent(nil)]).0                    // the clear that precedes every ⌘N
        let (after, _) = run(s, [.windowCreated(EngineFix.snapshot(3))])
        #expect(after.world.focusedWindow == WindowId(3))
    }

    /// A report behind a clear finds `World.focusedWindow` gone, and reading that as nothing to answer
    /// with would let any app bypass the policy by clearing focus first.
    @Test func aReportBehindAFocusClearIsStillRefused() {
        var s = world(3, .ignore, Self.oneColumn)
        let anchor = WindowId(3)
        #expect(s.world.focusedWindow == anchor)

        s = run(s, [systemEvent(nil)]).0
        #expect(s.world.focusedWindow == nil, "the clear is honoured — focus really is on nothing")
        #expect(s.world.lastTiledFocus == anchor, "but where the user was is not forgotten")

        let (after, fx) = Engine.reduce(s, systemEvent(WindowId(1)))
        #expect(fx == [.restoreFocus(anchor)], "refused, and focus goes back where the user was")
        #expect(after == s, "a refusal changed the state")
    }

    /// Also the anchor's focused-strip gate: `lastTiledFocus` here names a window two strips away, and a
    /// `.focus` restoring it would come back as our own echo and reveal across workspaces.
    @Test func aRefusalOnAnEmptyWorkspaceRestoresFocusOnNothing() {
        var s = world(2, .ignore, Self.oneColumn)
        s = run(s, [moveToWorkspace("3"), moveToWorkspace("3")]).0   // both leave; this strip is empty
        let home = s.monitors.shown
        #expect(s.layout.columns.isEmpty, "nothing on the focused strip to anchor to")
        #expect(s.world.focusedWindow == nil)
        #expect(s.world.lastTiledFocus == WindowId(1), "a stale anchor, now two strips away")

        // A report naming the *other* window over there, so the stale anchor is not simply the subject.
        let (after, fx) = Engine.reduce(s, systemEvent(WindowId(2)))
        #expect(fx == [.focusNothing(MonitorId(1))], "nothing to restore to is not consent")
        #expect(after.monitors.shown == home)
        #expect(after == s)
    }

    @Test func aDockClickFromAnEmptyWorkspaceStaysPut() {
        var s = world(2, .onScreen, Self.oneColumn)
        s = run(s, [.command(.focusWorkspace(.name(WorkspaceName("2")!)))]).0
        let home = s.monitors.shown
        #expect(s.layout.columns.isEmpty)
        #expect(s.world.focusedWindow == nil)

        for clicked in [WindowId(1), WindowId(2)] {
            let (after, fx) = Engine.reduce(s, systemEvent(clicked))
            #expect(fx == [.focusNothing(MonitorId(1))], "clicking \(clicked) emitted \(fx)")
            #expect(after.monitors.shown == home, "clicking \(clicked) moved the desktop")
            #expect(after == s)
        }
    }

    @Test func theSameDockClickUnderRespectStillFollows() {
        var s = world(2, .respect, Self.oneColumn)
        s = run(s, [.command(.focusWorkspace(.name(WorkspaceName("2")!)))]).0

        let (after, _) = Engine.reduce(s, systemEvent(WindowId(1)))
        #expect(after.monitors.shown == .first)
        #expect(after.world.focusedWindow == WindowId(1))
    }

    /// A Dock click arrives as a clear and then the window.
    @Test func aDockClickOntoAnotherWorkspaceDoesNotDragTheDesktop() {
        var s = world(2, .onScreen, Self.oneColumn)
        s = run(s, [moveToWorkspace("3")]).0             // window 2 goes away; focus falls to window 1
        let away = WindowId(2)
        let home = s.monitors.shown
        #expect(s.world.focusedWindow == WindowId(1))

        s = run(s, [systemEvent(nil)]).0                 // the clear the activation rides in on
        let (after, fx) = Engine.reduce(s, systemEvent(away))

        #expect(after.monitors.shown == home, "the desktop followed a report it had refused")
        #expect(fx == [.restoreFocus(WindowId(1))])
        #expect(after == s)
    }

    /// A `.focus` at it would be an AX write that can make an app raise a different window.
    @Test func aReportNamingTheAlreadyFocusedWindowEmitsNoRestore() {
        let s = world(3, .ignore, Self.oneColumn)
        #expect(s.world.focusedWindow == WindowId(3))

        let (after, fx) = Engine.reduce(s, systemEvent(WindowId(3)))
        #expect(!EngineFix.hasEffect(fx) { if case .focus = $0 { return true }; return false })
        #expect(after.world.focusedWindow == WindowId(3))
    }

    /// Otherwise a booting daemon would swallow every focus report it sees.
    @Test func nothingIsRefusedBeforeADisplayIsKnown() {
        var s = State(config: Self.policy(.ignore, Self.twoUp))
        for raw in UInt64(1)...2 { s = Engine.reduce(s, .windowCreated(EngineFix.snapshot(raw))).0 }
        #expect(s.metrics() == nil)

        expectAdmitted(s, systemEvent(WindowId(1)), WindowId(1))
    }

    /// Under a raised cover `World.placedOnScreen` is already the destination's set, since the reals
    /// teleported, so refusing would fight a reveal in flight.
    @Test func aWindowTheLiveScrollIsHeadedForCountsAsOnScreen() {
        var config = Self.policy(.onScreen, EngineFix.fullWidth)
        config.transitionMode = .smooth
        var s = EngineFix.world(3, config: config)
        #expect(s.world.focusedWindow == WindowId(3))

        // Scroll left to window 1 and raise the cover, but do not let it settle.
        var (moving, fx) = Engine.reduce(s, .command(.focus(.left)))
        (moving, fx) = Engine.reduce(moving, .command(.focus(.left)))
        for id in EngineFix.capturedIds(in: fx) {
            (moving, _) = Engine.reduce(moving, .captureReady(id))
        }
        (moving, _) = Engine.reduce(moving, .coverOnScreen(MonitorId(1)))
        s = moving
        #expect(s.motion.isTransitioning)
        let target = WindowId(1)
        #expect(!onScreen(s).contains(target), "the viewport has not arrived yet")

        expectAdmitted(s, systemEvent(target), target)
    }

    /// Through the capture head no real window has moved, and reading the destination here would refuse
    /// the window still on the glass, with an AX write that yanks focus off the click.
    @Test func aWindowStillOnScreenThroughTheCaptureHeadIsNotRefused() {
        var config = Self.policy(.onScreen, EngineFix.fullWidth)
        config.transitionMode = .smooth
        var s = EngineFix.world(3, config: config)
        #expect(s.world.focusedWindow == WindowId(3))
        #expect(onScreen(s) == [WindowId(3)])

        // `focus left` opens a session aimed a screen away. No capture has answered, so the cover is not
        // up, nothing has been teleported, and window 3 is still the one the user is looking at.
        (s, _) = Engine.reduce(s, .command(.focus(.left)))
        #expect(s.motion.phase(of: s.monitors.focused) == .capturing)
        #expect(s.world.focusedWindow == WindowId(2))
        #expect(s.viewport.offset.target != s.viewport.offset.current)

        // Changing your mind and clicking straight back onto window 3 must be honoured.
        expectAdmitted(s, systemEvent(WindowId(3)), WindowId(3))
    }

    /// `snap` aims by writing both ends of the offset, so only the placement's own record still says
    /// where the windows are.
    @Test func aWindowStillOnScreenThroughASnappedCaptureHeadIsNotRefused() {
        var config = Self.policy(.onScreen, EngineFix.fullWidth)
        config.transitionMode = .snap
        var s = EngineFix.world(3, config: config)
        #expect(onScreen(s) == [WindowId(3)])
        let placed = s.world.placedOnScreen

        (s, _) = Engine.reduce(s, .command(.focus(.left)))
        #expect(s.motion.phase(of: s.monitors.focused) == .capturing)
        #expect(s.viewport.offset.current == s.viewport.offset.target, "snap aims by arriving")
        #expect(s.world.placedOnScreen == placed, "but no window has been asked to go anywhere")

        expectAdmitted(s, systemEvent(WindowId(3)), WindowId(3))
    }

    /// Why the record is the `setFrame`-or-`park` decision and not the offset behind it: the capture head
    /// can restructure the strip without re-placing a window, and the last offset, read against the new
    /// strip, points past its end.
    @Test func aStructuralEditInTheCaptureHeadDoesNotStrandTheRecord() {
        var config = Self.policy(.onScreen, EngineFix.fullWidth)
        config.transitionMode = .smooth
        var s = EngineFix.world(3, config: config)
        #expect(onScreen(s) == [WindowId(3)])       // three full-width columns; w3 fills the screen

        (s, _) = Engine.reduce(s, .command(.focus(.left)))
        #expect(s.motion.phase(of: s.monitors.focused) == .capturing)

        // The leftmost column closes while the head is still open: -1000 pt of strip, nothing teleported.
        (s, _) = Engine.reduce(s, .windowDestroyed(WindowId(1)))
        #expect(s.motion.phase(of: s.monitors.focused) == .capturing, "still no cover, so still nothing has been asked to move")
        #expect(onScreen(s).isEmpty, "the offset now points past the end of the strip it was measured on")
        #expect(s.world.placedOnScreen == [WindowId(3)], "but w3 is where the placement left it")

        expectAdmitted(s, systemEvent(WindowId(3)), WindowId(3))
    }
}
