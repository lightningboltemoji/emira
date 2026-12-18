import Foundation
import Testing
@testable import EmiraCore

@Suite struct EngineWarpTests {

    /// Full-width columns, so every focus across columns genuinely scrolls and opens a session.
    static let following = Config(widthPresets: PresetCycle([.proportion(1.0)]),
                                  pointerFollowsFocus: .lazy)

    static let followingSnapped = Config(widthPresets: PresetCycle([.proportion(1.0)]),
                                         coverMode: .off, pointerFollowsFocus: .lazy)

    static func warps(_ effects: [Effect]) -> [Rect] {
        effects.compactMap { if case .warpPointer(let rect) = $0 { rect } else { nil } }
    }

    struct Trace {
        var warps: [Rect] = []
        var warpTick: Int?
        var closeTick: Int?
        /// Each stand-in's frame in the warp's own batch: what the user saw as the cursor moved.
        var standIns: [LayerId: Rect] = [:]
        /// The session is still open here, so only this state maps layers to windows.
        var atWarp = State()
        var settled = State()
    }

    /// `EngineFix.drive` with a clock in it: the tick each landmark fell on is the only way to state
    /// "before the end".
    static func trace(_ start: State, _ opening: [Effect]) -> Trace {
        var t = Trace()
        var s = start
        var queue = opening
        var ticks = 0

        func feed(_ event: Event) {
            let wasOpen = s.motion.isTransitioning
            let (next, fx) = Engine.reduce(s, event)
            s = next
            for case .warpPointer(let rect) in fx {
                t.warps.append(rect)
                guard t.warpTick == nil else { continue }
                t.warpTick = ticks
                t.atWarp = s
                for case .setLayerFrame(let layer, let rect) in fx { t.standIns[layer] = rect }
            }
            if wasOpen, !s.motion.isTransitioning, t.closeTick == nil { t.closeTick = ticks }
            queue += fx
        }

        for _ in 0..<4000 {
            var feedback: [Event] = []
            for effect in queue {
                switch effect {
                case .capture(_, let w, _): feedback.append(.captureReady(w))
                case .beginTransition(let m, _): feedback.append(.coverOnScreen(m))
                case .setFrame(let w, _), .park(let w, _): feedback.append(.axLanded(w))
                default: continue
                }
            }
            queue = []
            if feedback.isEmpty {
                guard s.motion.isTransitioning else { break }
                feedback = [.tick(dt: 1.0 / 120)]
                ticks += 1
            }
            for event in feedback { feed(event) }
        }
        t.settled = s
        return t
    }

    // With no session open the visit is paid at once

    @Test func aFocusWithNoTransitionWarpsImmediately() throws {
        let s = EngineFix.world(3, config: Self.followingSnapped)
        let (next, effects) = Engine.reduce(s, .command(.focus(.left)))

        let rects = Self.warps(effects)
        #expect(rects.count == 1)
        #expect(next.pointer.pendingWarp == nil)
        let focused = try #require(next.world.focusedWindow)
        #expect(rects.first == next.world.windows[focused]?.frame
            .intersection(next.metrics()!.workingArea))
    }

    @Test func theWarpComesAfterTheRestOfTheBatch() {
        let s = EngineFix.world(3, config: Self.followingSnapped)
        let (_, effects) = Engine.reduce(s, .command(.focus(.left)))
        #expect(effects.count > 1)
        if case .warpPointer = effects.last {} else {
            Issue.record("the warp should be the last effect, not \(String(describing: effects.last))")
        }
    }

    // With a session open the visit is owed until the reveal reaches it

    @Test func aFocusMidTransitionIsPaidBeforeTheSessionCloses() throws {
        let s = EngineFix.world(3, config: Self.following)
        let (next, effects) = Engine.reduce(s, .command(.focus(.left)))

        #expect(Self.warps(effects).isEmpty, "a cursor arriving before its window is the flash a cover prevents")
        let owed = try #require(next.pointer.pendingWarp)
        #expect(next.motion.isTransitioning)

        let t = Self.trace(next, effects)
        #expect(t.warps.count == 1, "exactly one visit")
        #expect(t.settled.pointer.pendingWarp == nil)
        #expect(!t.settled.motion.isTransitioning)

        let warpTick = try #require(t.warpTick, "the visit was never paid")
        let closeTick = try #require(t.closeTick)
        #expect(warpTick < closeTick, "the pointer arrives before the transition ends, not with it")
        // The spring's tail is most of the session, so a lead the eye can use lands in its first third.
        #expect(warpTick * 3 < closeTick,
                "paid on tick \(warpTick) of \(closeTick) — too late to read as anticipation")

        // Sent to where the window comes to rest, not where it is mid-flight.
        let resting = try #require(t.settled.world.windows[owed]?.frame)
        let metrics = try #require(t.settled.metrics())
        #expect(t.warps.first == resting.intersection(metrics.workingArea))
    }

    @Test func theCursorLandsOnTheArrivingWindowsStandIn() throws {
        let s = EngineFix.world(3, config: Self.following)
        let (next, effects) = Engine.reduce(s, .command(.focus(.left)))
        let owed = try #require(next.pointer.pendingWarp)

        let t = Self.trace(next, effects)
        let landing = try #require(t.warps.first).center
        let layer = try #require(t.atWarp.motion.layerIds(for: owed).first)
        let standIn = try #require(t.standIns[layer], "the arriving window blitted no frame that tick")

        #expect(standIn.contains(landing),
                "the cursor landed at \(landing) with the window's stand-in at \(standIn)")
        // Still travelling, or this would hold for a visit paid at the close too.
        #expect(!EngineFix.approx(standIn, try #require(t.warps.first), tol: 1),
                "the window should still have ground to cover when the cursor arrives")
    }

    /// Until the reals teleport, the truth plane still describes where the window was.
    @Test func theVisitIsNotPaidBeforeTheCoverIsUp() throws {
        let s = EngineFix.world(3, config: Self.following)
        var (next, effects) = Engine.reduce(s, .command(.focus(.left)))
        let owed = try #require(next.pointer.pendingWarp)

        for case .capture(_, let w, _) in effects {
            let (n, fx) = Engine.reduce(next, .captureReady(w))
            next = n
            effects = fx
        }
        #expect(next.motion.phase(of: MonitorId(1)) == .raising)
        #expect(Self.warps(effects).isEmpty)

        let (ticked, out) = Engine.reduce(next, .tick(dt: 1.0 / 120))
        #expect(Self.warps(out).isEmpty, "a cursor on a photograph of the old desktop")
        #expect(ticked.pointer.pendingWarp == owed, "and the visit is still owed")
    }

    @Test func aCoverOnAnotherDisplayDoesNotHoldTheVisit() throws {
        var s = MonitorSessionTests.desktop(2, config: Self.following)
        let left = try #require(s.monitors.shown(on: MonitorId(1)))
        // On screen there, since a visit to a parked window is dropped for its own reason.
        let owed = try #require(s.workspaces[left].allWindowIds.first(where: s.world.placedOnScreen.contains))
        #expect(s.motion.phase(of: MonitorId(1)) == .idle)

        // A session on the second display only.
        s.motion.openTransition(scope: [owed], on: MonitorId(2))
        #expect(s.motion.isTransitioning)

        s.pointer.pendingWarp = owed
        let (next, effects) = Engine.reduce(s, .tick(dt: 1.0 / 120))
        #expect(Self.warps(effects).count == 1, "the window it is going to is not under a cover")
        #expect(next.pointer.pendingWarp == nil)
    }

    @Test func aSecondFocusMidTransitionRetargetsTheVisit() {
        let s = EngineFix.world(3, config: Self.following)
        let (first, _) = Engine.reduce(s, .command(.focus(.left)))
        let owed = first.pointer.pendingWarp

        let (second, effects) = Engine.reduce(first, .command(.focus(.left)))
        #expect(Self.warps(effects).isEmpty)
        #expect(second.pointer.pendingWarp != nil)
        #expect(second.pointer.pendingWarp != owed, "the visit should follow the newest focus")
    }

    @Test func aTimedOutTransitionStillPaysTheVisit() {
        let s = EngineFix.world(3, config: Self.following)
        let (next, _) = Engine.reduce(s, .command(.focus(.left)))
        #expect(next.pointer.pendingWarp != nil)

        let (closed, effects) = Engine.reduce(next, .holdTimeout(MonitorId(1)))
        #expect(Self.warps(effects).count == 1)
        #expect(closed.pointer.pendingWarp == nil)
    }

    // What is never visited

    @Test func aWindowThatWentAwayIsNotVisited() {
        let s = EngineFix.world(3, config: Self.following)
        let (next, _) = Engine.reduce(s, .command(.focus(.left)))
        let owed = next.pointer.pendingWarp

        let (gone, effects) = Engine.reduce(next, .windowDestroyed(owed ?? WindowId(0)))
        #expect(Self.warps(effects).isEmpty)
        #expect(gone.pointer.pendingWarp == nil || gone.pointer.pendingWarp != owed)
    }

    @Test func aWindowThatWentToTheDockIsNotVisited() throws {
        var s = EngineFix.world(2, config: Self.followingSnapped)
        s = EngineFix.settle(Engine.reduce(s, .windowMinimized(WindowId(1))).0)
        #expect(s.world.windows[WindowId(1)]?.isMinimized == true)

        s.pointer.pendingWarp = WindowId(1)
        let (next, effects) = Engine.reduce(s, .tick(dt: 1.0 / 120))
        #expect(Self.warps(effects).isEmpty)
        #expect(next.pointer.pendingWarp == nil)
    }

    @Test func aParkedWindowIsNotVisited() throws {
        var s = EngineFix.world(3, config: Self.followingSnapped)
        let parked = try #require(s.world.tiledWindowIds.first { !s.world.placedOnScreen.contains($0) })

        s.pointer.pendingWarp = parked
        let (next, effects) = Engine.reduce(s, .tick(dt: 1.0 / 120))
        #expect(Self.warps(effects).isEmpty)
        #expect(next.pointer.pendingWarp == nil)
    }

    /// The control for the test above: it's the predicate, not the tick.
    @Test func anOnScreenWindowIsVisited() throws {
        var s = EngineFix.world(3, config: Self.followingSnapped)
        let onScreen = try #require(s.world.placedOnScreen.sorted().first)

        s.pointer.pendingWarp = onScreen
        let (next, effects) = Engine.reduce(s, .tick(dt: 1.0 / 120))
        #expect(Self.warps(effects).count == 1)
        #expect(next.pointer.pendingWarp == nil)
    }

    /// A straddling window's centre may be off the screen, where macOS would clamp the cursor to the
    /// edge.
    @Test func aStraddlingWindowIsVisitedWhereItCanBeSeen() throws {
        // Three ½-width columns in a 1000-wide viewport, centred on the *middle* one: the outer two
        // hang over the edges by 250 points each.
        var s = EngineFix.world(3, config: Config(widthPresets: PresetCycle([.proportion(0.5)]),
                                                  coverMode: .off, pointerFollowsFocus: .lazy))
        s = EngineFix.settle(Engine.reduce(s, .command(.focus(.left))).0)
        s = EngineFix.settle(Engine.reduce(s, .command(.centerColumn)).0)
        let metrics = try #require(s.metrics())
        let straddler = try #require(s.world.placedOnScreen.sorted().first {
            let frame = s.world.windows[$0]?.frame
            return frame.map { $0.minX < metrics.workingArea.minX } ?? false
        })

        s.pointer.pendingWarp = straddler
        let (_, effects) = Engine.reduce(s, .tick(dt: 1.0 / 120))
        let rect = try #require(Self.warps(effects).first)
        #expect(rect.minX == metrics.workingArea.minX)
        #expect(metrics.workingArea.contains(rect.center))
    }

    // The ladder

    /// Whether a pointer already inside the rect is centred anyway is a question only the shell can
    /// ask, so it reads `recentres` off the config and every rung emits the same warp.
    @Test func everyRungEmitsTheSameWarpAndDiffersOnlyInRecentres() {
        #expect(PointerFollowsFocus.off.recentres == false)
        #expect(PointerFollowsFocus.lazy.recentres == false)
        #expect(PointerFollowsFocus.exceptHover.recentres == true)
        #expect(PointerFollowsFocus.force.recentres == true)

        var emitted: [[Effect]] = []
        for rung in [PointerFollowsFocus.lazy, .exceptHover, .force] {
            var config = Self.followingSnapped
            config.pointerFollowsFocus = rung
            let s = EngineFix.world(3, config: config)
            emitted.append(Engine.reduce(s, .command(.focus(.left))).1)
        }
        #expect(Self.warps(emitted[0]).count == 1)
        #expect(emitted.dropFirst().allSatisfy { $0 == emitted[0] })
    }

    /// Under `force` a hover yanks the cursor under the user's hand toward a centre they didn't aim at.
    @Test func exceptHoverLeavesAHoveredFocusAlone() throws {
        var config = Self.followingSnapped
        config.pointerFollowsFocus = .exceptHover
        config.focusFollowsPointer = true
        var s = EngineFix.world(3, config: config)
        let target = try #require(s.world.tiledWindowIds.first)
        s = EngineFix.settle(Engine.reduce(s, .command(.focus(.right))).0)

        let (next, effects) = Engine.reduce(s, .pointerEntered(target))
        #expect(next.world.focusedWindow == target, "the hover still moves focus")
        #expect(Self.warps(effects).isEmpty)
        #expect(next.pointer.pendingWarp == nil)
    }

    /// The control for the test above.
    @Test func forceFollowsAHoveredFocusToo() throws {
        var config = Self.followingSnapped
        config.pointerFollowsFocus = .force
        config.focusFollowsPointer = true
        var s = EngineFix.world(3, config: config)
        let target = try #require(s.world.tiledWindowIds.first)
        s = EngineFix.settle(Engine.reduce(s, .command(.focus(.right))).0)

        let (_, effects) = Engine.reduce(s, .pointerEntered(target))
        #expect(Self.warps(effects).count == 1)
    }

    /// A Cmd-Tab or a Dock click is a focus the hand isn't already on.
    @Test func exceptHoverStillFollowsASystemFocus() {
        var config = Self.followingSnapped
        config.pointerFollowsFocus = .exceptHover
        let s = EngineFix.world(3, config: config)
        let target = s.world.tiledWindowIds.first { $0 != s.world.focusedWindow }

        let (next, effects) = Engine.reduce(s, .focusChanged(target, origin: .system))
        #expect(next.world.focusedWindow == target)
        #expect(Self.warps(effects).count == 1)
    }

    @Test func exceptHoverStillFollowsAnArrivingWindow() {
        var config = Self.followingSnapped
        config.pointerFollowsFocus = .exceptHover
        let s = EngineFix.world(3, config: config)

        let (next, effects) = Engine.reduce(s, .windowCreated(EngineFix.snapshot(9)))
        #expect(next.world.focusedWindow == WindowId(9))
        #expect(Self.warps(effects).count == 1)
    }

    /// Reachable between a session opening and its cover going up, the one interval in which the shell
    /// still dispatches a crossing into an open transition.
    @Test func aHoveredFocusCancelsAVisitAlreadyOwed() throws {
        var config = Self.following
        config.pointerFollowsFocus = .exceptHover
        config.focusFollowsPointer = true
        let s = EngineFix.world(3, config: config)

        let (commanded, _) = Engine.reduce(s, .command(.focus(.left)))
        let owed = try #require(commanded.pointer.pendingWarp)
        #expect(commanded.motion.isTransitioning)

        let hovered = try #require(s.world.tiledWindowIds.first { $0 != owed })
        let (next, effects) = Engine.reduce(commanded, .pointerEntered(hovered))
        #expect(next.world.focusedWindow == hovered)
        #expect(Self.warps(effects).isEmpty)
        #expect(next.pointer.pendingWarp == nil,
                "the visit to the window focus has left is not still owed")
    }

    @Test func offOwesNoVisit() {
        var config = Self.followingSnapped
        config.pointerFollowsFocus = .off
        let s = EngineFix.world(3, config: config)
        let (next, effects) = Engine.reduce(s, .command(.focus(.left)))
        #expect(Self.warps(effects).isEmpty)
        #expect(next.pointer.pendingWarp == nil)
    }

    @Test func turningTheSettingOffCancelsAVisitAlreadyOwed() throws {
        let s = EngineFix.world(3, config: Self.following)
        let (owing, _) = Engine.reduce(s, .command(.focus(.left)))
        #expect(owing.pointer.pendingWarp != nil)
        #expect(owing.motion.isTransitioning)

        var off = owing.config
        off.pointerFollowsFocus = .off
        let (next, effects) = Engine.reduce(owing, .configChanged(off))
        #expect(next.pointer.pendingWarp == nil)
        #expect(Self.warps(effects).isEmpty)

        let (closed, out) = Engine.reduce(next, .holdTimeout(MonitorId(1)))
        #expect(Self.warps(out).isEmpty)
        #expect(closed.pointer.pendingWarp == nil)
    }

    // The setting

    @Test func withTheSettingOffNothingIsEmitted() {
        let s = EngineFix.world(3, config: Config(widthPresets: PresetCycle([.proportion(1.0)]),
                                                  coverMode: .off))
        let (next, effects) = Engine.reduce(s, .command(.focus(.left)))
        #expect(Self.warps(effects).isEmpty)
        #expect(next.pointer.pendingWarp == nil)
    }

    @Test func aScrollThatDoesNotMoveFocusOwesNothing() {
        var s = EngineFix.world(3, config: Self.followingSnapped)
        s = EngineFix.settle(Engine.reduce(s, .command(.centerColumn)).0)

        let (next, effects) = Engine.reduce(s, .command(.centerColumn))
        #expect(Self.warps(effects).isEmpty)
        #expect(next.pointer.pendingWarp == nil)
    }

    @Test func focusLeavingEverythingOwesNothing() {
        let s = EngineFix.world(3, config: Self.followingSnapped)
        let (next, effects) = Engine.reduce(s, .focusChanged(nil, origin: .system))
        #expect(Self.warps(effects).isEmpty)
        #expect(next.pointer.pendingWarp == nil)
    }
}
