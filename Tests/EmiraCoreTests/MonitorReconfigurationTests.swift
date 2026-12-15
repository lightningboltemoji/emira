import Foundation
import Testing
@testable import EmiraCore

@Suite struct MonitorReconfigurationTests {

    private let laptop = MonitorId(1), studio = MonitorId(2), third = MonitorId(3)
    private let one = WorkspaceName.first

    private func info(_ id: MonitorId, x: Double = 0, main: Bool = false) -> MonitorInfo {
        MonitorInfo(id: id, frame: Rect(x: x, y: 0, width: 1000, height: 800), isMain: main)
    }

    private func laptopOnly(_ count: UInt64 = 2) -> State {
        var s = State(config: Config(transitionMode: .off))
        (s, _) = Engine.reduce(s, .screensChanged([info(laptop, main: true)]))
        for raw in 1...max(count, 1) where count > 0 {
            let (next, fx) = Engine.reduce(s, .windowCreated(EngineFix.snapshot(raw)))
            s = EngineFix.settle(next, fx)
        }
        return s
    }

    private func report(_ s: State, _ infos: [MonitorInfo]) -> State {
        let (next, fx) = Engine.reduce(s, .screensChanged(infos))
        return EngineFix.settle(next, fx)
    }

    private func focusIsVisible(_ s: State) -> Bool {
        guard let focused = s.world.focusedWindow else { return true }
        return s.monitors.shownWorkspaces.contains { s.workspaces[$0].columnIndex(ofWindow: focused) != nil }
    }

    // The main display carrying the workspace

    @Test func dockingAMainDisplayCarriesTheWorkspaceAndTheLidCloseKeepsIt() {
        var s = laptopOnly()
        #expect(s.monitors.shown == one)

        s = report(s, [info(studio, main: true), info(laptop, x: 1000)])
        #expect(s.monitors.shown(on: studio) == one, "the main display carries the workspace")
        #expect(s.monitors.focused == studio, "…and the acting monitor follows the role")
        #expect(s.monitors.shown(on: laptop) != one, "…and the laptop took what the studio had")
        #expect(focusIsVisible(s))

        s = report(s, [info(studio, main: true)])
        #expect(s.monitors.shown == one)
        #expect(focusIsVisible(s))
    }

    /// Keyed on main moving, not on arrival, or plugging in a reference monitor would drag the strip
    /// onto it.
    @Test func aDisplayArrivingWithoutTheRoleChangesNothing() {
        var s = laptopOnly()
        s = report(s, [info(laptop, main: true), info(studio, x: 1000)])

        #expect(s.monitors.shown(on: laptop) == one, "undisturbed")
        #expect(s.monitors.focused == laptop, "focus does not follow a new display")
        #expect(s.monitors.shown(on: studio) != one)
    }

    @Test func theRoleMovingElsewhereLeavesAUserWorkingOnAThirdDisplayAlone() {
        var s = laptopOnly()
        s = report(s, [info(laptop, main: true), info(studio, x: 1000), info(third, x: 2000)])
        let (moved, fx) = Engine.reduce(s, .command(.focusMonitor(.index(3))))
        s = EngineFix.settle(moved, fx)
        let working = s.monitors.shown
        #expect(s.monitors.focused == third)

        // The role moves laptop → studio; the user is on neither.
        s = report(s, [info(laptop, x: 0), info(studio, x: 1000, main: true), info(third, x: 2000)])
        #expect(s.monitors.focused == third, "the user stays where they were")
        #expect(s.monitors.shown(on: third) == working)
    }

    @Test func draggingTheMenuBarBetweenAttachedDisplaysTradesTheirAddresses() {
        var s = laptopOnly()
        s = report(s, [info(laptop, main: true), info(studio, x: 1000)])
        let here = s.monitors.shown(on: laptop)!
        let there = s.monitors.shown(on: studio)!

        s = report(s, [info(laptop), info(studio, x: 1000, main: true)])
        #expect(s.monitors.shown(on: studio) == here)
        #expect(s.monitors.shown(on: laptop) == there, "a trade, not a fallback")
        #expect(s.monitors.focused == studio)
    }

    @Test func theTradeClaimsNoThirdAddress() {
        var s = laptopOnly()
        s = report(s, [info(studio, main: true), info(laptop, x: 1000)])

        let owned = s.monitors.ids.flatMap { s.monitors.owned(of: $0) }
        #expect(Set(owned).count == owned.count, "ownership stays disjoint")
        #expect(owned.count == 2, "one address per display, and no spare: \(owned)")
    }

    /// macOS repeats a reconfiguration report two or three times as a display settles, the last of them
    /// seconds late.
    @Test func repeatedReportsAreIdempotent() {
        var s = laptopOnly()
        let docked = [info(studio, main: true), info(laptop, x: 1000)]
        s = report(s, docked)
        let after = (s.monitors.focused, s.monitors.shown,
                     s.monitors.shown(on: studio), s.monitors.shown(on: laptop))

        for _ in 0..<3 { s = report(s, docked) }
        #expect(s.monitors.focused == after.0)
        #expect(s.monitors.shown == after.1)
        #expect(s.monitors.shown(on: studio) == after.2)
        #expect(s.monitors.shown(on: laptop) == after.3)
    }

    // Focus is never left on a strip nobody is showing

    /// Main doesn't move, so only the reveal keeps the strip from being re-homed onto the survivor and
    /// parked.
    @Test func unpluggingANonMainDisplayYouAreWorkingOnBringsTheStripWithIt() {
        var s = laptopOnly()
        s = report(s, [info(laptop, main: true), info(studio, x: 1000)])
        let (moved, fx) = Engine.reduce(s, .command(.focusMonitor(.index(2))))
        s = EngineFix.settle(moved, fx)
        let (opened, fx2) = Engine.reduce(s, .windowCreated(EngineFix.snapshot(9)))
        s = EngineFix.settle(opened, fx2)
        let working = s.monitors.shown
        #expect(working != one)
        #expect(focusIsVisible(s))

        s = report(s, [info(laptop, main: true)])
        #expect(s.monitors.shown == working, "the strip the user was on comes with them")
        #expect(focusIsVisible(s), "focus is never left on something the user cannot see")
    }

    @Test func focusStaysVisibleAcrossADockAndUndockCycle() {
        var s = laptopOnly(3)
        let sequence: [[MonitorInfo]] = [
            [info(studio, main: true), info(laptop, x: 1000)],
            [info(studio, main: true)],
            [info(studio, main: true), info(laptop, x: 1000)],
            [info(laptop, main: true)],
            [info(laptop, main: true), info(studio, x: 1000)],
        ]
        for (step, infos) in sequence.enumerated() {
            s = report(s, infos)
            #expect(focusIsVisible(s), "step \(step) left focus on a window nobody is showing")
        }
    }

    /// While nothing is attached `Monitors.unattached` decides what's shown, and a reveal would
    /// overwrite it.
    @Test func aZeroDisplayReportLeavesTheUnattachedAddressAlone() {
        var s = laptopOnly()
        let watching = s.monitors.shown

        s = report(s, [])
        #expect(s.monitors.ids.isEmpty)
        #expect(s.monitors.shown == watching, "the desktop keeps what the user was looking at")

        s = report(s, [info(studio, main: true)])
        #expect(s.monitors.shown == watching, "…and whichever display returns shows it")
        #expect(focusIsVisible(s))
    }

    // The acting monitor and the focused window, kept in agreement

    @Test func focusFollowsMouseAcrossDisplaysMovesTheActingMonitor() {
        var s = State(config: Config(focusFollowsMouse: true, transitionMode: .off))
        (s, _) = Engine.reduce(s, .screensChanged([info(laptop, main: true), info(studio, x: 1000)]))
        let (first, fx) = Engine.reduce(s, .windowCreated(EngineFix.snapshot(1)))
        s = EngineFix.settle(first, fx)
        // A window on the studio's strip, reached by sending one there.
        let there = s.monitors.shown(on: studio)!
        let (sent, fx2) = Engine.reduce(s, .command(.moveToWorkspace(.name(there))))
        s = EngineFix.settle(sent, fx2)
        let (opened, fx3) = Engine.reduce(s, .windowCreated(EngineFix.snapshot(2)))
        s = EngineFix.settle(opened, fx3)
        #expect(s.monitors.focused == laptop)

        let far = try! #require(s.workspaces[there].allWindowIds.first)
        let (crossed, fx4) = Engine.reduce(s, .pointerEntered(far))
        s = EngineFix.settle(crossed, fx4)

        #expect(s.world.focusedWindow == far)
        #expect(s.monitors.focused == studio, "the acting monitor came with the pointer")
        #expect(s.monitors.shown == there)
    }
}

@Suite struct MonitorExchangeTests {

    private let a = MonitorId(1), b = MonitorId(2)
    private func info(_ id: MonitorId, x: Double = 0) -> MonitorInfo {
        MonitorInfo(id: id, frame: Rect(x: x, y: 0, width: 1000, height: 800))
    }

    @Test func exchangeTradesTwoDisplaysAddressesWithoutAFallback() {
        var monitors = Monitors()
        monitors.reconcile(materialized: [.first], infos: [info(a), info(b, x: 1000)])
        let (here, there) = (monitors.shown(on: a)!, monitors.shown(on: b)!)
        #expect(here != there)

        monitors.exchange(here, to: b, with: a)
        #expect(monitors.shown(on: b) == here)
        #expect(monitors.shown(on: a) == there)
        #expect(monitors.owned(of: b) == [here])
        #expect(monitors.owned(of: a) == [there], "no third address claimed on the way")
    }

    @Test func exchangeKeepsShownInsideOwned() {
        var monitors = Monitors()
        monitors.reconcile(materialized: [.first], infos: [info(a), info(b, x: 1000)])
        monitors.exchange(monitors.shown(on: a)!, to: b, with: a)
        for id in monitors.ids {
            #expect(monitors.owned(of: id).contains(monitors.shown(on: id)!))
        }
    }

    /// The departed-main case, which the caller answers with a plain `show`.
    @Test func exchangeWithADetachedDonorIsSilent() {
        var monitors = Monitors()
        monitors.reconcile(materialized: [.first], infos: [info(b)])
        let before = monitors.shown(on: b)
        monitors.exchange(WorkspaceName("7")!, to: b, with: a)
        #expect(monitors.shown(on: b) == before)
    }
}
