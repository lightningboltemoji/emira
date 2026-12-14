import Foundation
import Testing
@testable import EmiraCore

// `Pinch` on its own: the schedule of presences, the scale's floor and pop, when it is done, and how a
// switch landing on a pinch already in flight carries it on.

@Suite struct PinchTests {

    private let one = WorkspaceName("1")!, two = WorkspaceName("2")!, three = WorkspaceName("3")!
    private let width = 1600.0
    private let frame = 1.0 / 120

    private func pinch(_ from: WorkspaceName, _ to: WorkspaceName, interrupting previous: Pinch? = nil,
                       movers: Set<WindowId> = []) -> Pinch {
        Pinch(from: from, to: to, movers: movers, width: width, interrupting: previous)
    }

    /// Run `p` for `seconds`, recording every frame's presence of each of `names`.
    private func run(_ p: inout Pinch, for seconds: Double,
                     watching names: [WorkspaceName]) -> [[Double]] {
        var samples: [[Double]] = []
        for _ in 0..<Int((seconds / frame).rounded()) {
            p.advance(by: frame)
            samples.append(names.map(p.presence(of:)))
        }
        return samples
    }

    /// **The two workspaces are never on screen together**: the one being left is gone before the one
    /// arriving begins.
    @Test func neverBothWorkspacesAtOnce() {
        var p = pinch(one, two)
        #expect(p.presence(of: one) == 1)
        #expect(p.presence(of: two) == 0)
        for sample in run(&p, for: 1, watching: [one, two]) {
            #expect(sample[0] == 0 || sample[1] == 0, "both on screen: \(sample)")
        }
        #expect(p.presence(of: one) == 0)
        #expect(p.presence(of: two) == 1)
    }

    /// Down to the floor — 80 points in from each side edge — then back to exactly full size.
    @Test func theScaleDipsToItsFloorThenPopsBackPastAndSettles() {
        var p = pinch(one, two)
        let floor = 1 - 2 * Pinch.inset / width
        var lowest = 1.0, highest = 0.0
        var popped = false
        for _ in 0..<240 {
            p.advance(by: frame)
            lowest = min(lowest, p.scale.current)
            if p.scale.current < 0.99 { popped = true }
            if popped { highest = max(highest, p.scale.current) }
        }
        #expect(lowest >= floor - 1e-6)
        #expect(lowest < 1 - 0.5 * (1 - floor), "it never got near its floor")
        #expect(highest > 1, "the pop never overshot")
        #expect(p.isSettled)
        #expect(abs(p.scale.current - 1) * width / 2 <= 0.5)
    }

    /// Not done while either fade or the pop is still running, whatever the scale reads in passing.
    @Test func itIsNotSettledUntilTheFadesAndThePopAreOver() {
        var p = pinch(one, two)
        p.advance(by: Pinch.popAt / 2)
        #expect(!p.isSettled)
        p.advance(by: Pinch.popAt)
        #expect(!p.isSettled)
        for _ in 0..<240 { p.advance(by: frame) }
        #expect(p.isSettled)
    }

    /// **A switch landing mid-pinch never jumps**: every workspace carries on from the presence it has,
    /// at every point a second switch could land — on to a third workspace, or straight back.
    @Test func aSecondSwitchCarriesEveryPresenceOn() {
        for landing in stride(from: 0.02, through: 0.30, by: 0.02) {
            for back in [true, false] {
                var first = pinch(one, two)
                for _ in 0..<Int((landing / frame).rounded()) { first.advance(by: frame) }
                let next = back ? one : three
                let second = pinch(two, next, interrupting: first)
                for name in [one, two, three] {
                    #expect(abs(second.presence(of: name) - first.presence(of: name)) < 1e-9,
                            "\(name) jumped at \(landing) s going \(back ? "back" : "on")")
                }
            }
        }
    }

    /// …and once it has run its course, the workspace switched to is all there is.
    @Test func aSecondSwitchEndsOnItsOwnWorkspaceAlone() {
        for back in [true, false] {
            var first = pinch(one, two)
            for _ in 0..<Int((0.2 / frame).rounded()) { first.advance(by: frame) }
            let next = back ? one : three
            var second = pinch(two, next, interrupting: first)
            for _ in 0..<240 { second.advance(by: frame) }
            #expect(second.presence(of: next) == 1)
            for name in [one, two, three] where name != next {
                #expect(second.presence(of: name) == 0, "\(name) is still showing")
            }
            #expect(second.isSettled)
        }
    }

    /// The scale is handed over moving: position and speed both carry, and only the aim changes.
    @Test func aSecondSwitchCarriesTheScaleItFinds() {
        var first = pinch(one, two)
        for _ in 0..<Int((0.25 / frame).rounded()) { first.advance(by: frame) }
        let second = pinch(two, three, interrupting: first)
        #expect(second.scale.current == first.scale.current)
        #expect(second.scale.velocity == first.scale.velocity)
        #expect(second.scale.target < 1)
    }

    /// A window the edit carried across is drawn whole — it is moving, not dissolving.
    @Test func moversAreNamedForTheCoverToDrawWhole() {
        let p = pinch(one, two, movers: [WindowId(7)])
        #expect(p.movers == [WindowId(7)])
    }
}
