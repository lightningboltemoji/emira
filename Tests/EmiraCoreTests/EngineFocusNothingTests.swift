import Foundation
import Testing
@testable import EmiraCore

@Suite struct EngineFocusNothingTests {

    private let display = MonitorId(1)
    private let empty = WorkspaceName("2")!

    private func world(_ count: UInt64) -> State {
        EngineFix.world(count, config: EngineFix.halfWidthSnap)
    }

    private func focusWorkspace(_ name: WorkspaceName) -> Event {
        .command(.focusWorkspace(.name(name)))
    }

    private func nothing(in fx: [Effect]) -> [MonitorId] {
        fx.compactMap { if case .focusNothing(let monitor) = $0 { return monitor } else { return nil } }
    }

    @Test func aSwitchToAnEmptyWorkspaceTakesTheKeyboardOffTheWindowItLeft() {
        let (after, fx) = EngineFix.run(world(2), [focusWorkspace(empty)])
        #expect(after.world.focusedWindow == nil)
        #expect(nothing(in: fx) == [display])
    }

    @Test func sendingTheLastWindowAwayTakesTheKeyboardOffIt() {
        let (after, fx) = EngineFix.run(world(1), [.command(.moveToWorkspace(.name(empty)))])
        #expect(after.world.focusedWindow == nil)
        #expect(nothing(in: fx) == [display])
    }

    @Test func fromNothingToNothingAsksForNothingAgain() {
        let s = EngineFix.run(world(1), [focusWorkspace(empty)]).0
        let (_, fx) = EngineFix.run(s, [focusWorkspace(WorkspaceName("3")!)])
        #expect(nothing(in: fx).isEmpty)
    }

    @Test func aSwitchOntoAWindowFocusesThatWindowInstead() {
        let s = EngineFix.run(world(1), [focusWorkspace(empty)]).0
        let (_, fx) = EngineFix.run(s, [focusWorkspace(.first)])
        #expect(nothing(in: fx).isEmpty)
        #expect(fx.contains(.focus(WindowId(1))))
    }

    @Test func aDepartureLeavesTheKeyboardToMacOS() {
        for departure in [Event.windowDestroyed(WindowId(1)), .windowMinimized(WindowId(1))] {
            let (after, fx) = EngineFix.run(world(1), [departure])
            #expect(after.world.focusedWindow == nil)
            #expect(nothing(in: fx).isEmpty, "\(departure) sent \(fx)")
        }
    }

    /// Focus on nothing is focus on something emira doesn't manage, such as Spotlight.
    @Test func aReportOfNothingIsNotAnsweredWithNothing() {
        let (after, fx) = Engine.reduce(world(1), .focusChanged(nil, origin: .system))
        #expect(after.world.focusedWindow == nil)
        #expect(nothing(in: fx).isEmpty)
    }
}
