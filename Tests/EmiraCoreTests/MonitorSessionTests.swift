import Foundation
import Testing
@testable import EmiraCore

@Suite struct MonitorSessionTests {

    static let left = MonitorId(1), right = MonitorId(2)
    static let leftFrame = Rect(x: 0, y: 0, width: 1000, height: 800)
    static let rightFrame = Rect(x: 1000, y: 0, width: 1200, height: 900)

    /// So every focus change across columns scrolls, which is what opens a session.
    static let fullWidth = Config(widthPresets: PresetCycle([.proportion(1.0)]))

    static func desktop(_ count: UInt64, config: Config = fullWidth) -> State {
        var s = State(config: config)
        (s, _) = Engine.reduce(s, .screensChanged([MonitorInfo(id: left, frame: leftFrame),
                                                   MonitorInfo(id: right, frame: rightFrame)]))
        for raw in 1...max(count, 1) where count > 0 {
            let (next, fx) = Engine.reduce(s, .windowCreated(EngineFix.snapshot(raw)))
            s = EngineFix.settle(next, fx)
        }
        return s
    }

    static func shownOnRight(_ s: State) -> WorkspaceName {
        s.monitors.shown(on: right) ?? .first
    }

    static func sendToRight(_ s: State) -> State {
        let (next, fx) = Engine.reduce(s, .command(.moveToWorkspace(.name(shownOnRight(s)))))
        return EngineFix.settle(next, fx)
    }

    // What a second display's strip is laid out against

    @Test func aWindowOnTheSecondDisplaysAddressTilesOnThatDisplay() {
        let s = Self.sendToRight(Self.desktop(2))
        let moved = try! #require(s.workspaces[Self.shownOnRight(s)].allWindowIds.first)

        let frame = try! #require(s.world.windows[moved]?.frame)
        #expect(Self.rightFrame.contains(Point(x: frame.midX, y: frame.midY)),
                "the window is laid out on the display that holds its workspace")
        #expect(s.world.isOnScreen(moved), "…and it tiles there rather than parking")
    }

    @Test func eachDisplayScrollsItsOwnViewport() {
        // Two windows on each strip, so either display's `focus left` genuinely scrolls.
        var s = Self.sendToRight(Self.desktop(4))
        s = Self.sendToRight(s)
        let before = s.motion.offset(of: Self.right).current

        let (after, fx) = Engine.reduce(s, .command(.focus(.left)))
        let settled = EngineFix.settle(after, fx)
        #expect(settled.motion.offset(of: Self.left).current != s.motion.offset(of: Self.left).current)
        #expect(settled.motion.offset(of: Self.right).current == before)
    }

    // One session per display

    @Test func aScrollOpensASessionOnItsOwnDisplayAlone() {
        let s = Self.sendToRight(Self.desktop(3))
        let (after, fx) = Engine.reduce(s, .command(.focus(.left)))

        #expect(after.motion.isTransitioning(on: Self.left))
        #expect(!after.motion.isTransitioning(on: Self.right))
        #expect(after.motion.transitioningMonitors == [Self.left])
        // Every capture is for the left display's cover: the right one owes no base.
        let covers = fx.compactMap { if case .capture(let m, _, _) = $0 { return m }; return nil }
        #expect(!covers.isEmpty)
        #expect(Set(covers) == [Self.left])
    }

    @Test func oneDisplaysCoverComesDownWhileTheOthersIsStillUp() {
        var s = Self.sendToRight(Self.desktop(4))
        s = Self.sendToRight(s)

        // A scroll on the left…
        var (state, fx) = Engine.reduce(s, .command(.focus(.left)))
        // …and one on the right.
        state.monitors.focus(Self.right)
        let (both, rightFx) = Engine.reduce(state, .command(.focus(.left)))
        state = both
        #expect(state.motion.transitioningMonitors == [Self.left, Self.right])

        // Drive the right display's cover all the way down, and nothing else.
        var effects = fx + rightFx
        func feed(_ event: Event) {
            let (next, out) = Engine.reduce(state, event)
            state = next
            effects += out
        }
        for w in state.motion.transition(of: Self.right)?.windows ?? [] { feed(.captureReady(w)) }
        feed(.coverOnScreen(Self.right))
        for w in state.motion.transition(of: Self.right)?.awaitingLanding ?? [] { feed(.axLanded(w)) }
        for _ in 0..<2000 where state.motion.isTransitioning(on: Self.right) { feed(.tick(dt: 1.0 / 120)) }

        #expect(!state.motion.isTransitioning(on: Self.right), "its own gates closed it")
        #expect(state.motion.isTransitioning(on: Self.left), "and the other cover is still up")
        #expect(EngineFix.dismisses(Self.right, in: effects))
        #expect(!EngineFix.dismisses(Self.left, in: effects))
    }

    @Test func aHoldTimeoutClosesOneCoverAndLeavesTheOther() {
        var s = Self.sendToRight(Self.desktop(4))
        s = Self.sendToRight(s)
        var (state, _) = Engine.reduce(s, .command(.focus(.left)))
        state.monitors.focus(Self.right)
        (state, _) = Engine.reduce(state, .command(.focus(.left)))

        let (after, fx) = Engine.reduce(state, .holdTimeout(Self.left))
        #expect(EngineFix.dismisses(Self.left, in: fx))
        #expect(!after.motion.isTransitioning(on: Self.left))
        #expect(after.motion.isTransitioning(on: Self.right))
    }

    // A window moves only once every display it's visible on is covered

    @Test func aWindowOnACapturingDisplayIsNotWritten() {
        let s = Self.sendToRight(Self.desktop(3))
        let onLeft = try! #require(s.layout.allWindowIds.first)

        // Open a session on the left and leave it capturing — no `captureReady` answered.
        var (state, _) = Engine.reduce(s, .command(.focus(.left)))
        #expect(state.motion.phase(of: Self.left) == .capturing)

        // Drift a left-display window well off its target, then ask for a re-place.
        (state, _) = Engine.reduce(state, .windowFrameChanged(onLeft, Rect(x: 77, y: 77,
                                                                           width: 200, height: 200)))
        let (_, fx) = Engine.reduce(state, .dragEnded)
        #expect(EngineFix.placement(of: onLeft, in: fx) == nil)
    }

    @Test func aWindowOnAnIdleDisplayIsWrittenWhileAnotherIsCapturing() {
        let s = Self.sendToRight(Self.desktop(3))
        let onRight = try! #require(s.workspaces[Self.shownOnRight(s)].allWindowIds.first)

        var (state, _) = Engine.reduce(s, .command(.focus(.left)))
        #expect(state.motion.phase(of: Self.left) == .capturing)

        (state, _) = Engine.reduce(state, .windowFrameChanged(onRight, Rect(x: 1077, y: 77,
                                                                            width: 200, height: 200)))
        let (_, fx) = Engine.reduce(state, .dragEnded)
        #expect(EngineFix.placement(of: onRight, in: fx) != nil)
    }

    @Test func aCoveredDisplayWritesItsWindowsAtTheScrollsEnd() {
        let s = Self.sendToRight(Self.desktop(3))
        var (state, _) = Engine.reduce(s, .command(.focus(.left)))
        for w in state.motion.transition(of: Self.left)?.windows ?? [] {
            (state, _) = Engine.reduce(state, .captureReady(w))
        }
        let (covered, fx) = Engine.reduce(state, .coverOnScreen(Self.left))

        #expect(covered.motion.isCovered(on: Self.left))
        #expect(fx.contains { if case .setFrame = $0 { return true }; return false },
                "the teleport behind the cover is the batch this report entitles")
        let focused = try! #require(covered.world.focusedWindow)
        let atEnd = covered.layout.naturalFrames(scrollOffset: covered.motion.offset(of: Self.left).target,
                                                 metrics: covered.metrics()!)[focused]
        #expect(EngineFix.approx(try! #require(covered.world.windows[focused]?.frame),
                                 try! #require(atEnd)))
    }

    // The two untagged reports

    @Test func oneStillSettlesEverySessionWaitingOnIt() {
        var m = Motion()
        m.openTransition(scope: [WindowId(1)], on: Self.left)
        m.openTransition(scope: [WindowId(1), WindowId(2)], on: Self.right)

        m.markCaptured(WindowId(1))
        #expect(m.isReadyToRaise(on: Self.left))          // the left cover's whole scope is in
        #expect(!m.isReadyToRaise(on: Self.right))        // …and w2 is still owed on the right
        m.markCaptured(WindowId(2))
        #expect(m.isReadyToRaise(on: Self.right))
    }

    @Test func oneLandingSettlesEverySessionWaitingOnIt() {
        var m = Motion()
        let contents = MonitorContents(windows: [WindowId(1)])
        for monitor in [Self.left, Self.right] {
            m.openTransition(scope: [WindowId(1)], on: monitor)
            m.markCaptured(WindowId(1))
            m.raiseCover(on: monitor, focused: nil)
            m.confirmCover(on: monitor)
        }
        #expect(!m.isReadyToClose(on: Self.left, holding: contents, hand: .idle))
        #expect(!m.isReadyToClose(on: Self.right, holding: contents, hand: .idle))

        m.markLanded(WindowId(1))
        #expect(m.isReadyToClose(on: Self.left, holding: contents, hand: .idle))
        #expect(m.isReadyToClose(on: Self.right, holding: contents, hand: .idle))
    }

    // A window handed across the desktop
    //
    // Neither display's geometry sees the travel alone: the window is missing from the after side of
    // the one it left and the before side of the one it reached.

    /// The destination has nothing else to animate, so only counting the crossing gives it a cover.
    @Test func aWindowSentToAnotherDisplayCoversBothScreens() {
        let s = Self.desktop(3)
        let (after, _) = Engine.reduce(s, .command(.moveToWorkspace(.name(Self.shownOnRight(s)))))

        #expect(after.motion.transitioningMonitors == [Self.left, Self.right])
    }

    /// Seeding the crossing on both displays would accumulate, opening the layer a whole journey past
    /// the window.
    @Test func bothCoversDrawTheTravellingWindowOnOneJourney() {
        let s = Self.desktop(3)
        let moved = try! #require(s.world.focusedWindow)
        let before = try! #require(s.world.windows[moved]?.frame)

        var (state, _) = Engine.reduce(s, .command(.moveToWorkspace(.name(Self.shownOnRight(s)))))
        for monitor in state.motion.transitioningMonitors {
            for w in state.motion.transition(of: monitor)?.windows ?? [] {
                (state, _) = Engine.reduce(state, .captureReady(w))
            }
        }
        for monitor in state.motion.transitioningMonitors {
            (state, _) = Engine.reduce(state, .coverOnScreen(monitor))
        }

        // A short step, so the spring has barely left the start it was seeded at.
        let (_, fx) = Engine.reduce(state, .tick(dt: 1.0 / 1000))
        var drawn: [MonitorId: Rect] = [:]
        for monitor in state.motion.transitioningMonitors {
            let layer = try! #require(state.motion.transition(of: monitor)?.layerId(for: moved),
                                      "every cover that scopes it owes it a layer")
            for effect in fx {
                if case .setLayerFrame(let id, let rect) = effect, id == layer { drawn[monitor] = rect }
            }
        }

        let onLeft = try! #require(drawn[Self.left], "the display it left still draws it travelling off")
        let onRight = try! #require(drawn[Self.right], "and the one it reached draws it arriving")
        #expect(EngineFix.approx(onLeft, onRight), "one journey, not two")
        #expect(EngineFix.approx(onLeft, before, tol: 2),
                "…starting where the window actually was, so the crossing was seeded once")
    }

    @Test func theTravellingWindowComesToRestOnTheDisplayItReached() {
        let s = Self.desktop(3)
        let moved = try! #require(s.world.focusedWindow)
        let (after, fx) = Engine.reduce(s, .command(.moveToWorkspace(.name(Self.shownOnRight(s)))))
        let settled = EngineFix.settle(after, fx)

        let frame = try! #require(settled.world.windows[moved]?.frame)
        #expect(Self.rightFrame.contains(Point(x: frame.midX, y: frame.midY)))
        #expect(settled.motion.windowAnimator(moved) == nil, "and the displacement is retired with it")
    }

    // What a cover draws when the desktop moves under it (`Effect.hideLayer`)
    //
    // A session's bindings are fixed when it opens and a workspace's display isn't, so every pass places
    // or hides each binding.

    /// The left holding a second occupied address, so a hand-over leaves it something of its own to show.
    static func twoAddressesOnTheLeft(config: Config = fullWidth) -> State {
        var s = desktop(2, config: config)
        let here = s.monitors.shown
        let spare = WorkspaceName("3")!               // neither display is showing it
        s = run(s, .focusWorkspace(.name(spare)))
        let (next, fx) = Engine.reduce(s, .windowCreated(EngineFix.snapshot(3)))
        s = EngineFix.settle(next, fx)
        return run(s, .focusWorkspace(.name(here)))
    }

    static func run(_ s: State, _ command: Command) -> State {
        let (next, fx) = Engine.reduce(s, .command(command))
        return EngineFix.settle(next, fx)
    }

    static func addressed(_ effects: [Effect]) -> [LayerId: Bool] {
        var placed: [LayerId: Bool] = [:]
        for effect in effects {
            switch effect {
            case .setLayerFrame(let layer, _): placed[layer] = true
            case .hideLayer(let layer): placed[layer] = false
            default: continue
            }
        }
        return placed
    }

    /// In the edit's own batch: the left is left with nothing to animate, and ticks skip a settled
    /// display.
    @Test func aCoverHidesTheStandInsItCanNoLongerPlace() {
        var s = Self.desktop(3)
        (s, _) = Engine.reduce(s, .command(.focus(.left)))
        for w in s.motion.transition(of: Self.left)?.windows ?? [] {
            (s, _) = Engine.reduce(s, .captureReady(w))
        }
        (s, _) = Engine.reduce(s, .coverOnScreen(Self.left))
        let bindings = try! #require(s.motion.transition(of: Self.left)?.bindings)
        #expect(!bindings.isEmpty, "the left is covering the strip it is about to lose")

        let (after, fx) = Engine.reduce(s, .command(.moveWorkspaceToMonitor(.direction(.right))))
        let addressed = Self.addressed(fx)
        for binding in bindings {
            guard let placed = addressed[binding.layer] else {
                Issue.record("\(binding.window) is bound and the pass said nothing about it")
                continue
            }
            #expect(placed == false, "\(binding.window) left with the address, so its stand-in is hidden")
        }
        #expect(after.monitors.monitor(of: Self.shownOnRight(s)) == Self.right)
    }

    @Test func everyBindingOnARaisedCoverIsPlacedOrHidden() {
        var s = Self.twoAddressesOnTheLeft()
        // A cover already up on the left, so the hand-over meets a scope decided before it.
        (s, _) = Engine.reduce(s, .command(.focus(.left)))
        for w in s.motion.transition(of: Self.left)?.windows ?? [] {
            (s, _) = Engine.reduce(s, .captureReady(w))
        }
        (s, _) = Engine.reduce(s, .coverOnScreen(Self.left))

        var effects: [Effect] = []
        (s, effects) = Engine.reduce(s, .command(.moveWorkspaceToMonitor(.direction(.right))))
        for monitor in s.motion.transitioningMonitors {
            for w in s.motion.transition(of: monitor)?.windows ?? [] {
                let (next, fx) = Engine.reduce(s, .captureReady(w))   // the last one raises that cover
                s = next
                effects += fx
            }
        }
        let (_, tick) = Engine.reduce(s, .tick(dt: 1.0 / 120))
        let addressed = Self.addressed(effects + tick)

        var seen = 0
        for monitor in s.motion.transitioningMonitors {
            for binding in s.motion.transition(of: monitor)?.bindings ?? [] {
                #expect(addressed[binding.layer] != nil,
                        "\(binding.window) on \(monitor) is bound and unaddressed")
                seen += 1
            }
        }
        #expect(seen > 0, "both covers are up and bound")
    }

    /// Scoping the leaving windows would film them for a cover that can only hide them, and hold its
    /// landing wait on the other screen's writes.
    @Test func aCoverDoesNotScopeWhatItsDisplayCannotDraw() {
        var s = Self.twoAddressesOnTheLeft()
        let leaving = Set(s.workspaces[s.monitors.shown].allWindowIds)
        #expect(!leaving.isEmpty)

        (s, _) = Engine.reduce(s, .command(.moveWorkspaceToMonitor(.direction(.right))))
        let scoped = Set(try! #require(s.motion.transition(of: Self.left)?.windows))
        #expect(!scoped.isEmpty, "the left is covering the address it fell back to")
        #expect(scoped.isDisjoint(with: leaving),
                "…and not the one it handed away, which it has no geometry for")
    }

    /// The destination draws the arriving strip at its remembered scroll, so that has to be the live
    /// number before it's read, or the slide gains a horizontal term.
    @Test func anArrivingWorkspaceSlidesStraightIn() {
        var s = Self.desktop(3)
        s = Self.run(s, .focus(.right))                     // scroll away from the strip's origin
        let arriving = s.workspaces[s.monitors.shown].allWindowIds

        (s, _) = Engine.reduce(s, .command(.moveWorkspaceToMonitor(.direction(.right))))
        for id in arriving {
            let seed = s.motion.displacement(of: id)
            #expect(EngineFix.approxScalar(seed.minX, 0),
                    "\(id) is seeded across the desktop as well as down it")
            #expect(!EngineFix.approxScalar(seed.minY, 0), "…where the slide it owes is vertical")
        }
    }

    // What a display leaving takes with it

    /// A dismissal is the one call that's safe for a screen that's gone.
    @Test func aDepartingDisplayTakesItsSessionAndIsToldToDropItsCover() {
        let s = Self.sendToRight(Self.desktop(3))
        var (state, _) = Engine.reduce(s, .command(.focus(.left)))
        #expect(state.motion.isTransitioning(on: Self.left))

        let (after, fx) = Engine.reduce(state, .screensChanged([MonitorInfo(id: Self.right,
                                                                            frame: Self.rightFrame)]))
        state = after
        #expect(EngineFix.dismisses(Self.left, in: fx))
        #expect(!state.motion.isTransitioning(on: Self.left))
        #expect(state.monitors.focused == Self.right, "the acting monitor is always one that exists")
    }

    @Test func aReconfigurationTakesDownTheSurvivingDisplaysCoverToo() {
        let s = Self.sendToRight(Self.desktop(3))
        var (state, _) = Engine.reduce(s, .command(.focus(.left)))
        #expect(state.motion.isTransitioning(on: Self.left))

        // The same two displays, one of them resized — nobody left, and the cover still comes down.
        let (after, fx) = Engine.reduce(state, .screensChanged([
            MonitorInfo(id: Self.left, frame: Self.leftFrame),
            MonitorInfo(id: Self.right, frame: Rect(x: 1000, y: 0, width: 1600, height: 1000)),
        ]))
        state = after
        #expect(EngineFix.dismisses(Self.left, in: fx))
        #expect(!state.motion.isTransitioning)
    }

    /// `screensChanged` arrives redundantly, and closing a cover mid-raise would write windows with
    /// nothing on the glass to hide them.
    @Test func aRedundantReportLeavesALiveCoverAlone() {
        let s = Self.sendToRight(Self.desktop(3))
        var (state, _) = Engine.reduce(s, .command(.focus(.left)))
        let same: [MonitorInfo] = [MonitorInfo(id: Self.left, frame: Self.leftFrame),
                                   MonitorInfo(id: Self.right, frame: Self.rightFrame)]

        let (after, fx) = Engine.reduce(state, .screensChanged(same))
        state = after
        #expect(!EngineFix.dismisses(Self.left, in: fx))
        #expect(state.motion.isTransitioning(on: Self.left))
    }

    /// A legal resting offset, so a reconfiguration's own clamp can't be what a scroll-memory test
    /// measures.
    static func scrolledToTheEnd(_ s: inout State) -> Double {
        let metrics = s.metrics(of: right)!
        let offset = s.workspaces[shownOnRight(s)].clampScrollOffset(.greatestFiniteMagnitude,
                                                                     metrics: metrics)
        s.motion.snapViewport(to: offset, on: right)
        return offset
    }

    @Test func aWorkspaceKeepsItsScrollAcrossAnUnplug() {
        var s = Self.sendToRight(Self.desktop(4))
        s = Self.sendToRight(s)
        let address = Self.shownOnRight(s)
        let offset = Self.scrolledToTheEnd(&s)
        #expect(offset > 0, "the fixture has to have something to scroll to")

        (s, _) = Engine.reduce(s, .screensChanged([MonitorInfo(id: Self.left, frame: Self.leftFrame)]))
        (s, _) = Engine.reduce(s, .screensChanged([MonitorInfo(id: Self.left, frame: Self.leftFrame),
                                                   MonitorInfo(id: Self.right, frame: Self.rightFrame)]))

        #expect(s.monitors.shown(on: Self.right) == address, "D12 gives it its workspaces back…")
        #expect(EngineFix.approxScalar(s.motion.offset(of: Self.right).current, offset),
                "…and the address it shows remembers where it was scrolled to")
    }

    /// The address and the scroll are separate records, so another display's viewport could stand in
    /// for the focused one's.
    @Test func aLidCloseReturnsTheFocusedDisplaysScrollAndNotAnothers() {
        var s = Self.sendToRight(Self.desktop(4))
        s = Self.sendToRight(s)
        let address = Self.shownOnRight(s)
        // Through the verb rather than `Monitors.focus`: the bare mutator moves the acting monitor
        // without emira's focus, which no reducer path produces and `revealAcrossDisplays` is obliged
        // to repair. It re-seats the destination's viewport, so it lands before the offset is staged.
        let (moved, fx) = Engine.reduce(s, .command(.focusMonitor(.index(2))))
        s = EngineFix.settle(moved, fx)
        let offset = Self.scrolledToTheEnd(&s)
        s.motion.snapViewport(to: 0, on: Self.left)      // the other display, deliberately elsewhere
        #expect(s.monitors.focused == Self.right)
        #expect(offset > 0)

        (s, _) = Engine.reduce(s, .screensChanged([]))   // everything goes
        #expect(s.monitors.shown == address, "the desktop keeps what the user was looking at")

        (s, _) = Engine.reduce(s, .screensChanged([MonitorInfo(id: Self.right,
                                                               frame: Self.rightFrame)]))
        #expect(s.monitors.shown(on: Self.right) == address)
        #expect(EngineFix.approxScalar(s.motion.offset(of: Self.right).current, offset))
    }

    /// Re-seating every viewport on a redundant report would freeze a spring mid-travel.
    @Test func aRedundantReportLeavesAScrollInFlightAlone() {
        let s = Self.sendToRight(Self.desktop(3))
        var (state, _) = Engine.reduce(s, .command(.focus(.left)))
        let mid = state.motion.offset(of: Self.left)
        let same = [MonitorInfo(id: Self.left, frame: Self.leftFrame),
                    MonitorInfo(id: Self.right, frame: Self.rightFrame)]

        (state, _) = Engine.reduce(state, .screensChanged(same))
        #expect(state.motion.offset(of: Self.left).current == mid.current)
        #expect(state.motion.offset(of: Self.left).target == mid.target)
    }

    // The hand, with two covers on the desktop

    @Test func aDragLatchesTheActingDisplayWhileAnotherCoverIsUp() {
        var s = Self.sendToRight(Self.desktop(3, config: Config(
            widthPresets: PresetCycle([.proportion(1.0)]), trackpadScroll: .magnet)))
        // A scroll on `left`, left mid-flight, then the user moves to `right` — which does not take
        // that cover down, since the switch has geometry of its own to animate.
        (s, _) = Engine.reduce(s, .command(.focus(.left)))
        #expect(s.motion.isTransitioning(on: Self.left))
        (s, _) = Engine.reduce(s, .command(.focusMonitor(.next)))
        #expect(s.monitors.focused == Self.right)
        #expect(s.motion.isTransitioning(on: Self.left))

        // The fingers are not on a screen: the focused monitor is the only thing that can answer.
        let (began, _) = Engine.reduce(s, .trackpadScrollBegan)
        #expect(began.trackpadScroll == .dragging(Self.right))
        #expect(began.motion.isTransitioning(on: Self.right))
        #expect(began.motion.isTransitioning(on: Self.left))     // …and the other cover is untouched
    }

    @Test func aHandOnOneScreenDoesNotHoldTheOtherScreensCover() {
        let contents = MonitorContents(windows: [WindowId(1)])
        var m = Motion()
        for monitor in [Self.left, Self.right] {
            m.openTransition(scope: [WindowId(1)], on: monitor)
            m.markCaptured(WindowId(1))
            m.raiseCover(on: monitor, focused: nil)
            m.confirmCover(on: monitor)
        }
        m.markLanded(WindowId(1))

        #expect(!m.isReadyToClose(on: Self.left, holding: contents, hand: .dragging(Self.left)))
        #expect(m.isReadyToClose(on: Self.right, holding: contents, hand: .dragging(Self.left)))
    }

    @Test func theLastDisplayLeavingHandsItsScrollToTheOneThatComesBack() {
        var m = Motion()
        m.reconcile([Self.left])
        m.snapViewport(to: 420, on: Self.left)

        m.reconcile([])                                   // the lid closes
        #expect(m.offset(of: nil).current == 420)
        m.reconcile([Self.left])                          // …and opens again
        #expect(m.offset(of: Self.left).current == 420)
    }
}
