import Foundation
import Testing
@testable import EmiraCore
import EmiraMotion

@Suite struct PinchTests {

    private let one = WorkspaceName("1")!, two = WorkspaceName("2")!, three = WorkspaceName("3")!
    private let width = 1600.0
    private let frame = 1.0 / 120

    private func pinch(_ from: WorkspaceName, _ to: WorkspaceName, interrupting previous: Pinch? = nil,
                       movers: Set<WindowId> = [], _ settings: PinchSettings = PinchSettings()) -> Pinch {
        Pinch(from: from, to: to, movers: movers, width: width, settings: settings, interrupting: previous)
    }

    private func settle(_ p: Pinch) -> Double {
        var p = p, t = 0.0
        while !p.isSettled && t < 5 { p.advance(by: frame); t += frame }
        return t
    }

    private func run(_ p: inout Pinch, for seconds: Double,
                     watching names: [WorkspaceName]) -> [[Double]] {
        var samples: [[Double]] = []
        for _ in 0..<Int((seconds / frame).rounded()) {
            p.advance(by: frame)
            samples.append(names.map(p.presence(of:)))
        }
        return samples
    }

    @Test func noOverlapNeverShowsBothWorkspacesAtOnce() {
        var p = pinch(one, two, PinchSettings(overlap: 0))
        #expect(p.presence(of: one) == 1)
        #expect(p.presence(of: two) == 0)
        for sample in run(&p, for: 1, watching: [one, two]) {
            #expect(sample[0] == 0 || sample[1] == 0, "both on screen: \(sample)")
        }
        #expect(p.presence(of: one) == 0)
        #expect(p.presence(of: two) == 1)
    }

    @Test func theScaleDipsToItsFloorThenPopsBackPastAndSettles() {
        var p = pinch(one, two)
        let floor = 1 - 2 * PinchSettings().depth / width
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

    @Test func aSecondSwitchCarriesEveryPresenceOn() {
        for overlap in [0, 0.5, 1] {
            let settings = PinchSettings(overlap: overlap)
            for landing in stride(from: 0.02, through: 0.30, by: 0.02) {
                for back in [true, false] {
                    var first = pinch(one, two, settings)
                    for _ in 0..<Int((landing / frame).rounded()) { first.advance(by: frame) }
                    let next = back ? one : three
                    let second = pinch(two, next, interrupting: first, settings)
                    for name in [one, two, three] {
                        #expect(abs(second.presence(of: name) - first.presence(of: name)) < 1e-9,
                                "\(name) jumped at \(landing) s going \(back ? "back" : "on"), overlap \(overlap)")
                    }
                }
            }
        }
    }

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

    @Test func aSecondSwitchCarriesTheScaleItFinds() {
        var first = pinch(one, two)
        for _ in 0..<Int((0.25 / frame).rounded()) { first.advance(by: frame) }
        let second = pinch(two, three, interrupting: first)
        #expect(second.scale.current == first.scale.current)
        #expect(second.scale.velocity == first.scale.velocity)
        #expect(second.scale.target < 1)
    }

    // `[animation.pinch]`

    @Test func theDefaultsAreTheApprovedTimeline() {
        let t = Pinch.Timeline(PinchSettings(), width: width)
        #expect(t.floor == 1 - 2 * 80 / width)
        #expect(t.shrink == SpringParams(response: 0.24, dampingRatio: 1))
        #expect(t.popAt == 0.16)
        #expect(t.pop == SpringParams(response: 0.38, dampingRatio: 0.62))
        #expect(t.fadeIn == Pinch.Span(start: 0.14, length: 0.12))
        #expect(t.fadeOut == Pinch.Span(start: 0.26, length: 0.10))
    }

    @Test func theDefaultPinchSettlesInTheReferenceDuration() {
        let took = settle(pinch(one, two))
        #expect(abs(took - Pinch.referenceDuration) <= 0.02, "settled in \(took) s")
    }

    @Test func twiceTheDurationIsTwiceAsLong() {
        let base = Pinch.Timeline(PinchSettings(), width: width)
        let long = Pinch.Timeline(PinchSettings(duration: 2 * Pinch.referenceDuration), width: width)
        #expect(abs(long.fadeOut.end - 2 * base.fadeOut.end) < 1e-12)
        #expect(abs(long.fadeIn.end - 2 * base.fadeIn.end) < 1e-12)
        #expect(abs(long.popAt - 2 * base.popAt) < 1e-12)
        let ratio = settle(pinch(one, two, PinchSettings(duration: 2 * Pinch.referenceDuration)))
            / settle(pinch(one, two))
        #expect(abs(ratio - 2) < 0.1, "settles \(ratio)× as long")
    }

    @Test func noDepthNeverScales() {
        var p = pinch(one, two, PinchSettings(depth: 0))
        for _ in 0..<120 {
            p.advance(by: frame)
            #expect(p.scale.current == 1)
        }
        #expect(p.isSettled)
    }

    @Test func depthIsFlooredAtHalfSize() {
        #expect(Pinch.Timeline(PinchSettings(depth: 10_000), width: width).floor == 0.5)
    }

    @Test func aDampingRatioOfOneNeverOvershoots() {
        var p = pinch(one, two, PinchSettings(dampingRatio: 1))
        for _ in 0..<240 {
            p.advance(by: frame)
            #expect(p.scale.current <= 1 + 1e-9)
        }
        #expect(p.isSettled)
    }

    /// Whatever covers a spot, something opaque does, so the wallpaper never shows.
    @Test func fullOverlapFadesTheArrivingWorkspaceInFirst() {
        var p = pinch(one, two, PinchSettings(overlap: 1))
        for sample in run(&p, for: 1, watching: [one, two]) {
            #expect(sample[0] == 1 || sample[1] == 1, "neither opaque: \(sample)")
        }
        #expect(p.presence(of: one) == 0)
        #expect(p.presence(of: two) == 1)
    }

    @Test func moreOverlapShowsLessWallpaper() {
        func wash(_ overlap: Double) -> Double {
            var p = pinch(one, two, PinchSettings(overlap: overlap))
            return run(&p, for: 1, watching: [one, two]).map { (1 - $0[0]) * (1 - $0[1]) }.max()!
        }
        let washes = [0, 0.25, 0.5, 0.75, 1].map(wash)
        #expect(washes.first! > 0.99)
        #expect(washes.last! == 0)
        for (a, b) in zip(washes, washes.dropFirst()) { #expect(b < a, "\(washes)") }
    }

    @Test func overlapNeverMovesTheFadeIn() {
        let base = Pinch.Timeline(PinchSettings(), width: width)
        for overlap in [0.25, 0.5, 0.75, 1] {
            let t = Pinch.Timeline(PinchSettings(overlap: overlap), width: width)
            #expect(t.fadeIn == base.fadeIn)
        }
        #expect(Pinch.Timeline(PinchSettings(overlap: 1), width: width).fadeOut.start == base.fadeIn.end)
    }

    @Test func noOverlapSettlesAsTheDefaultDoes() {
        #expect(abs(settle(pinch(one, two, PinchSettings(overlap: 0))) - settle(pinch(one, two))) < 1e-9)
    }

    @Test func overlapIsClampedToOne() {
        #expect(Pinch.Timeline(PinchSettings(overlap: 3), width: width)
                == Pinch.Timeline(PinchSettings(overlap: 1), width: width))
    }

    @Test func aSecondSwitchRunsOnTheSettingsItFinds() {
        var first = pinch(one, two)
        for _ in 0..<12 { first.advance(by: frame) }
        let slower = PinchSettings(duration: 1)
        let second = pinch(two, three, interrupting: first, slower)
        #expect(first.timeline == Pinch.Timeline(PinchSettings(), width: width))
        #expect(second.timeline == Pinch.Timeline(slower, width: width))
    }

    @Test func moversAreNamedForTheCoverToDrawWhole() {
        let p = pinch(one, two, movers: [WindowId(7)])
        #expect(p.movers == [WindowId(7)])
    }
}
