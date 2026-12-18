import Foundation
import Testing
@testable import EmiraCore

@Suite struct EngineDrawerTests {

    static let monitor = MonitorId(1)
    static let music = "music"
    static let spotify = "com.spotify.client"
    /// The default padding on `EngineFix.displayFrame`: a tenth of each axis.
    static let rect = Rect(x: 100, y: 80, width: 800, height: 640)

    static func config(_ base: Config = EngineFix.halfWidth) -> Config {
        var config = base
        config.windowRules = [WindowRule(appId: spotify, drawer: music)]
        return config
    }

    /// Two strip windows and Spotify, met at launch and put away in its drawer; focus on window 2.
    static func world(_ config: Config = Self.config()) -> State {
        let s = EngineFix.world(2, config: config)
        let (next, fx) = Engine.reduce(s, .windowCreated(EngineFix.snapshot(3, bundle: spotify,
                                                                            wasAlreadyOpen: true)))
        return EngineFix.settle(next, fx)
    }

    static func reduce(_ s: State, _ event: Event) -> (State, [Effect]) { Engine.reduce(s, event) }

    static func command(_ s: State, _ command: Command) -> (State, [Effect]) {
        Engine.reduce(s, .command(command))
    }

    static func opened(_ s: State = Self.world()) -> State {
        let (next, fx) = command(s, .toggleDrawer(music))
        return EngineFix.settle(next, fx)
    }

    static func fence(of id: WindowId, in fx: [Effect]) -> Rect? {
        for effect in fx {
            if case .confirmFocus(let window, _, let within) = effect, window == id { return within }
        }
        return nil
    }

    static func index(_ fx: [Effect], _ predicate: (Effect) -> Bool) -> Int? { fx.firstIndex(where: predicate) }

    // Filling

    @Test func aRuleFillsADrawerAtLaunchAndPutsTheWindowAway() {
        let s = Self.world()
        #expect(s.world.drawers[Self.music] == WindowId(3))
        #expect(!s.world.participatesInTiling(WindowId(3)))
        #expect(s.workspaces.workspace(of: WindowId(3)) == nil)
        #expect(s.world.parkedSlots[WindowId(3)] != nil)
        #expect(s.openDrawer == nil)
        #expect(s.world.focusedWindow == WindowId(2))
        #expect(!s.world.isOnScreen(WindowId(3)))
    }

    @Test func aWindowGoingIntoADrawerIsParkedAtTheSizeItOpensAt() {
        // Met at launch at 200 × 200, and moved in from a half-width column.
        #expect(Self.world().world.windows[WindowId(3)]?.frame.size == Self.rect.size)
        let s = EngineFix.world(2, config: EngineFix.halfWidth)
        let (after, fx) = Self.command(s, .moveIntoDrawer("notes"))
        let (settled, all) = EngineFix.settleRecording(after, fx)
        #expect(EngineFix.placement(of: WindowId(2), in: all)?.size == Self.rect.size)
        #expect(settled.world.windows[WindowId(2)]?.frame.size == Self.rect.size)
    }

    @Test func aSizeTheAppRefusedInItsDrawerIsTheSizeItIsParkedAt() {
        let s = Self.opened()
        let actual = Rect(x: 100, y: 80, width: 900, height: 700)
        var (after, fx) = Self.reduce(s, .placementCorrected(WindowId(3), requested: Self.rect,
                                                             actual: actual))
        after = Self.reduce(EngineFix.settle(after, fx), .axLanded(WindowId(3))).0
        (after, fx) = Self.command(after, .toggleDrawer(Self.music))
        let settled = EngineFix.settle(after, fx)
        #expect(settled.world.parkedSlots[WindowId(3)]?.size == actual.size)
    }

    @Test func anOccupiedDrawerLeavesASecondWindowToTheStrip() {
        let s = Self.world()
        let second = EngineFix.snapshot(4, bundle: Self.spotify)
        let (after, fx) = EngineFix.run(s, [.windowCreated(second)])
        let settled = EngineFix.settle(after, fx)
        #expect(settled.world.drawers[Self.music] == WindowId(3))
        #expect(settled.world.participatesInTiling(WindowId(4)))
        #expect(settled.workspaces.workspace(of: WindowId(4)) != nil)
    }

    @Test func aWindowOpenedNowIsFollowedIntoItsDrawer() {
        let s = EngineFix.world(2, config: Self.config())
        let (after, fx) = Self.reduce(s, .windowCreated(EngineFix.snapshot(3, bundle: Self.spotify)))
        #expect(after.openDrawer?.name == Self.music)
        #expect(after.world.focusedWindow == WindowId(3))
        let settled = EngineFix.settle(after, fx)
        #expect(EngineFix.approx(settled.world.windows[WindowId(3)]!.frame, Self.rect))
    }

    /// An app focuses a window before emira meets it, so focus reads `nil` when the window arrives.
    @Test func aWindowFollowedIntoItsDrawerRemembersWhereTheUserWas() {
        var s = EngineFix.world(2, config: Self.config())
        s = Self.reduce(s, .focusChanged(nil, origin: .system)).0
        let (after, _) = Self.reduce(s, .windowCreated(EngineFix.snapshot(3, bundle: Self.spotify)))
        #expect(after.openDrawer?.returnFocus == WindowId(2))
    }

    @Test func aDrawerAndAWorkspaceInOneRuleIsAContradiction() {
        #expect(WindowRule(appId: "a", workspace: .first, drawer: "x").drawerContradictsItself)
        #expect(WindowRule(appId: "a", width: .proportion(0.5), drawer: "x").drawerContradictsItself)
        #expect(!WindowRule(appId: "a", float: true, drawer: "x").drawerContradictsItself)
    }

    // Opening

    @Test func togglingOpensOverTheStripFencedAndFocused() {
        let s = Self.world()
        let strip = s.workspaces[s.monitors.shown]
        let (opened, fx) = Self.command(s, .toggleDrawer(Self.music))
        #expect(opened.openDrawer == OpenDrawer(name: Self.music, monitor: Self.monitor,
                                                returnFocus: WindowId(2)))
        #expect(opened.world.focusedWindow == WindowId(3))
        // The head batch: its picture and the fence, pointed at the drawer, and nothing moved yet.
        #expect(EngineFix.capturedIds(in: fx) == [WindowId(3)])
        #expect(Self.fence(of: WindowId(3), in: fx) == Self.rect)
        #expect(EngineFix.placement(of: WindowId(3), in: fx) == nil)

        let (settled, all) = EngineFix.settleRecording(opened, fx)
        let fenced = Self.index(all) { if case .confirmFocus = $0 { true } else { false } }
        let placed = Self.index(all) { $0 == .setFrame(WindowId(3), Self.rect) }
        #expect(fenced != nil && placed != nil && fenced! < placed!)
        #expect(all.contains(.focus(WindowId(3))))
        #expect(settled.world.placedOnScreen.contains(WindowId(3)))
        // Nothing on the strip moved, scrolled or resized.
        #expect(settled.workspaces[settled.monitors.shown] == strip)
        #expect(!all.contains { if case .setFrame(let id, _) = $0 { id != WindowId(3) } else { false } })
    }

    @Test func itSlidesInFromTheNearestEdgeAndRisesFromTheBottomOnATie() {
        let s = Self.world()
        let stowed = s.stowedFrame(Self.music, on: Self.monitor)
        #expect(stowed == Self.rect.offsetBy(dx: 0, dy: 800 - 80 + State.stowMargin))

        var right = Self.config()
        right.drawerRules = [DrawerRule(name: Self.music, top: .proportion(0.05),
                                        left: .proportion(0.55), bottom: .proportion(0.05),
                                        right: .proportion(0.02))]
        let panel = EngineFix.booted(config: right)
        let frame = panel.drawerFrame(Self.music, on: Self.monitor)!
        #expect(frame == Rect(x: 550, y: 40, width: 430, height: 720))
        #expect(panel.stowedFrame(Self.music, on: Self.monitor)?.minX == 1000 + State.stowMargin)
    }

    @Test func thePictureTravelsFromOffTheEdgeIntoTheDrawer() {
        let s = Self.world()
        let stowed = s.stowedFrame(Self.music, on: Self.monitor)!
        var (live, fx) = Self.command(s, .toggleDrawer(Self.music))
        var first: Rect?
        var last: Rect?
        for _ in 0..<400 {
            var feedback: [Event] = []
            for effect in fx {
                switch effect {
                case .capture(_, let w, _): feedback.append(.captureReady(w))
                case .beginTransition(let m, _): feedback.append(.coverOnScreen(m))
                case .confirmFocus(let w, _, _): feedback.append(.focusConfirmed(w))
                case .setFrame(let w, _): feedback.append(.axLanded(w))
                case .setLayerFrame(let layer, let rect)
                    where live.motion.transition(of: Self.monitor)?.layerId(for: WindowId(3)) == layer:
                    if first == nil { first = rect }
                    last = rect
                default: break
                }
            }
            fx = []
            guard live.motion.isTransitioning else { break }
            for event in feedback.isEmpty ? [Event.tick(dt: 1.0 / 120)] : feedback {
                let (next, out) = Engine.reduce(live, event)
                live = next
                fx += out
            }
        }
        #expect(first.map { EngineFix.approx($0, stowed, tol: 1) } == true)
        #expect(last.map { EngineFix.approx($0, Self.rect, tol: 1) } == true)
    }

    @Test func aPinItCoversIsDrawnUnderItRatherThanCutThroughIt() {
        var s = Self.world()
        s.world.setPin(WindowId(1), on: Self.monitor, side: .left)
        s = EngineFix.settle(s, Engine.reduce(s, .command(.focusPinned)).1)
        s.world.setFocus(WindowId(2))
        let (opened, fx) = Self.command(s, .toggleDrawer(Self.music))
        #expect(Set(EngineFix.capturedIds(in: fx)) == [WindowId(1), WindowId(3)])
        // The pin is in scope, so the cover isn't cut around it, and the drawer is fenced, not the pin.
        let (_, all) = EngineFix.settleRecording(opened, fx)
        #expect(!all.contains { if case .confirmFocus(WindowId(1), _, _) = $0 { true } else { false } })
        #expect(!all.contains { if case .setCoverClearing(_, let pins) = $0 { !pins.isEmpty } else { false } })
    }

    @Test func anEmptyDrawerIsRefusedAndChangesNothing() {
        let s = Self.world()
        #expect(Engine.refusal(of: .toggleDrawer("notes"), in: s) == "drawer \"notes\" is empty")
        #expect(Engine.refusal(of: .openDrawer("notes"), in: s) == "drawer \"notes\" is empty")
        #expect(Engine.refusal(of: .toggleDrawer(Self.music), in: s) == nil)
        let (after, fx) = Self.command(s, .toggleDrawer("notes"))
        #expect(after == s)
        #expect(fx.isEmpty)
    }

    @Test func openingAnOpenDrawerChangesNothing() {
        let s = Self.opened()
        let (after, fx) = Self.command(s, .openDrawer(Self.music))
        #expect(after == s)
        #expect(fx.isEmpty)
    }

    // Closing

    @Test func togglingAgainClosesParksAndHandsFocusBackOnceParked() {
        let s = Self.opened()
        let (closed, fx) = Self.command(s, .toggleDrawer(Self.music))
        #expect(closed.openDrawer == nil)
        #expect(closed.world.focusedWindow == WindowId(2))
        // Held until the window is parked: the strip's app in front would cover it in the open.
        #expect(!fx.contains(.focus(WindowId(2))))
        let (settled, all) = EngineFix.settleRecording(closed, fx)
        let parked = Self.index(all) { if case .park(WindowId(3), _) = $0 { true } else { false } }
        let returned = Self.index(all) { $0 == .focus(WindowId(2)) }
        #expect(parked != nil && returned != nil && parked! < returned!)
        #expect(settled.world.parkedSlots[WindowId(3)] != nil)
        #expect(!settled.world.isOnScreen(WindowId(3)))
    }

    @Test func closeDrawerClosesWhateverIsOpenHereAndIsOkWithNone() {
        let (closed, _) = Self.command(Self.opened(), .closeDrawer)
        #expect(closed.openDrawer == nil)
        let s = Self.world()
        let (after, fx) = Self.command(s, .closeDrawer)
        #expect(after == s)
        #expect(fx.isEmpty)
    }

    @Test func focusOnTheStripClosesItWithoutReturningFocus() {
        let s = Self.opened()
        let (closed, fx) = Self.reduce(s, .focusChanged(WindowId(1), origin: .system))
        #expect(closed.openDrawer == nil)
        #expect(closed.world.focusedWindow == WindowId(1))
        #expect(!fx.contains(.focus(WindowId(2))))
        let settled = EngineFix.settle(closed, fx)
        #expect(settled.world.parkedSlots[WindowId(3)] != nil)
        #expect(settled.world.focusedWindow == WindowId(1))
    }

    /// The click has already put the window in front of the drawer, so the cover draws it there.
    @Test func aClickedWindowStaysInFrontOfTheDrawerAsItLeaves() {
        let s = Self.opened()
        let (closed, fx) = Self.reduce(s, .focusChanged(WindowId(1), origin: .system))
        #expect(Set(EngineFix.capturedIds(in: fx)) == [WindowId(1), WindowId(3)])
        var raised = closed
        var raise: [Effect] = []
        for window in [WindowId(1), WindowId(3)] {
            let (next, out) = Self.reduce(raised, .captureReady(window))
            raised = next
            raise += out
        }
        let session = raised.motion.transition(of: Self.monitor)
        let order = raise.compactMap { if case .elevateLayer(let layer) = $0 { layer } else { nil } }
        #expect(order.suffix(2) == [session?.layerId(for: WindowId(3)), session?.layerId(for: WindowId(1))])
    }

    /// A close by command holds the return until the window is parked, so the drawer leaves on top.
    @Test func aDrawerClosedByCommandLeavesOnTop() {
        let (closed, fx) = Self.command(Self.opened(), .toggleDrawer(Self.music))
        #expect(EngineFix.capturedIds(in: fx) == [WindowId(3)])
        let (raised, raise) = Self.reduce(closed, .captureReady(WindowId(3)))
        let layer = raised.motion.transition(of: Self.monitor)?.layerId(for: WindowId(3))
        let order = raise.compactMap { if case .elevateLayer(let layer) = $0 { layer } else { nil } }
        #expect(order.last == layer)
    }

    @Test func focusOnNothingClosesIt() {
        let (closed, _) = Self.reduce(Self.opened(), .focusChanged(nil, origin: .system))
        #expect(closed.openDrawer == nil)
    }

    @Test func ourOwnEchoesWhileOpeningKeepItOpen() {
        let s = Self.world()
        let (opened, _) = Self.command(s, .toggleDrawer(Self.music))
        let (echoed, fx) = Self.reduce(opened, .focusChanged(WindowId(3), origin: .ours))
        #expect(echoed.openDrawer == opened.openDrawer)
        #expect(EngineFix.capturedIds(in: fx).isEmpty)
    }

    @Test func aDialogThatOpenedOutOfItKeepsItOpen() {
        let s = Self.opened()
        let dialog = EngineFix.snapshot(4, bundle: Self.spotify, role: .dialog)
        var (after, _) = Self.reduce(s, .windowCreated(dialog))
        #expect(after.world.openers[WindowId(4)] == WindowId(3))
        (after, _) = Self.reduce(after, .focusChanged(WindowId(4), origin: .system))
        #expect(after.openDrawer?.name == Self.music)
        #expect(after.world.focusedWindow == WindowId(4))
        // And back to the drawer's window, still inside it.
        (after, _) = Self.reduce(after, .focusChanged(WindowId(3), origin: .system))
        #expect(after.openDrawer?.name == Self.music)
    }

    @Test func aDialogItOpenedIsRaisedOverItEachTimeItIsFocused() {
        var s = Self.opened()
        s = Self.reduce(s, .windowCreated(EngineFix.snapshot(4, bundle: Self.spotify, role: .dialog))).0
        let (closed, cfx) = Self.command(s, .toggleDrawer(Self.music))
        let reopenFrom = EngineFix.settle(closed, cfx)
        let (_, fx) = Self.command(reopenFrom, .toggleDrawer(Self.music))
        let fenced = Self.index(fx) { if case .confirmFocus(WindowId(3), _, _) = $0 { true } else { false } }
        let raised = Self.index(fx) { $0 == .raise(WindowId(4)) }
        #expect(fenced != nil && raised != nil && fenced! < raised!)
    }

    @Test func aNewStandardWindowOfItsAppTilesUnderItAndClosesIt() {
        let s = Self.opened()
        let (after, fx) = EngineFix.run(s, [.windowCreated(EngineFix.snapshot(4, bundle: Self.spotify))])
        let settled = EngineFix.settle(after, fx)
        #expect(settled.openDrawer == nil)
        #expect(settled.world.focusedWindow == WindowId(4))
        #expect(settled.workspaces.workspace(of: WindowId(4)) == settled.monitors.shown)
        // Beside where the user was working, not at the end.
        let strip = settled.workspaces[settled.monitors.shown]
        #expect(strip.columnIndex(ofWindow: WindowId(4)) == strip.columnIndex(ofWindow: WindowId(2))! + 1)
        #expect(settled.world.parkedSlots[WindowId(3)] != nil)
    }

    @Test func cmdTabOntoItsWindowOpensIt() {
        let s = Self.world()
        let (after, fx) = Self.reduce(s, .focusChanged(WindowId(3), origin: .system))
        #expect(after.openDrawer?.name == Self.music)
        #expect(after.openDrawer?.returnFocus == WindowId(2))
        // The shell moved focus: none is announced, but the fence still brings it forward.
        #expect(!fx.contains(.focus(WindowId(3))))
        #expect(Self.fence(of: WindowId(3), in: fx) == Self.rect)
    }

    @Test func openingASecondDrawerClosesTheFirstAndKeepsItsReturn() {
        var config = Self.config()
        config.windowRules.append(WindowRule(appId: "com.notes", drawer: "notes"))
        var s = Self.world(config)
        let (adopted, afx) = Self.reduce(s, .windowCreated(
            EngineFix.snapshot(4, bundle: "com.notes", wasAlreadyOpen: true)))
        s = EngineFix.settle(adopted, afx)
        s.world.setFocus(WindowId(2))
        s = Self.opened(s)
        let (after, fx) = Self.command(s, .toggleDrawer("notes"))
        #expect(after.openDrawer == OpenDrawer(name: "notes", monitor: Self.monitor,
                                               returnFocus: WindowId(2)))
        let settled = EngineFix.settle(after, fx)
        #expect(settled.world.parkedSlots[WindowId(3)] != nil)
        #expect(settled.world.placedOnScreen.contains(WindowId(4)))
    }

    // The window going away

    @Test func closingTheWindowClosesTheDrawerAndHandsFocusBack() {
        let (after, fx) = Self.reduce(Self.opened(), .windowDestroyed(WindowId(3)))
        #expect(after.openDrawer == nil)
        #expect(after.world.drawers.isEmpty)
        #expect(after.world.focusedWindow == WindowId(2))
        #expect(fx.contains(.focus(WindowId(2))))
    }

    @Test func aWindowClosedWhileItsDrawerIsClosedEmptiesItForTheNextArrival() {
        let (s, _) = Self.reduce(Self.world(), .windowDestroyed(WindowId(3)))
        #expect(s.world.drawers.isEmpty)
        let (after, _) = Self.reduce(s, .windowCreated(
            EngineFix.snapshot(5, bundle: Self.spotify, wasAlreadyOpen: true)))
        #expect(after.world.drawers[Self.music] == WindowId(5))
    }

    @Test func minimizingOrHidingClosesItAndComingBackReopensIt() {
        for away in [Event.windowMinimized(WindowId(3)), .windowHidden(WindowId(3))] {
            let (gone, fx) = Self.reduce(Self.opened(), away)
            #expect(gone.openDrawer == nil, "\(away)")
            #expect(gone.world.focusedWindow == WindowId(2), "\(away)")
            #expect(fx.contains(.focus(WindowId(2))), "\(away)")
            #expect(gone.world.drawers[Self.music] == WindowId(3), "\(away) emptied the drawer")
            #expect(!fx.contains { if case .park(WindowId(3), _) = $0 { true } else { false } })
        }
        let (gone, gfx) = Self.reduce(Self.opened(), .windowMinimized(WindowId(3)))
        let (back, _) = Self.reduce(EngineFix.settle(gone, gfx), .windowDeminimized(WindowId(3)))
        #expect(back.openDrawer?.name == Self.music)
        #expect(back.world.focusedWindow == WindowId(3))
    }

    /// An app unhiding activates before its windows are heard to come back, so the report comes first.
    @Test func unhidingReopensItWhicheverOfTheReportAndTheReturnComesFirst() {
        let (hidden, hfx) = Self.reduce(Self.opened(), .windowHidden(WindowId(3)))
        let away = EngineFix.settle(hidden, hfx)
        var (s, _) = Self.reduce(away, .focusChanged(WindowId(3), origin: .system))
        #expect(s.openDrawer == nil)
        (s, _) = Self.reduce(s, .windowUnhidden(WindowId(3)))
        #expect(s.openDrawer?.name == Self.music)
        #expect(s.openDrawer?.returnFocus == WindowId(2))

        (s, _) = Self.reduce(away, .windowUnhidden(WindowId(3)))
        #expect(s.openDrawer == nil)
        (s, _) = Self.reduce(s, .focusChanged(WindowId(3), origin: .system))
        #expect(s.openDrawer?.name == Self.music)
    }

    @Test func nativeFullScreenClosesItAndComingBackWithFocusReopensIt() {
        let (full, fx) = Self.reduce(Self.opened(), .windowFullScreen(WindowId(3), true))
        #expect(full.openDrawer == nil)
        #expect(full.world.focusedWindow == WindowId(3))
        #expect(full.world.drawers[Self.music] == WindowId(3))
        let settled = EngineFix.settle(full, fx)
        #expect(!settled.world.parkedSlots.keys.contains(WindowId(3)))
        let (back, _) = Self.reduce(settled, .windowFullScreen(WindowId(3), false))
        #expect(back.openDrawer?.name == Self.music)
    }

    // The window's verbs

    @Test func movingAWindowIntoADrawerEvictsTheOccupantOntoTheStrip() {
        let s = Self.world()
        let (after, fx) = Self.command(s, .moveIntoDrawer(Self.music))
        let settled = EngineFix.settle(after, fx)
        #expect(settled.world.drawers[Self.music] == WindowId(2))
        #expect(settled.world.participatesInTiling(WindowId(3)))
        #expect(settled.workspaces.workspace(of: WindowId(3)) == settled.monitors.shown)
        #expect(settled.world.parkedSlots[WindowId(2)] != nil)
        // It went away: focus to the successor, and the drawer stays closed.
        #expect(settled.openDrawer == nil)
        #expect(settled.world.focusedWindow != WindowId(2))
        #expect(settled.world.focusedWindow != nil)
    }

    @Test func movingAWindowIntoAnEmptyDrawerSlidesItTowardsItsEdge() {
        let s = EngineFix.world(2, config: EngineFix.halfWidth)
        let (after, fx) = Self.command(s, .moveIntoDrawer("notes"))
        #expect(after.world.drawers["notes"] == WindowId(2))
        #expect(after.motion.windowAnimator(WindowId(2)) != nil)
        // On top of its successor, which focus has gone to but which never stood over it.
        let (raised, raise) = EngineFix.run(after, [.captureReady(WindowId(1)), .captureReady(WindowId(2))])
        let layer = raised.motion.transition(of: Self.monitor)?.layerId(for: WindowId(2))
        let order = raise.compactMap { if case .elevateLayer(let layer) = $0 { layer } else { nil } }
        #expect(order.last == layer)
        let settled = EngineFix.settle(after, fx)
        #expect(settled.world.parkedSlots[WindowId(2)] != nil)
        #expect(settled.world.focusedWindow == WindowId(1))
    }

    // Each trip its own style

    @Test func aSnappedDrawerOpensUnderTheCoverWithNoTravel() {
        var config = Self.config()
        config.drawerStyle = .snap
        let (after, fx) = Self.command(Self.world(config), .toggleDrawer(Self.music))
        #expect(after.motion.isTransitioning, "it still opens under a cover")
        #expect(after.motion.windowAnimator(WindowId(3)) == nil)
        let (settled, all) = EngineFix.settleRecording(after, fx)
        #expect(settled.openDrawer?.name == Self.music)
        #expect(EngineFix.fade(on: Self.monitor, in: all) == Motion.snappedFade)
    }

    @Test func aDrawerSlidesOverAStripThatSnaps() {
        var config = Self.config()
        config.windowStyle = .snap
        let (after, _) = Self.command(Self.world(config), .toggleDrawer(Self.music))
        #expect(after.motion.windowAnimator(WindowId(3)) != nil)
    }

    @Test func aWindowLeavingADrawerTravelsUnderTheDrawersStyle() {
        var snapping = Self.config()
        snapping.drawerStyle = .snap
        let (snapped, _) = Self.command(Self.opened(Self.world(snapping)), .moveOutOfDrawer)
        #expect(snapped.motion.isTransitioning)
        #expect(snapped.motion.windowAnimator(WindowId(3)) == nil)

        var sliding = Self.config()
        sliding.windowStyle = .snap
        let (slid, _) = Self.command(Self.opened(Self.world(sliding)), .moveOutOfDrawer)
        #expect(slid.motion.windowAnimator(WindowId(3)) != nil, "the strip's snap took the drawer's trip")
    }

    /// One edit, two trips: the window crosses the drawer's edge, and the strip closes the gap.
    @Test func aWindowGoingIntoADrawerAndTheStripClosingUpTakeTheirOwnStyles() {
        var config = EngineFix.halfWidth
        config.drawerStyle = .snap
        var s = EngineFix.world(3, config: config)
        let (left, leftFx) = Self.command(s, .focus(.left))
        s = EngineFix.settle(left, leftFx)
        #expect(s.world.focusedWindow == WindowId(2))
        let (after, _) = Self.command(s, .moveIntoDrawer("notes"))
        #expect(after.world.drawers["notes"] == WindowId(2))
        #expect(after.motion.windowAnimator(WindowId(2)) == nil)
        #expect(after.motion.windowAnimator(WindowId(3)) != nil)
    }

    @Test func movingTheOccupantIntoItsOwnDrawerChangesNothing() {
        let s = Self.opened()
        let (after, fx) = Self.command(s, .moveIntoDrawer(Self.music))
        #expect(after == s)
        #expect(fx.isEmpty)
    }

    @Test func movingItOutTilesItAndKeepsFocus() {
        let (after, fx) = Self.command(Self.opened(), .moveOutOfDrawer)
        let settled = EngineFix.settle(after, fx)
        #expect(settled.world.drawers.isEmpty)
        #expect(settled.openDrawer == nil)
        #expect(settled.world.focusedWindow == WindowId(3))
        #expect(settled.workspaces.workspace(of: WindowId(3)) == settled.monitors.shown)
    }

    @Test func movingAWindowOutOfNoDrawerChangesNothing() {
        let s = Self.world()
        let (after, fx) = Self.command(s, .moveOutOfDrawer)
        #expect(after == s)
        #expect(fx.isEmpty)
    }

    @Test func toggleInDrawerPutsAWindowInAndTakesItBackOut() {
        let (into, fx) = Self.command(Self.world(), .toggleInDrawer(Self.music))
        let filled = EngineFix.settle(into, fx)
        #expect(filled.world.drawers[Self.music] == WindowId(2))
        #expect(filled.workspaces.workspace(of: WindowId(3)) == filled.monitors.shown)

        let opened = Self.opened(filled)
        #expect(opened.world.focusedWindow == WindowId(2))
        let (out, outFx) = Self.command(opened, .toggleInDrawer(Self.music))
        let emptied = EngineFix.settle(out, outFx)
        #expect(emptied.world.drawers.isEmpty)
        #expect(emptied.openDrawer == nil)
        #expect(emptied.world.focusedWindow == WindowId(2))
        #expect(emptied.workspaces.workspace(of: WindowId(2)) == emptied.monitors.shown)
    }

    @Test func toggleInDrawerMovesAWindowFromAnotherDrawerIn() {
        let (after, fx) = Self.command(Self.opened(), .toggleInDrawer("notes"))
        let settled = EngineFix.settle(after, fx)
        #expect(settled.world.drawers == ["notes": WindowId(3)])
    }

    @Test func floatOffTilesItAndKeepsFocus() {
        let (after, fx) = Self.command(Self.opened(), .float(.off))
        let settled = EngineFix.settle(after, fx)
        #expect(settled.world.drawers.isEmpty)
        #expect(settled.openDrawer == nil)
        #expect(settled.world.focusedWindow == WindowId(3))
        #expect(settled.workspaces.workspace(of: WindowId(3)) == settled.monitors.shown)
    }

    @Test func floatOnLeavesItFloatingWhereItStands() {
        let (after, fx) = Self.command(Self.opened(), .float(.on))
        let settled = EngineFix.settle(after, fx)
        #expect(settled.world.drawers.isEmpty)
        #expect(settled.openDrawer == nil)
        #expect(settled.world.isFloatedByChoice(WindowId(3)))
        #expect(settled.world.focusedWindow == WindowId(3))
        #expect(EngineFix.approx(settled.world.windows[WindowId(3)]!.frame, Self.rect))
    }

    @Test func pinningTakesItOutOfTheDrawer() {
        let (after, fx) = Self.command(Self.opened(), .pin(.left))
        let settled = EngineFix.settle(after, fx)
        #expect(settled.world.drawers.isEmpty)
        #expect(settled.openDrawer == nil)
        #expect(settled.world.isPinned(WindowId(3)))
        #expect(settled.world.focusedWindow == WindowId(3))
    }

    @Test func moveToWorkspaceTakesItOutAndHandsFocusBack() {
        let (after, fx) = Self.command(Self.opened(), .moveToWorkspace(.name(WorkspaceName("2")!)))
        let settled = EngineFix.settle(after, fx)
        #expect(settled.world.drawers.isEmpty)
        #expect(settled.openDrawer == nil)
        #expect(settled.workspaces.workspace(of: WindowId(3)) == WorkspaceName("2"))
        #expect(settled.world.focusedWindow == WindowId(2))
    }

    @Test func moveToWorkspaceAndFocusFollowsIt() {
        let (after, fx) = Self.command(Self.opened(), .moveToWorkspaceAndFocus(.name(WorkspaceName("2")!)))
        let settled = EngineFix.settle(after, fx)
        #expect(settled.monitors.shown == WorkspaceName("2"))
        #expect(settled.world.focusedWindow == WindowId(3))
        #expect(settled.openDrawer == nil)
    }

    @Test func theStripVerbsDoNothingToADrawerWindow() {
        let s = Self.opened()
        let inert: [Command] = [
            .focus(.left), .focus(.right), .focus(.up), .focus(.down),
            .moveWindow(.left), .moveWindow(.right), .cycleWidth, .grow(.percent(10)),
            .shrink(.percent(10)), .cycleHeight, .fullscreen(.toggle), .consumeOrExpel(.left),
            .centerColumn,
        ]
        for verb in inert {
            let (after, fx) = Self.command(s, verb)
            #expect(after == s, "\(verb) changed the state")
            #expect(fx.isEmpty, "\(verb) did something")
        }
    }

    @Test func closeWindowAsksTheAppAndWaits() {
        let s = Self.opened()
        let (after, fx) = Self.command(s, .closeWindow)
        #expect(fx == [.closeWindow(WindowId(3))])
        #expect(after.openDrawer == s.openDrawer)
    }

    @Test func focusingAWorkspaceClosesItInTheSameTransition() {
        let s = Self.opened()
        let (after, fx) = Self.command(s, .focusWorkspace(.name(WorkspaceName("2")!)))
        #expect(after.openDrawer == nil)
        #expect(after.motion.transition(of: Self.monitor)?.windows.contains(WindowId(3)) == true)
        let settled = EngineFix.settle(after, fx)
        #expect(settled.world.parkedSlots[WindowId(3)] != nil)
    }

    /// The drawer is on no workspace, so the one it stands over is somewhere to go: onto its strip,
    /// held until the window is parked, as a close by command is.
    @Test func focusingTheWorkspaceUnderItClosesItOntoTheStrip() {
        let (closed, fx) = Self.command(Self.opened(), .focusWorkspace(.name(.first)))
        #expect(closed.openDrawer == nil)
        #expect(closed.monitors.shown == .first)
        #expect(closed.world.focusedWindow == WindowId(2))
        let (settled, all) = EngineFix.settleRecording(closed, fx)
        let parked = Self.index(all) { if case .park(WindowId(3), _) = $0 { true } else { false } }
        let focused = Self.index(all) { $0 == .focus(WindowId(2)) }
        #expect(parked != nil && focused != nil && parked! < focused!)
        #expect(settled.world.focusedWindow == WindowId(2))
    }

    /// Not back to a float it took focus from, which is on no workspace either.
    @Test func focusingTheWorkspaceUnderItPassesOverAFloatItTookFocusFrom() {
        let (floated, fx) = Self.command(Self.world(), .float(.on))
        let floating = EngineFix.settle(floated, fx)
        let s = Self.opened(floating)
        #expect(s.openDrawer?.returnFocus == WindowId(2))
        let (closed, _) = Self.command(s, .focusWorkspace(.name(.first)))
        #expect(closed.world.focusedWindow == WindowId(1))
    }

    @Test func focusingTheWorkspaceInViewWithNoDrawerOpenChangesNothing() {
        let s = Self.world()
        let (after, fx) = Self.command(s, .focusWorkspace(.name(.first)))
        #expect(after == s)
        #expect(fx.isEmpty)
    }

    // Pointer, hoists, veils

    @Test func hoveringTheStripUnderItIsIgnored() {
        var config = Self.config()
        config.focusFollowsPointer = true
        let s = Self.opened(Self.world(config))
        let (after, fx) = Self.reduce(s, .pointerEntered(WindowId(1)))
        #expect(after == s)
        #expect(fx.isEmpty)
    }

    @Test func aChosenFloatIsNeitherBuriedByItNorHoistedOverIt() {
        var s = Self.world()
        s = Self.reduce(s, .windowCreated(EngineFix.snapshot(9, bundle: "com.x", role: .dialog,
                                                              frame: Rect(x: 400, y: 300, width: 200,
                                                                          height: 150)))).0
        s.world.setFloating(WindowId(9), true)
        s.world.setFocus(WindowId(1))
        s.world.setFocus(WindowId(2))
        #expect(s.hoistBindings().first { $0.window == WindowId(9) }?.state == .covered)
        let opened = Self.opened(s)
        #expect(opened.hoistBindings().isEmpty)
        let (closed, fx) = Self.command(opened, .toggleDrawer(Self.music))
        let settled = EngineFix.settle(closed, fx)
        #expect(settled.hoistBindings().contains { $0.window == WindowId(9) })
    }

    @Test func itsWindowsAreHolesInTheVeilAndTheBackdropIsTheStronger() {
        var config = Self.config()
        config.unfocusedOpacity = 0.9
        config.drawers.backdropOpacity = 0.6
        let s = Self.opened(Self.world(config))
        let veils = s.scrimBindings()[Self.monitor] ?? []
        #expect(!veils.contains { $0.window == WindowId(3) })
        #expect(Set(veils.map(\.window)) == [WindowId(1), WindowId(2)])
        #expect(veils.allSatisfy { abs($0.veil - 0.4) < 1e-9 })

        let (closed, fx) = Self.command(s, .toggleDrawer(Self.music))
        let settled = EngineFix.settle(closed, fx)
        let after = settled.scrimBindings()[Self.monitor] ?? []
        #expect(after.allSatisfy { abs($0.veil - 0.1) < 1e-9 })
    }

    /// The base is filmed without emira's own windows, veils included, so a veiled window left in it
    /// would show solid until the cover came down.
    @Test func veiledWindowsStandInForTheCover() {
        var config = Self.config()
        config.unfocusedOpacity = 0.5
        let s = Self.world(config)
        let (opened, fx) = Self.command(s, .toggleDrawer(Self.music))
        #expect(Set(EngineFix.capturedIds(in: fx)) == [WindowId(1), WindowId(2), WindowId(3)])
        let settled = EngineFix.settle(opened, fx)
        let (_, cfx) = Self.command(settled, .toggleDrawer(Self.music))
        #expect(Set(EngineFix.capturedIds(in: cfx)) == [WindowId(1), WindowId(2), WindowId(3)])
        // With nothing veiled, only the drawer's window is filmed.
        let (_, plain) = Self.command(Self.world(), .toggleDrawer(Self.music))
        #expect(EngineFix.capturedIds(in: plain) == [WindowId(3)])
    }

    @Test func aBackdropAloneVeilsOnlyWhileADrawerIsOpen() {
        var config = Self.config()
        config.drawers.backdropOpacity = 0.5
        let s = Self.world(config)
        #expect(s.scrimBindings().isEmpty)
        #expect(!(Self.opened(s).scrimBindings()[Self.monitor] ?? []).isEmpty)
    }

    // The hand and the app

    @Test func aHandResizeSnapsBackAndADragIsReverted() {
        let s = Self.opened()
        var (after, _) = Self.reduce(s, .dragBegan)
        let dragged = Rect(x: 150, y: 120, width: 600, height: 500)
        (after, _) = Self.reduce(after, .windowFrameChanged(WindowId(3), dragged))
        (after, _) = Self.reduce(after, .dragReleased)
        let (ended, fx) = Self.reduce(after, .dragEnded)
        #expect(EngineFix.placement(of: WindowId(3), in: fx) == Self.rect)
        #expect(ended.openDrawer?.name == Self.music)
    }

    @Test func anAppResizingItselfIsPutBack() {
        var (s, _) = Self.reduce(Self.opened(), .windowFrameChanged(WindowId(3),
                                                                    Rect(x: 100, y: 80, width: 500, height: 400)))
        let fx: [Effect]
        (s, fx) = Self.reduce(s, .windowSelfPlaced(WindowId(3)))
        #expect(EngineFix.placement(of: WindowId(3), in: fx) == Self.rect)
    }

    @Test func aSizeTheAppRefusesIsCentredOnTheDrawer() {
        let s = Self.opened()
        let actual = Rect(x: 100, y: 80, width: 900, height: 700)
        let (after, fx) = Self.reduce(s, .placementCorrected(WindowId(3), requested: Self.rect,
                                                             actual: actual))
        // Centred on the drawer and kept on the display: wider than the drawer, it hugs the edges.
        let centred = Rect(x: 50, y: 50, width: 900, height: 700)
        #expect(EngineFix.placement(of: WindowId(3), in: fx) == centred)
        let landed = Self.reduce(EngineFix.settle(after, fx), .axLanded(WindowId(3))).0
        // Asked once: the next pass leaves it.
        let (_, again) = Self.reduce(landed, .windowSelfPlaced(WindowId(3)))
        #expect(EngineFix.placement(of: WindowId(3), in: again) == nil)
    }

    @Test func theQuitCascadeIncludesDrawerWindows() {
        let effects = Self.world().cascadeEffects()
        #expect(effects.contains { if case .setFrame(WindowId(3), _) = $0 { true } else { false } })
    }

    @Test func aPointerWarpWaitsForThePictureToArrive() {
        var config = Self.config()
        config.pointerFollowsFocus = .force
        let (opened, fx) = Self.command(Self.world(config), .toggleDrawer(Self.music))
        #expect(!fx.contains { if case .warpPointer = $0 { true } else { false } })
        let (_, all) = EngineFix.settleRecording(opened, fx)
        let warp = all.compactMap { if case .warpPointer(let rect) = $0 { rect } else { nil } }.last
        #expect(warp.map { EngineFix.approx($0, Self.rect) } == true)
    }
}

/// With one display attached every multi-display failure is silent, so these are the only check.
@Suite struct DrawerDisplayTests {

    static let left = MonitorId(1), right = MonitorId(2)
    static let leftFrame = Rect(x: 0, y: 0, width: 1000, height: 800)
    static let rightFrame = Rect(x: 1000, y: 0, width: 1000, height: 800)
    static let infos = [MonitorInfo(id: left, frame: leftFrame, isMain: true),
                        MonitorInfo(id: right, frame: rightFrame)]

    /// A window on each display and Spotify in its drawer; focus and the acting display on the left.
    static func desktop() -> State {
        var s = State(config: EngineDrawerTests.config())
        (s, _) = Engine.reduce(s, .screensChanged(infos))
        s = EngineFix.run(s, [.windowCreated(EngineFix.snapshot(1))]).0
        s = MonitorCommandTests.run(s, .focusMonitor(.direction(.right)))
        s = EngineFix.run(s, [.windowCreated(EngineFix.snapshot(2, frame: Rect(x: 1300, y: 300, width: 200,
                                                                              height: 200)))]).0
        s = MonitorCommandTests.run(s, .focusMonitor(.direction(.left)))
        s = EngineFix.run(s, [.windowCreated(EngineFix.snapshot(3, bundle: EngineDrawerTests.spotify,
                                                                 wasAlreadyOpen: true))]).0
        return EngineFix.settle(s)
    }

    @Test func itOpensOnTheActingDisplay() {
        let s = EngineDrawerTests.opened(Self.desktop())
        #expect(s.openDrawer?.monitor == Self.left)
        #expect(Self.leftFrame.contains(s.world.windows[WindowId(3)]!.frame.center))
    }

    @Test func moveToMonitorCarriesTheOpenDrawerAcrossAndKeepsItADrawer() {
        let s = EngineDrawerTests.opened(Self.desktop())
        let (moved, fx) = Engine.reduce(s, .command(.moveToMonitor(.direction(.right))))
        #expect(moved.openDrawer?.monitor == Self.right)
        #expect(moved.openDrawer?.returnFocus == WindowId(1))
        #expect(moved.world.drawers[EngineDrawerTests.music] == WindowId(3))
        // Both covers draw the one journey: the display it leaves and the one it reaches.
        #expect(moved.motion.transition(of: Self.left)?.windows.contains(WindowId(3)) == true)
        #expect(moved.motion.transition(of: Self.right)?.windows.contains(WindowId(3)) == true)
        let settled = EngineFix.settle(moved, fx)
        let frame = settled.world.windows[WindowId(3)]!.frame
        #expect(EngineFix.approx(frame, Rect(x: 1100, y: 80, width: 800, height: 640)))
        #expect(settled.world.focusedWindow == WindowId(3))
    }

    /// Onto the strip it stands over, not the display it took focus from.
    @Test func focusingTheWorkspaceUnderItStaysOnItsDisplay() {
        let s = EngineDrawerTests.opened(Self.desktop())
        let (carried, fx) = Engine.reduce(s, .command(.moveToMonitor(.direction(.right))))
        let moved = EngineFix.settle(carried, fx)
        let under = moved.monitors.shown(on: Self.right)!
        let (closed, _) = Engine.reduce(moved, .command(.focusWorkspace(.name(under))))
        #expect(closed.openDrawer == nil)
        #expect(closed.monitors.focused == Self.right)
        #expect(closed.world.focusedWindow == WindowId(2))
    }

    @Test func aDropOnTheOtherDisplayMovesTheDrawer() {
        let s = EngineDrawerTests.opened(Self.desktop())
        var (after, _) = Engine.reduce(s, .dragBegan)
        (after, _) = Engine.reduce(after, .windowFrameChanged(WindowId(3),
                                                              Rect(x: 1150, y: 100, width: 800, height: 640)))
        (after, _) = Engine.reduce(after, .dragReleased)
        let (dropped, fx) = Engine.reduce(after, .dragEnded)
        #expect(dropped.openDrawer?.monitor == Self.right)
        let settled = EngineFix.settle(dropped, fx)
        #expect(EngineFix.approx(settled.world.windows[WindowId(3)]!.frame,
                                 Rect(x: 1100, y: 80, width: 800, height: 640)))
    }

    @Test func focusCrossingToTheOtherDisplayClosesIt() {
        var config = EngineDrawerTests.config()
        config.focusFollowsPointer = true
        var s = Self.desktop()
        (s, _) = Engine.reduce(s, .configChanged(config))
        s = EngineDrawerTests.opened(s)
        let (after, _) = Engine.reduce(s, .pointerEntered(WindowId(2)))
        #expect(after.openDrawer == nil)
        #expect(after.world.focusedWindow == WindowId(2))
    }

    @Test func aClosedDrawersWindowIsSizedForTheActingDisplay() {
        let wide = MonitorInfo(id: Self.right, frame: Rect(x: 1000, y: 0, width: 1600, height: 1000))
        var s = Self.desktop()
        (s, _) = Engine.reduce(s, .screensChanged([Self.infos[0], wide]))
        s = EngineFix.settle(s)
        #expect(s.world.parkedSlots[WindowId(3)]?.size == Size(width: 800, height: 640))
        s = MonitorCommandTests.run(s, .focusMonitor(.direction(.right)))
        s = EngineFix.settle(s)
        #expect(s.world.parkedSlots[WindowId(3)]?.size == Size(width: 1280, height: 800))
    }

    @Test func itsDisplayLeavingClosesItWithoutAFocusReturn() {
        let s = EngineDrawerTests.opened(Self.desktop())
        let (after, fx) = Engine.reduce(s, .screensChanged([Self.infos[1]]))
        #expect(after.openDrawer == nil)
        #expect(after.world.drawers[EngineDrawerTests.music] == WindowId(3))
        let settled = EngineFix.settle(after, fx)
        #expect(settled.world.parkedSlots[WindowId(3)] != nil)
    }
}
