import Foundation
import Testing
@testable import EmiraCore

@Suite struct MonitorsTests {

    private let m1 = MonitorId(1), m2 = MonitorId(2), m3 = MonitorId(3)
    private let a = WorkspaceName.first, b = WorkspaceName("3")!, c = WorkspaceName("z")!

    private func info(_ id: MonitorId, x: Double = 0) -> MonitorInfo {
        MonitorInfo(id: id, frame: Rect(x: x, y: 0, width: 1000, height: 800))
    }

    // Before any display exists

    /// Every verb reads `shown` through `State.layout`, so a `nil` here would be a crash at boot.
    @Test func theLaunchStateShowsTheFirstAddressWithNoDisplayAttached() {
        let monitors = Monitors()
        #expect(monitors.focused == nil)
        #expect(monitors.ids.isEmpty)
        #expect(monitors.shown == .first)
        #expect(monitors.owned == [.first])
        #expect(monitors.shownWorkspaces == [.first])
    }

    @Test func aSwitchWithNoDisplayIsRememberedAndThenAdopted() {
        var monitors = Monitors()
        monitors.show(b, on: nil)
        #expect(monitors.shown == b)

        monitors.reconcile(materialized: [a, b], infos: [info(m1)])
        #expect(monitors.focused == m1)
        #expect(monitors.shown == b)                    // the arrival adopted what was on screen
        #expect(monitors.owned(of: m1) == [a, b])       // …and everything that had been assembled
    }

    // One display

    @Test func theFirstDisplayOwnsEveryMaterializedAddress() {
        var monitors = Monitors()
        monitors.reconcile(materialized: [a, b, c], infos: [info(m1)])
        #expect(monitors.owned(of: m1) == [a, b, c])
        #expect(monitors.monitor(of: c) == m1)
        #expect(monitors.shown == a)
    }

    @Test func anAddressMaterializedElsewhereIsClaimedByTheActingMonitor() {
        var monitors = Monitors()
        monitors.reconcile(materialized: [a], infos: [info(m1)])
        #expect(monitors.monitor(of: c) == nil)
        monitors.reconcile(materialized: [a, c], infos: [info(m1)])
        #expect(monitors.monitor(of: c) == m1)
    }

    @Test func showingAnAddressClaimsIt() {
        var monitors = Monitors()
        monitors.reconcile(materialized: [a], infos: [info(m1), info(m2, x: 1000)])
        let elsewhere = monitors.shown(on: m2)!
        #expect(monitors.monitor(of: elsewhere) == m2)

        monitors.show(elsewhere, on: m1)
        #expect(monitors.shown(on: m1) == elsewhere)
        #expect(monitors.monitor(of: elsewhere) == m1)          // taken from m2…
        #expect(!monitors.owned(of: m2).contains(elsewhere))
        // …and m2, having lost what it was showing, took something it can have instead.
        #expect(monitors.owned(of: m2).contains(monitors.shown(on: m2)!))
    }

    // Two displays

    @Test func anArrivingDisplayTakesAnAddressNobodyElseHolds() {
        var monitors = Monitors()
        monitors.reconcile(materialized: [a, b], infos: [info(m1)])
        monitors.reconcile(materialized: [a, b], infos: [info(m1), info(m2, x: 1000)])

        #expect(monitors.shown(on: m1) == a)                    // undisturbed
        #expect(monitors.shown(on: m2) != a)
        #expect(monitors.shown(on: m2) != monitors.shown(on: m1))
        #expect(monitors.focused == m1)                         // focus does not follow a new display
    }

    @Test func ownershipIsDisjointAcrossDisplays() {
        var monitors = Monitors()
        let names = [a, b, c, WorkspaceName("5")!, WorkspaceName("g")!]
        monitors.reconcile(materialized: names, infos: [info(m1), info(m2, x: 1000), info(m3, x: 2000)])
        monitors.show(c, on: m2)
        monitors.show(b, on: m3)
        monitors.show(names[3], on: m2)

        let all = monitors.ids.flatMap { monitors.owned(of: $0) }
        #expect(Set(all).count == all.count)
        for name in names { #expect(monitors.monitor(of: name) != nil, "\(name) is orphaned") }
    }

    /// The acting monitor accumulates every address it shows, so the unassigned set runs out long before
    /// the address space does.
    @Test func aDisplayLeftWithNothingTakesAnAddressNobodyIsLookingAt() {
        var monitors = Monitors()
        monitors.reconcile(materialized: [a], infos: [info(m1), info(m2, x: 1000)])
        monitors.focus(m1)
        for name in WorkspaceName.all { monitors.show(name, on: m1) }

        let stranded = monitors.record(m2)!
        #expect(stranded.owned.contains(stranded.shown))            // shown inside owned, even starved
        #expect(stranded.shown != monitors.shown(on: m1))
        // Taken from m1's back catalogue, not from what m1 is showing.
        #expect(!monitors.owned(of: m1).contains(stranded.shown))
    }

    /// `placementOrder(shown:)` is handed this, and the acting monitor first keeps the strip the user is
    /// looking at out of the high park ordinals.
    @Test func shownWorkspacesPutsTheActingMonitorFirst() {
        var monitors = Monitors()
        monitors.reconcile(materialized: [a, b], infos: [info(m1), info(m2, x: 1000)])
        #expect(monitors.shownWorkspaces.first == monitors.shown(on: m1))

        monitors.focus(m2)
        #expect(monitors.focused == m2)
        #expect(monitors.shownWorkspaces.first == monitors.shown(on: m2))
        #expect(Set(monitors.shownWorkspaces) == Set([m1, m2].compactMap { monitors.shown(on: $0) }))
    }

    @Test func focusingADisplayThatIsNotAttachedIsANoOp() {
        var monitors = Monitors()
        monitors.reconcile(materialized: [a], infos: [info(m1)])
        monitors.focus(m3)
        #expect(monitors.focused == m1)
    }

    // Departure — the assignments a lid close has to survive

    @Test func aDepartingDisplaysWorkspacesAreAdoptedByTheFirstSurvivor() {
        var monitors = Monitors()
        monitors.reconcile(materialized: [a, b, c], infos: [info(m1), info(m2, x: 1000)])
        monitors.show(c, on: m2)
        #expect(monitors.monitor(of: c) == m2)

        monitors.reconcile(materialized: [a, b, c], infos: [info(m1)])
        #expect(monitors.ids == [m1])
        #expect(monitors.monitor(of: c) == m1)
        #expect(monitors.owned(of: m1) == [a, b, c])
    }

    @Test func focusMovesToASurvivorWhenTheFocusedDisplayLeaves() {
        var monitors = Monitors()
        monitors.reconcile(materialized: [a, b], infos: [info(m1), info(m2, x: 1000)])
        monitors.focus(m2)
        monitors.reconcile(materialized: [a, b], infos: [info(m1)])
        #expect(monitors.focused == m1)
        #expect(monitors.shown == monitors.shown(on: m1))
    }

    @Test func theLastDisplayLeavingKeepsTheDesktopAndAReturningOneReclaimsIt() {
        var monitors = Monitors()
        monitors.reconcile(materialized: [a, b, c], infos: [info(m1)])
        monitors.show(b, on: m1)

        monitors.reconcile(materialized: [a, b, c], infos: [])
        #expect(monitors.focused == nil)
        #expect(monitors.ids.isEmpty)
        #expect(monitors.shown == b)                    // still looking at what we were looking at
        #expect(monitors.owned == [a, b, c])

        monitors.reconcile(materialized: [a, b, c], infos: [info(m1)])
        #expect(monitors.focused == m1)
        #expect(monitors.shown == b)
        #expect(monitors.owned(of: m1) == [a, b, c])
    }

    // Hot-plug — the assignments a replug has to survive

    /// `m1` holds `a`; `m2` holds `b`, `c` and the address it was handed on arrival, showing `c`. Every
    /// address stays materialized, so no reclaim test can pass or fail on `reconcile`'s pruning.
    private func splitDesktop() -> (monitors: Monitors, live: [WorkspaceName]) {
        var monitors = Monitors()
        monitors.reconcile(materialized: [a, b, c], infos: [info(m1), info(m2, x: 1000)])
        let live = ([a, b, c] + [monitors.shown(on: m2)!]).sorted()
        monitors.reconcile(materialized: live, infos: [info(m1), info(m2, x: 1000)])
        monitors.show(b, on: m2)
        monitors.show(c, on: m2)
        return (monitors, live)
    }

    @Test func aReturningDisplayReclaimsWhatItHeldBeforeItLeft() {
        var (monitors, live) = splitDesktop()
        let theirs = monitors.owned(of: m2)
        #expect(theirs.contains(b) && theirs.contains(c))

        monitors.reconcile(materialized: live, infos: [info(m1)])
        #expect(monitors.owned(of: m1) == live, "the survivor holds the whole desktop meanwhile")

        monitors.reconcile(materialized: live, infos: [info(m1), info(m2, x: 1000)])
        #expect(monitors.owned(of: m2) == theirs)
        #expect(monitors.shown(on: m2) == c, "…and shows what it was showing")
        #expect(monitors.owned(of: m1) == [a])
    }

    @Test func aDisplayDispossessedByAReturningOneFallsBack() {
        var (monitors, live) = splitDesktop()
        monitors.reconcile(materialized: live, infos: [info(m1)])
        monitors.show(c, on: m1)                        // the survivor takes over what m2 was showing

        monitors.reconcile(materialized: live, infos: [info(m1), info(m2, x: 1000)])
        #expect(monitors.shown(on: m2) == c)
        #expect(monitors.owned(of: m1).contains(monitors.shown(on: m1)!))
        #expect(monitors.shown(on: m1) != c)
    }

    @Test func anArrivingDisplayWithNoHistoryStillTakesOnlyWhatIsFree() {
        var (monitors, live) = splitDesktop()
        monitors.reconcile(materialized: live, infos: [info(m1)])

        monitors.reconcile(materialized: live, infos: [info(m1), info(m3, x: 1000)])
        #expect(monitors.owned(of: m1) == live)
        #expect(!monitors.owned(of: m3).contains(c))
        #expect(monitors.owned(of: m3).contains(monitors.shown(on: m3)!))
    }

    @Test func everyDisplayLeavingAndReturningRestoresTheSplit() {
        var (monitors, live) = splitDesktop()
        let before = (m1: monitors.owned(of: m1), m2: monitors.owned(of: m2))

        monitors.reconcile(materialized: live, infos: [])
        monitors.reconcile(materialized: live, infos: [info(m1), info(m2, x: 1000)])
        #expect(monitors.owned(of: m1) == before.m1)
        #expect(monitors.owned(of: m2) == before.m2)
    }

    /// Every display departing into zero also leaves a `detached` memory, so the reclaim has to give way
    /// to the adoption of `unattached`'s address, or that address never comes back.
    @Test func aLidCloseResumesOnWhicheverDisplayReturnsFirst() {
        var (monitors, live) = splitDesktop()
        monitors.focus(m2)
        let watching = monitors.shown(on: m2)!
        #expect(monitors.shown(on: m1) != watching)

        monitors.reconcile(materialized: live, infos: [])
        #expect(monitors.shown == watching, "the desktop keeps the focused display's address")

        // Only the *other* display comes back.
        monitors.reconcile(materialized: live, infos: [info(m1)])
        #expect(monitors.shown(on: m1) == watching)
    }

    @Test func theDisplayThatOwnsTheResumedAddressTakesItBack() {
        var (monitors, live) = splitDesktop()
        monitors.focus(m2)
        let watching = monitors.shown(on: m2)!

        monitors.reconcile(materialized: live, infos: [])
        monitors.reconcile(materialized: live, infos: [info(m1), info(m2, x: 1000)])
        #expect(monitors.shown(on: m2) == watching)
        #expect(monitors.shown(on: m1) != watching, "and the adopter fell back to one it can have")
        #expect(monitors.owned(of: m1).contains(monitors.shown(on: m1)!))
    }

    @Test func addressesWithNoStripAreDroppedButNeverTheShownOne() {
        var monitors = Monitors()
        monitors.reconcile(materialized: [a, b, c], infos: [info(m1)])
        monitors.show(c, on: m1)
        monitors.reconcile(materialized: [a], infos: [info(m1)])
        #expect(monitors.owned(of: m1) == [a, c])
        #expect(monitors.shown == c)
    }

    @Test func theContainerRoundTripsThroughCodable() throws {
        var monitors = Monitors()
        monitors.reconcile(materialized: [a, b, c], infos: [info(m1), info(m2, x: 1000)])
        monitors.show(c, on: m2)
        monitors.focus(m2)

        let back = try JSONDecoder().decode(Monitors.self, from: try JSONEncoder().encode(monitors))
        #expect(back == monitors)
        #expect(back.focused == m2)
        #expect(back.shown == c)
    }
}

@Suite struct StateMonitorFoldTests {

    private let m1 = MonitorId(1)

    @Test func theFoldGivesTheDesktopMetricsAndAnActingMonitor() {
        var s = State()
        #expect(s.metrics() == nil)
        s.setMonitors([MonitorInfo(id: m1, frame: Rect(x: 0, y: 0, width: 1000, height: 800),
                                   struts: EdgeInsets(top: 25, left: 0, bottom: 0, right: 0))])
        #expect(s.monitors.focused == m1)
        #expect(s.metrics()?.workingArea == Rect(x: 0, y: 25, width: 1000, height: 775))
        #expect(s.metrics(of: m1)?.workingArea == s.metrics()?.workingArea)
        #expect(s.metrics(of: MonitorId(99)) == nil)
    }

    @Test func eachDisplayIsInsetByItsOwnStruts() {
        var s = State()
        s.setMonitors([
            MonitorInfo(id: m1, frame: Rect(x: 0, y: 0, width: 1000, height: 800),
                        struts: EdgeInsets(top: 25, left: 0, bottom: 0, right: 0)),
            MonitorInfo(id: MonitorId(2), frame: Rect(x: 1000, y: 0, width: 800, height: 600),
                        struts: EdgeInsets(top: 0, left: 0, bottom: 70, right: 0)),
        ])
        #expect(s.metrics(of: m1)?.workingArea == Rect(x: 0, y: 25, width: 1000, height: 775))
        #expect(s.metrics(of: MonitorId(2))?.workingArea == Rect(x: 1000, y: 0, width: 800, height: 530))
    }

    @Test func everyShownAddressIsMaterializedByTheFold() {
        var s = State()
        s.setMonitors([MonitorInfo(id: m1, frame: Rect(x: 0, y: 0, width: 1000, height: 800)),
                       MonitorInfo(id: MonitorId(2), frame: Rect(x: 1000, y: 0, width: 800, height: 600))])
        for name in s.monitors.shownWorkspaces {
            #expect(s.workspaces.materialized.contains(name), "\(name) is shown with no strip")
        }
    }

    @Test func aClaimThatReHomesAnotherDisplayMaterializesWhatThatDisplayFallsTo() {
        var s = State()
        s.setMonitors([MonitorInfo(id: m1, frame: Rect(x: 0, y: 0, width: 1000, height: 800)),
                       MonitorInfo(id: MonitorId(2), frame: Rect(x: 1000, y: 0, width: 800, height: 600))])
        // Take what the second display is showing, which is the only way to force it off an address.
        let contested = s.monitors.shown(on: MonitorId(2))!
        s.show(contested)

        let fallback = s.monitors.shown(on: MonitorId(2))!
        #expect(fallback != contested)
        #expect(s.workspaces.materialized.contains(fallback), "\(fallback) is shown with no strip")
        // A shown name with no strip would be a hole in the park run and the placement walk.
        let order = s.workspaces.placementOrder(shown: s.monitors.shownWorkspaces)
        #expect(order.allSatisfy { s.workspaces.materialized.contains($0) })
    }

    /// Held at the edit rather than repaired at the next display change, so `monitor(of:)` is total over
    /// every address a window is on.
    @Test func aWindowSentToAnUnseenAddressGivesThatAddressAHome() {
        var s = EngineFix.world(2)
        let elsewhere = WorkspaceName("5")!
        let (after, fx) = Engine.reduce(s, .command(.moveToWorkspace(.name(elsewhere))))
        s = EngineFix.settle(after, fx)

        #expect(s.workspaces.materialized.contains(elsewhere))
        #expect(s.monitors.monitor(of: elsewhere) == s.monitors.focused)
        for name in s.workspaces.materialized {
            #expect(s.monitors.monitor(of: name) != nil, "\(name) has a strip and no display")
        }
    }

    @Test func aRuleAssignedWorkspaceIsAssignedToADisplayToo() {
        let config = Config(transitionMode: .off,
                            windowRules: [WindowRule(appId: "com.test.app",
                                                     workspace: WorkspaceName("7")!)])
        var s = EngineFix.booted(config: config)
        let (after, fx) = Engine.reduce(s, .windowCreated(EngineFix.snapshot(1)))
        s = EngineFix.settle(after, fx)

        #expect(s.workspaces.workspace(of: WindowId(1)) == WorkspaceName("7")!)
        #expect(s.monitors.monitor(of: WorkspaceName("7")!) == s.monitors.focused)
    }
}
