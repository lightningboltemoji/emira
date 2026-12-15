import Foundation
import Testing
@testable import EmiraCore

@Suite struct WorkspaceRefTests {

    private let w1 = WindowId(1), w2 = WindowId(2)
    private func name(_ c: Character) -> WorkspaceName { WorkspaceName(c)! }

    /// One display's `Monitors.reachable`: the whole domain.
    private let anywhere = WorkspaceName.all

    @Test func anAbsoluteNameResolvesToItselfFromAnywhere() {
        let ws = Workspaces()
        #expect(ws.resolve(.name(name("c")), from: .first, within: anywhere) == name("c"))
        #expect(ws.resolve(.name(.first), from: name("c"), within: anywhere) == .first)
        #expect(ws.resolve(.name(.last), from: name("c"), within: anywhere) == .last)
    }

    @Test func nextAndPreviousStepOneAddressWhetherOrNotItExists() {
        let ws = Workspaces()                       // only the launch address materialized
        #expect(ws.resolve(.next, from: .first, within: anywhere) == name("2"))
        #expect(ws.materialized == [.first])        // …and resolving materialized nothing
        #expect(ws.resolve(.next, from: name("9"), within: anywhere) == name("0"))
        #expect(ws.resolve(.previous, from: name("9"), within: anywhere) == name("8"))
        // The digit/letter seam is after "0", not before it.
        #expect(ws.resolve(.next, from: name("0"), within: anywhere) == name("a"))
    }

    /// Resolving to the workspace you're on is how "nowhere to go" is spelled, and the reducer turns it
    /// into silence.
    @Test func relativeMotionClampsAtBothEndsOfTheDomain() {
        let ws = Workspaces()
        #expect(ws.resolve(.previous, from: .first, within: anywhere) == .first)   // at "1" — the launch address
        #expect(ws.resolve(.next, from: .last, within: anywhere) == .last)         // at "z"
    }

    @Test func theOccupiedMotionsSkipEmptyAddressesIncludingVisitedOnes() {
        var ws = Workspaces()
        ws.reconcile(tiledWindowIds: [w1], onto: name("3"))     // "3" holds a window
        ws.materialize(name("5"))                               // materialized, and left empty
        ws.reconcile(tiledWindowIds: [w1, w2], onto: name("8")) // "8" holds one too

        #expect(ws.materialized == [.first, name("3"), name("5"), name("8")])
        #expect(ws.resolve(.nextOccupied, from: .first, within: anywhere) == name("3"))
        #expect(ws.resolve(.next, from: .first, within: anywhere) == name("2"))   // the plain motion does not skip

        #expect(ws.resolve(.nextOccupied, from: name("3"), within: anywhere) == name("8"))     // "5" is empty ⇒ passed over
        #expect(ws.resolve(.previousOccupied, from: name("3"), within: anywhere) == name("3")) // nothing below ⇒ stay put
        #expect(ws.resolve(.previousOccupied, from: name("8"), within: anywhere) == name("3"))
        #expect(ws.resolve(.nextOccupied, from: name("8"), within: anywhere) == name("8"))     // nothing above ⇒ stay put
    }
}

@Suite struct WorkspaceCommandTests {

    /// One column is the viewport, so column *n* sits at strip offset `1000n`.
    static let oneColumn = Config(widthPresets: PresetCycle([.proportion(1.0)]),
                                  transitionMode: .off)

    /// Two half-width columns fill the viewport, so a switch moves the whole strip between tiled and
    /// parked.
    static let twoUp = EngineFix.halfWidthSnap

    private func name(_ c: Character) -> WorkspaceName { WorkspaceName(c)! }

    private let home = WorkspaceName.first
    private let other = WorkspaceName("2")!

    private func world(_ count: UInt64, config: Config = oneColumn) -> State {
        EngineFix.world(count, config: config)
    }

    private func run(_ s: State, _ events: [Event]) -> (State, [Effect]) {
        EngineFix.run(s, events)
    }

    private func focusWorkspace(_ name: WorkspaceName) -> Event {
        .command(.focusWorkspace(.name(name)))
    }

    private func moveToWorkspace(_ name: WorkspaceName) -> Event {
        .command(.moveToWorkspace(.name(name)))
    }

    private func focused(in fx: [Effect]) -> [WindowId] {
        fx.compactMap { if case .focus(let w) = $0 { return w }; return nil }
    }

    private func parked(in fx: [Effect]) -> Set<WindowId> {
        Set(fx.compactMap { if case .park(let w, _) = $0 { return w }; return nil })
    }

    private func tiled(in fx: [Effect]) -> Set<WindowId> {
        Set(fx.compactMap { if case .setFrame(let w, _) = $0 { return w }; return nil })
    }

    /// Not `tiled(in:)`: the effect stream is a diff, so a window already where it belongs emits nothing.
    private func onScreen(_ s: State) -> Set<WindowId> {
        Set(s.layout.visibleWindowIds(scrollOffset: s.viewport.offset.current,
                                      metrics: s.metrics()!))
    }

    @Test func switchingParksTheOutgoingStripAndTilesTheIncomingOne() {
        var s = world(2, config: Self.twoUp)
        #expect(onScreen(s) == [WindowId(1), WindowId(2)])

        let (afterSwitch, fx) = run(s, [focusWorkspace(other)])
        s = afterSwitch

        #expect(s.monitors.shown == other)
        #expect(s.workspaces[.first].allWindowIds == [WindowId(1), WindowId(2)])
        #expect(s.workspaces[other].isEmpty)
        #expect(onScreen(s).isEmpty)                          // the whole desktop is parked
        #expect(parked(in: fx) == [WindowId(1), WindowId(2)])
        #expect(tiled(in: fx).isEmpty)

        // …and back: the two windows tile again, nothing is parked.
        let (back, backFx) = run(s, [focusWorkspace(home)])
        #expect(back.monitors.shown == .first)
        #expect(onScreen(back) == [WindowId(1), WindowId(2)])
        #expect(tiled(in: backFx) == [WindowId(1), WindowId(2)])
        #expect(parked(in: backFx).isEmpty)
    }

    /// A clamped relative ref resolves to where you are, so it's silent too.
    @Test func switchingToTheFocusedWorkspaceIsSilent() {
        let s = world(2)
        for ref: WorkspaceRef in [.name(.first), .previous, .previousOccupied, .nextOccupied] {
            let (after, fx) = run(s, [.command(.focusWorkspace(ref))])
            #expect(fx.isEmpty, "\(ref) emitted \(fx)")
            #expect(after == s, "\(ref) changed the state")
        }
    }

    @Test func scrollPositionSurvivesARoundTrip() {
        // Four full-width columns: focus the last, which scrolls the strip to 3000.
        var s = world(4)
        s = EngineFix.settle(s, [])
        let (scrolled, fx) = run(s, [.command(.focus(.right))])
        s = EngineFix.settle(scrolled, fx)
        let offset = s.viewport.offset.current
        #expect(offset > 0, "the fixture did not actually scroll")

        s = run(s, [focusWorkspace(other)]).0
        #expect(s.viewport.offset.current == 0)          // a fresh workspace starts at its origin
        #expect(s.workspaces[scrollOffsetOf: .first] == offset)

        s = run(s, [focusWorkspace(home)]).0
        #expect(EngineFix.approxScalar(s.viewport.offset.current, offset))
        // A snap, not a spring: nothing is left travelling.
        #expect(s.viewport.offset.target == s.viewport.offset.current)
        #expect(!s.motion.isTransitioning)
    }

    @Test func focusReturnsToTheWindowTheWorkspaceWasLeftOn() {
        var s = world(3)
        s = run(s, [.command(.focus(.left))]).0            // focus the middle column
        let left = s.world.focusedWindow
        #expect(left == WindowId(2))

        s = run(s, [focusWorkspace(other)]).0
        #expect(s.workspaces[lastFocusOf: .first] == WindowId(2))

        let (back, fx) = run(s, [focusWorkspace(home)])
        #expect(back.world.focusedWindow == WindowId(2))
        #expect(focused(in: fx) == [WindowId(2)])
    }

    /// Left on the window behind, `close-window` would close one the user can't see.
    @Test func anEmptyWorkspaceFocusesNothingAndTheNextFocusRecovers() {
        var s = world(2)
        let (switched, fx) = run(s, [focusWorkspace(other)])
        s = switched
        #expect(focused(in: fx).isEmpty)
        #expect(s.world.focusedWindow == nil)
        // The destructive verb is the one that makes this more than bookkeeping.
        #expect(run(s, [.command(.closeWindow)]).1.isEmpty, "close-window reached across the switch")

        // Back home the long way: `focus right` re-enters *this* (empty) strip and finds nothing…
        #expect(run(s, [.command(.focus(.right))]).1.isEmpty)
        // …and once there is a window here, it re-enters at the near end.
        let (populated, createFx) = Engine.reduce(s, .windowCreated(EngineFix.snapshot(9)))
        s = EngineFix.settle(populated, createFx)
        #expect(s.world.focusedWindow == WindowId(9))
        #expect(s.workspaces[other].allWindowIds == [WindowId(9)])
        #expect(s.workspaces[.first].allWindowIds == [WindowId(1), WindowId(2)])
    }

    @Test func aNeverVisitedWorkspaceFocusesItsFirstWindow() {
        var s = world(2)
        s = run(s, [moveToWorkspace(name("4"))]).0
        #expect(s.workspaces[name("4")].allWindowIds == [WindowId(2)])

        let (switched, fx) = run(s, [focusWorkspace(name("4"))])
        #expect(switched.world.focusedWindow == WindowId(2))
        #expect(focused(in: fx) == [WindowId(2)])
        #expect(switched.viewport.offset.current == 0)
    }

    @Test func aRememberedFocusThatClosedIsForgottenNotFollowed() {
        var s = world(2)
        s = run(s, [focusWorkspace(other)]).0
        #expect(s.workspaces[lastFocusOf: .first] == WindowId(2))

        s = run(s, [.windowDestroyed(WindowId(2))]).0
        #expect(s.workspaces[lastFocusOf: .first] == nil)

        let (back, fx) = run(s, [focusWorkspace(home)])
        #expect(back.world.focusedWindow == WindowId(1))
        #expect(focused(in: fx) == [WindowId(1)])
    }

    @Test func aMoveTakesTheWindowAndLeavesItsStackmates() {
        var s = world(2)
        // Merge both windows into one column, then send the focused one away.
        s = run(s, [.command(.consumeOrExpel(.left))]).0
        #expect(s.layout.columns.count == 1)
        #expect(s.layout.columns[0].windowIds.count == 2)

        let moved = s.world.focusedWindow!
        let (after, _) = run(s, [.command(.moveToWorkspace(.name(name("3"))))])
        #expect(after.workspaces[.first].allWindowIds.count == 1)
        #expect(after.workspaces[.first].columns.count == 1)          // the column outlived the move
        #expect(after.workspaces[name("3")].allWindowIds == [moved])
        #expect(after.workspaces.workspace(of: moved) == name("3"))
    }

    @Test func focusStaysBehindOnTheNeighbour() {
        var s = world(3)
        s = run(s, [.command(.focus(.left))]).0                        // middle column focused
        #expect(s.world.focusedWindow == WindowId(2))

        let (after, fx) = run(s, [.command(.moveToWorkspace(.next))])
        #expect(after.monitors.shown == .first)                    // did *not* follow
        #expect(after.world.focusedWindow == WindowId(3))              // the column that slid into place
        #expect(focused(in: fx) == [WindowId(3)])
        #expect(after.workspaces[other].allWindowIds == [WindowId(2)])
    }

    @Test func emptyingTheStripLeavesFocusOffItRatherThanTrapping() {
        let s = world(1)
        let (after, fx) = run(s, [.command(.moveToWorkspace(.name(name("z"))))])
        #expect(after.workspaces[.first].isEmpty)
        #expect(after.world.focusedWindow == nil)
        #expect(focused(in: fx).isEmpty)
        #expect(parked(in: fx) == [WindowId(1)])                       // parked on "z", not tiled here
    }

    @Test func theFollowVerbSwitchesAndKeepsFocusOnTheMovedWindow() {
        let s = world(2, config: Self.twoUp)
        let moved = s.world.focusedWindow!
        let (after, fx) = run(s, [.command(.moveToWorkspaceAndFocus(.name(name("a"))))])

        #expect(after.monitors.shown == name("a"))
        #expect(after.world.focusedWindow == moved)
        #expect(focused(in: fx) == [moved])
        #expect(onScreen(after) == [moved])                            // on screen where we followed it
        #expect(tiled(in: fx) == [moved])
        #expect(parked(in: fx) == [WindowId(1)])                       // what we left behind
        #expect(after.workspaces[.first].allWindowIds == [WindowId(1)])
    }

    @Test func successiveMovesLandBesideTheOneBeforeThem() {
        var s = world(3)
        // Send 3, then 2, then 1 — each becomes the anchor the next opens beside.
        for _ in 0..<3 {
            s = run(s, [.command(.moveToWorkspace(.name(name("7"))))]).0
        }
        #expect(s.workspaces[.first].isEmpty)
        #expect(s.workspaces[name("7")].allWindowIds == [WindowId(3), WindowId(2), WindowId(1)])
        #expect(s.workspaces[lastFocusOf: name("7")] == WindowId(1))
    }

    @Test func theWidthIntentTravelsWithTheWindow() {
        var s = world(2, config: Config(widthPresets: PresetCycle([.proportion(1.0 / 3.0), .proportion(0.5)])))
        s = EngineFix.settle(run(s, [.command(.cycleWidth)]).0, [])
        let column = s.layout.columns[s.layout.columnIndex(ofWindow: s.world.focusedWindow!)!]
        #expect(column.widthPreset == 1)

        s = run(s, [.command(.moveToWorkspace(.name(name("6"))))]).0
        #expect(s.workspaces[name("6")].columns.map(\.widthPreset) == [1])
    }

    @Test func movingToTheWorkspaceYouAreOnIsSilent() {
        let s = world(2)
        let (after, fx) = run(s, [.command(.moveToWorkspace(.name(.first)))])
        #expect(fx.isEmpty)
        #expect(after == s)
    }

    @Test func aCrossWorkspaceMoveMintsIntoTheOneIdSpace() {
        var s = world(3)
        s = run(s, [moveToWorkspace(other)]).0
        s = run(s, [moveToWorkspace(other)]).0
        let all = s.workspaces.materialized.flatMap { s.workspaces[$0].columns.map(\.id) }
        #expect(all.count == 3)
        #expect(Set(all).count == all.count)
    }

    // The cross-workspace focus a real desktop produces

    @Test func externalFocusOnAnotherWorkspaceSwitchesToIt() {
        var s = world(2)
        s = run(s, [moveToWorkspace(other)]).0
        let away = WindowId(2)
        #expect(s.workspaces.workspace(of: away) == other)
        #expect(s.monitors.shown == .first)

        let (after, fx) = run(s, [.focusChanged(away, origin: .system)])
        #expect(after.monitors.shown == other)
        #expect(after.world.focusedWindow == away)
        #expect(tiled(in: fx) == [away])
        #expect(parked(in: fx) == [WindowId(1)])
        // No `.focus`: the shell already moved focus, so asking again is a redundant AX set — and an
        // echo we would have to absorb.
        #expect(focused(in: fx).isEmpty)
    }

    /// A switch that re-triggers a switch is a loop, not a wrong pixel.
    @Test func theFocusEchoOfASwitchIsAbsorbed() {
        var s = world(2)
        s = run(s, [moveToWorkspace(other)]).0

        let (switched, fx) = run(s, [focusWorkspace(other)])
        s = switched
        let announced = focused(in: fx)
        #expect(announced == [WindowId(2)])

        // Feed our own effect back as the shell's AX observer would. Emitting nothing is the proof: a
        // stream with no `.focus`, `.setFrame` or `.park` cannot echo again, so the sequence terminates.
        let (echoed, echoFx) = run(s, [.focusChanged(WindowId(2), origin: .ours)])
        #expect(echoFx.isEmpty, "the echo re-emitted \(echoFx)")
        #expect(echoed.workspaces == s.workspaces)
        #expect(echoed.world == s.world)
        #expect(echoed.viewport.offset.current == s.viewport.offset.current)
    }

    /// `World.focusedWindow` is recorded inside the switch, since setting it first would make the outgoing
    /// record read `nil`.
    @Test func anExternalSwitchStillRemembersTheWorkspaceItLeft() {
        var s = world(3)
        s = run(s, [.command(.focus(.left))]).0                 // focus window 2 at home
        s = run(s, [.command(.moveToWorkspaceAndFocus(.name(name("5"))))]).0
        #expect(s.monitors.shown == name("5"))

        // Cmd-Tab back to a window that lives at home — window 1, not the one we left focused.
        s = run(s, [.focusChanged(WindowId(1), origin: .system)]).0
        #expect(s.monitors.shown == .first)
        // "5" remembers the window we were on when we were pulled away.
        #expect(s.workspaces[lastFocusOf: name("5")] == WindowId(2))
    }

    /// Placements rather than a cover only because the suite snaps.
    @Test func externalFocusOnThisWorkspaceStillJustReveals() {
        let s = world(3)
        let (after, fx) = run(s, [.focusChanged(WindowId(1), origin: .system)])
        #expect(after.monitors.shown == .first)
        #expect(after.world.focusedWindow == WindowId(1))
        #expect(focused(in: fx).isEmpty)
        #expect(tiled(in: fx).contains(WindowId(1)))
    }

    // Placement across the whole set

    /// Distinct within the identity join's ±2 pt.
    @Test func everyParkedWindowAcrossEveryWorkspaceGetsItsOwnSlot() {
        var s = world(6)
        // Scatter: two windows onto one other address, two onto a second, leaving two at home.
        for target in [other, other, name("3"), name("3")] {
            s = run(s, [moveToWorkspace(target)]).0
        }
        #expect(s.workspaces.materialized.count == 3)

        let metrics = s.metrics()!
        let frames = s.workspaces.targetFrames(s.placements())
        #expect(frames.count == 6)
        let visible = Set(s.layout.visibleWindowIds(scrollOffset: s.viewport.offset.current,
                                                    metrics: metrics))
        let parkedFrames = s.workspaces.allWindowIds.filter { !visible.contains($0) }
            .compactMap { frames[$0] }
        #expect(parkedFrames.count >= 4)
        for i in parkedFrames.indices {
            for j in (i + 1)..<parkedFrames.count {
                let (x, y) = (parkedFrames[i], parkedFrames[j])
                let ambiguous = abs(x.minX - y.minX) <= 2 && abs(x.minY - y.minY) <= 2
                    && abs(x.width - y.width) <= 2 && abs(x.height - y.height) <= 2
                #expect(!ambiguous, "park slots \(i) and \(j) are indistinguishable at rebind")
            }
        }
    }

    /// Otherwise every idle event would re-issue the whole set of AX writes.
    @Test func aRoundTripLeavesNothingToRePlace() {
        var s = world(3)
        s = run(s, [focusWorkspace(other)]).0
        s = run(s, [focusWorkspace(home)]).0
        #expect(run(s, [.dragEnded]).1.isEmpty)
    }

    @Test func externalCrossWorkspaceFocusAnimatesLikeTheWorkspaceVerbDoes() {
        let s = WorkspaceMotionTests.settled(
            WorkspaceMotionTests.smoothWorld(2, config: WorkspaceMotionTests.twoUp),
            .moveToWorkspace(.name(other)))
        let away = WindowId(2)
        #expect(s.workspaces.workspace(of: away) == other)
        #expect(!s.motion.isTransitioning)

        let (after, fx) = Engine.reduce(s, .focusChanged(away, origin: .system))
        #expect(after.monitors.shown == other)
        #expect(after.motion.isTransitioning, "an external focus cut across the switch")
        #expect(EngineFix.hasEffect(fx) { if case .capture = $0 { return true }; return false })

        // The command form of the identical move, from the identical state.
        let (byVerb, verbFx) = Engine.reduce(s, .command(.focusWorkspace(.name(other))))
        #expect(byVerb.motion.isTransitioning)
        #expect(EngineFix.capturedIds(in: verbFx) == EngineFix.capturedIds(in: fx),
                "the same span, so the same cover")

        // And it still lands where the snap landed — the motion is the only thing that changed.
        let rested = EngineFix.settle(after, fx)
        #expect(rested.world.placedOnScreen == [away])
        #expect(rested.monitors.shown == other)
    }
}

@Suite struct WorkspaceMotionTests {

    static let screen = EngineFix.displayFrame.height

    /// A two-window workspace is entirely on screen, so a switch scopes both strips and nothing is
    /// incidentally parked.
    static let twoUp = EngineFix.halfWidth

    /// So each workspace can rest at a different scroll offset.
    static let oneColumn = Config(widthPresets: PresetCycle([.proportion(1.0)]))

    static func smoothWorld(_ count: UInt64, config: Config = twoUp) -> State {
        EngineFix.world(count, config: config)
    }

    private func name(_ c: Character) -> WorkspaceName { WorkspaceName(c)! }
    private let home = WorkspaceName.first
    private let other = WorkspaceName("2")!

    /// Stops once the cover is on screen: the raise and the teleports are two batches.
    private func raiseCover(_ s: State, _ command: Command) -> (State, [Effect]) {
        var (next, fx) = Engine.reduce(s, .command(command))
        #expect(next.motion.isTransitioning, "\(command) opened no transition")
        var raiseFx: [Effect] = []
        for id in EngineFix.capturedIds(in: fx) {
            let (after, out) = Engine.reduce(next, .captureReady(id))
            next = after
            raiseFx += out
        }
        let (onScreen, teleports) = Engine.reduce(next, .coverOnScreen(MonitorId(1)))
        next = onScreen
        raiseFx += teleports
        fx += raiseFx
        #expect(next.motion.isCovered(on: next.monitors.focused), "\(command) never raised a cover")
        return (next, fx)
    }

    private func seed(_ s: State, _ id: WindowId) -> Rect? { s.motion.windowAnimator(id)?.current }

    static func settled(_ s: State, _ command: Command) -> State {
        let (next, fx) = Engine.reduce(s, .command(command))
        return EngineFix.settle(next, fx)
    }

    private func twoPopulatedWorkspaces(_ config: Config = twoUp) -> State {
        var s = EngineFix.world(4, config: config)
        // Send the two right-hand windows to `other`, then visit it once so it is materialized with a
        // memory of its own, and come back.
        for _ in 0..<2 { s = Self.settled(s, .moveToWorkspace(.name(other))) }
        s = Self.settled(s, .focusWorkspace(.name(other)))
        s = Self.settled(s, .focusWorkspace(.name(home)))
        #expect(s.monitors.shown == home)
        #expect(s.workspaces[home].allWindowIds.count == 2)
        #expect(s.workspaces[other].allWindowIds.count == 2)
        #expect(!s.motion.isTransitioning)
        return s
    }

    // The vertical offset

    @Test func theVerticalOffsetIsASignAndNeverAMultiple() {
        let s = Self.smoothWorld(1)
        let metrics = s.metrics()!
        let shown = name("5")
        #expect(s.workspaces.verticalOffset(of: shown, from: shown, metrics: metrics) == 0)
        for after in ["6", "9", "0", "a", "z"] {
            #expect(s.workspaces.verticalOffset(of: name(Character(after)), from: shown, metrics: metrics)
                    == Self.screen, "\(after)")
        }
        for before in ["4", "1"] {
            #expect(s.workspaces.verticalOffset(of: name(Character(before)), from: shown, metrics: metrics)
                    == -Self.screen, "\(before)")
        }
    }

    /// Measured against `contentArea`, a neighbour's edge would come to rest inside the outer-gap margin,
    /// which the cover paints.
    @Test func theTravelIsThePhysicalHeightNotTheContentArea() {
        let s = Self.smoothWorld(1, config: Config(widthPresets: PresetCycle([.proportion(0.5)]),
                                              outerGaps: EdgeInsets(uniform: 20)))
        let metrics = s.metrics()!
        #expect(metrics.contentArea.height < metrics.workingArea.height)
        #expect(s.workspaces.verticalOffset(of: home, from: other, metrics: metrics)
                == -metrics.workingArea.height)

        // …and a window on the strip above really does clear the screen rather than stopping in the gap.
        let frames = s.workspaces.naturalFrames(shown: other, among: s.monitors.owned,
                                                scrollOffset: 0, metrics: metrics)
        #expect(frames[WindowId(1)]!.maxY <= metrics.workingArea.minY)
    }

    // The switch, in flight

    /// One displacement for both is what makes them travel rigidly one screen apart rather than as two
    /// slides kept in step.
    @Test func bothStripsAreSeededWithOneIdenticalScreenOfDisplacement() {
        let s = twoPopulatedWorkspaces()
        let (after, _) = raiseCover(s, .focusWorkspace(.name(other)))

        #expect(after.monitors.shown == other)
        // Two windows leaving, two arriving — and nothing else in the world to be in scope.
        #expect(Set(after.transition!.windows) == Set(after.workspaces.allWindowIds))

        // `other` sorts after `home`, so the incoming strip comes up from below and both strips rise.
        for id in after.workspaces.allWindowIds {
            let d = seed(after, id)
            #expect(d != nil, "\(id) was not displaced")
            #expect(EngineFix.approx(d!, Rect(x: 0, y: Self.screen, width: 0, height: 0)),
                    "\(id) seeded \(d!)")
        }
    }

    @Test func theDirectionFollowsTheLexicographicMove() {
        let s = Self.settled(twoPopulatedWorkspaces(), .focusWorkspace(.name(other)))
        #expect(s.monitors.shown == other)

        let (after, _) = raiseCover(s, .focusWorkspace(.name(home)))
        for id in after.workspaces.allWindowIds {
            #expect(EngineFix.approx(seed(after, id)!,
                                     Rect(x: 0, y: -Self.screen, width: 0, height: 0)), "\(id)")
        }
    }

    /// The ordering the switch is written around: the outgoing offset is stored and the incoming one
    /// restored between the two `naturalFrames` reads, so the horizontal axis cancels.
    @Test func theSeedIsPurelyVerticalAcrossTwoDifferentScrollOffsets() {
        // Scroll `home` to its right-hand column; `other` is left resting at 0.
        let s = Self.settled(twoPopulatedWorkspaces(Self.oneColumn), .focus(.right))
        let homeOffset = s.viewport.offset.current
        #expect(homeOffset > 0, "the fixture did not scroll")

        let (after, _) = raiseCover(s, .focusWorkspace(.name(other)))
        #expect(after.workspaces[scrollOffsetOf: home] == homeOffset)
        for id in after.workspaces.allWindowIds {
            guard let d = seed(after, id) else { continue }
            #expect(EngineFix.approxScalar(d.minX, 0), "\(id) was displaced sideways by \(d.minX)")
            #expect(EngineFix.approxScalar(abs(d.minY), Self.screen), "\(id) moved \(d.minY)")
        }
    }

    /// Drawn at its own stored offset, so a scroll on the arriving workspace can't drag it along.
    @Test func theOutgoingStripDoesNotSlideSidewaysAsItLeaves() {
        let s = twoPopulatedWorkspaces(Self.oneColumn)
        var (after, _) = raiseCover(s, .focusWorkspace(.name(other)))
        // Only the windows that were *on screen* when we left are in scope — with one column to a
        // viewport that is one of the two, and the off-viewport one never had a layer to slide.
        let leaving = after.workspaces[home].allWindowIds.filter { after.motion.layerIds(for: $0).first != nil }
        #expect(!leaving.isEmpty, "nothing from the outgoing strip made it into the cover")

        var seen: [WindowId: Set<Double>] = [:]
        for _ in 0..<40 {
            guard after.motion.isCovered(on: after.monitors.focused) else { break }
            let (next, fx) = Engine.reduce(after, .tick(dt: 1.0 / 120))
            after = next
            for id in leaving {
                guard let layer = after.motion.layerIds(for: id).first,
                      let frame = EngineFix.layerFrame(of: layer, in: fx) else { continue }
                seen[id, default: []].insert((frame.minX * 100).rounded() / 100)
            }
        }
        for id in leaving {
            #expect(seen[id]?.count == 1,
                    "\(id) took \(seen[id] ?? []) horizontal positions on its way out")
        }
    }

    @Test func aSwitchMidScrollRidesTheOpenCover() {
        // `.left`, because the fixture comes back to `home` focused on its *rightmost* column, where
        // `.right` is the strip's no-wrap edge and opens nothing.
        let s = twoPopulatedWorkspaces(Self.oneColumn)
        var (scrolling, fx) = Engine.reduce(s, .command(.focus(.left)))
        for id in EngineFix.capturedIds(in: fx) {
            (scrolling, _) = Engine.reduce(scrolling, .captureReady(id))
        }
        (scrolling, _) = Engine.reduce(scrolling, .coverOnScreen(MonitorId(1)))
        #expect(scrolling.motion.isCovered(on: scrolling.monitors.focused), "the fixture never raised a cover to interrupt")
        let before = Set(scrolling.transition!.windows)

        let (after, switchFx) = Engine.reduce(scrolling, .command(.focusWorkspace(.name(other))))
        #expect(!EngineFix.hasEffect(switchFx) { if case .endTransition(MonitorId(1)) = $0 { return true }; return false })
        #expect(after.motion.isCovered(on: after.monitors.focused), "the switch tore the cover down")
        #expect(before.isSubset(of: Set(after.transition!.windows)))
        #expect(after.monitors.shown == other)

        // …and it settles onto the truth with nothing left in flight.
        let (done, _) = EngineFix.drive(after)
        #expect(!done.motion.isTransitioning)
        #expect(done.motion.windowAnimators.isEmpty)
        #expect(Engine.reduce(done, .dragEnded).1.isEmpty,
                "the settled desktop still wanted re-placing")
    }

    /// `1` is one screen above `2` and `3` alike, so the first press's outgoing strip just finishes its
    /// slide, which keeps a spammed switch a two-strip motion rather than a ribbon.
    @Test func aSecondSwitchMidFlightIsOneSessionAndOneNudge() {
        let s = twoPopulatedWorkspaces()
        var (after, _) = raiseCover(s, .focusWorkspace(.next))
        for _ in 0..<4 { (after, _) = Engine.reduce(after, .tick(dt: 1.0 / 120)) }

        let arriving = after.workspaces[other].allWindowIds.first!
        let alreadyLeft = after.workspaces[home].allWindowIds.first!
        let midFlight = after.motion.windowAnimator(arriving)!.current
        let settling = after.motion.windowAnimator(alreadyLeft)!.current
        #expect(midFlight.minY < Self.screen && midFlight.minY > 0, "the fixture never got mid-flight")

        let (again, _) = Engine.reduce(after, .command(.focusWorkspace(.next)))
        #expect(again.monitors.shown == name("3"))
        #expect(again.motion.isCovered(on: again.monitors.focused), "the second press opened a second session")
        // `2` is the outgoing strip now: the nudge *adds* the new screen to what was still in flight,
        // so the layer never jumps — one continuous motion through two addresses.
        #expect(EngineFix.approxScalar(again.motion.windowAnimator(arriving)!.current.minY,
                                       midFlight.minY + Self.screen))
        // …while `1`, already one screen up and still one screen up, is left alone to finish.
        #expect(EngineFix.approxScalar(again.motion.windowAnimator(alreadyLeft)!.current.minY,
                                       settling.minY))
    }

    @Test func switchingToAnEmptyWorkspaceStillSlidesTheOutgoingStripAway() {
        let s = Self.smoothWorld(2)
        let (after, _) = raiseCover(s, .focusWorkspace(.name(name("9"))))
        #expect(after.workspaces[name("9")].isEmpty)
        #expect(after.transition!.windows.count == 2)
        for id in [WindowId(1), WindowId(2)] {
            #expect(EngineFix.approx(seed(after, id)!,
                                     Rect(x: 0, y: Self.screen, width: 0, height: 0)))
        }
        #expect(after.layout.columnIndex(ofWindow: after.world.focusedWindow ?? WindowId(0)) == nil)
    }

    // The two move verbs

    @Test func movingWithoutFollowingFliesTheWindowTowardItsNewWorkspace() {
        let s = Self.smoothWorld(2)
        let moved = s.world.focusedWindow!
        let (after, fx) = raiseCover(s, .moveToWorkspace(.name(other)))

        #expect(after.monitors.shown == home)
        #expect(after.workspaces[other].allWindowIds == [moved])
        // One screen *down*, because `other` sorts after the workspace we are still on — and the seed
        // carries the horizontal move too, because it flies to where it will genuinely be: the
        // destination's first column rather than the second column it is leaving.
        let flight = seed(after, moved)!
        #expect(EngineFix.approxScalar(flight.minY, -Self.screen))
        #expect(flight.minX > 0, "the moved window did not travel to its new column")
        // The survivor closes ranks — horizontally, on the strip it is still on.
        let stayed = WindowId(1)
        #expect(EngineFix.approxScalar(seed(after, stayed)?.minY ?? 0, 0))
        #expect(after.motion.elevatedLayer(on: after.monitors.focused) == after.motion.layerIds(for: moved).first)
        #expect(EngineFix.hasEffect(fx) { if case .elevateLayer = $0 { return true }; return false })
    }

    /// The moved window is on the focused workspace both before and after, so its seed is purely
    /// horizontal.
    @Test func theFollowVerbCarriesTheMovedWindowHorizontally() {
        let s = twoPopulatedWorkspaces()
        let moved = s.world.focusedWindow!
        let (after, _) = raiseCover(s, .moveToWorkspaceAndFocus(.name(other)))

        #expect(after.monitors.shown == other)
        #expect(after.world.focusedWindow == moved)
        #expect(EngineFix.approxScalar(seed(after, moved)?.minY ?? 0, 0),
                "the followed window travelled vertically")
        for id in after.workspaces.allWindowIds where id != moved {
            #expect(EngineFix.approxScalar(abs(seed(after, id)?.minY ?? 0), Self.screen), "\(id)")
        }
    }

    /// The arriving windows are filmed at their park slivers, so a raise that didn't place every layer
    /// would show the arriving strip stacked in the corner on its first frame.
    @Test func theRaiseBlitsEveryLayerBeforeAnyRealWindowMoves() {
        let s = twoPopulatedWorkspaces()
        var (next, fx) = Engine.reduce(s, .command(.focusWorkspace(.name(other))))
        var raise: [Effect] = []
        for id in EngineFix.capturedIds(in: fx) {
            let (after, out) = Engine.reduce(next, .captureReady(id))
            next = after
            if !out.isEmpty { raise = out }
        }
        #expect(next.motion.phase(of: next.monitors.focused) == .raising)

        // Every binding is placed…
        let bindings = next.transition!.bindings
        for binding in bindings {
            #expect(EngineFix.layerFrame(of: binding.layer, in: raise) != nil,
                    "\(binding.window) was raised without being placed")
        }
        // …and the batch is presentation-only, so nothing has been asked to move by the time it lands.
        #expect(!raise.contains { switch $0 { case .setFrame, .park: true; default: false } },
                "the raise moved a real window before the cover could reach the glass")

        // The teleports arrive with the report that it did.
        let teleports: [Effect]
        (next, teleports) = Engine.reduce(next, .coverOnScreen(MonitorId(1)))
        #expect(next.motion.isCovered(on: next.monitors.focused))
        #expect(teleports.contains { switch $0 { case .setFrame, .park: true; default: false } })

        // And the placement is the *old* geometry exactly, so the raise cannot pop: the arriving strip
        // sits one screen below, where the eye has not seen it yet.
        let metrics = next.metrics()!
        for binding in bindings where next.workspaces[other].columnIndex(ofWindow: binding.window) != nil {
            let placed = EngineFix.layerFrame(of: binding.layer, in: raise)!
            #expect(EngineFix.approxScalar(placed.minY, metrics.contentArea.minY + Self.screen),
                    "\(binding.window) was blitted to \(placed)")
        }
    }

    // The residual, characterized rather than hidden

    /// The widest hole the cover shows across `presses` of `focus-workspace next`. `gapFrames == nil`
    /// lets each press run to rest; a number presses again after that many frames, settled or not.
    private static func worstHoleWhileSwitching(presses: Int, gapFrames: Int?,
                                                captureLatency: Int) -> Double {
        var w = EngineFix.LatentWorld(EngineFix.world(8, config: twoUp),
                                      captureLatency: captureLatency)
        var worst = 0.0
        func run(to rest: Bool, frames: Int) {
            var step = 0
            while step < frames || (rest && w.state.motion.isTransitioning) {
                guard step < 5000 else { return }
                w.step()
                worst = max(worst, w.hole())
                step += 1
            }
        }
        // Two windows on each of "1"…"4", so every address the spam walks onto has something to draw.
        for target in ["4", "4", "3", "3", "2", "2"] {
            w.send(.command(.moveToWorkspace(.name(WorkspaceName(Character(target))!))))
            run(to: true, frames: 0)
        }
        worst = 0                                   // the fixture's own motion is not under test

        for _ in 0..<presses {
            w.send(.command(.focusWorkspace(.next)))
            worst = max(worst, w.hole())
            run(to: gapFrames == nil, frames: gapFrames ?? 0)
        }
        run(to: true, frames: 0)
        return worst
    }

    @Test(arguments: [4, 8, 30, 60] as [Int])
    func aSwitchAllowedToSettleNeverShowsAHole(captureLatency: Int) {
        #expect(Self.worstHoleWhileSwitching(presses: 4, gapFrames: nil,
                                             captureLatency: captureLatency) == 0)
    }

    @Test(arguments: [2, 4, 8, 16, 30] as [Int])
    func aSecondPressBeforeTheRaiseJoinsTheBatchForFree(captureLatency: Int) {
        #expect(Self.worstHoleWhileSwitching(presses: 8, gapFrames: captureLatency,
                                             captureLatency: captureLatency) == 0)
    }

    /// A press after the cover is up aims at a workspace nothing has captured, and with no runway the
    /// band of desktop it exposes is how far the spring travels during the capture round trip. Accepted
    /// rather than closed: the fix is filming the neighbouring workspaces on every switch.
    @Test(arguments: zip([2, 4, 8] as [Int], [70.0, 200.0, 460.0] as [Double]))
    func aSwitchInterruptedAfterTheRaiseExposesABandBoundedByTheSpring(
        captureLatency: Int, bound: Double
    ) {
        let worst = Self.worstHoleWhileSwitching(presses: 8, gapFrames: captureLatency * 3,
                                                 captureLatency: captureLatency)
        #expect(worst > 0, "the fixture stopped reproducing the residual it exists to bound")
        #expect(worst <= bound, "an interrupted switch exposed \(worst) pt of desktop")
    }
}
