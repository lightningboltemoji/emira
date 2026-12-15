import Foundation
import Testing
@testable import EmiraCore
import EmiraMotion

// `Pinch` on its own: the schedule of presences, the scale's floor and pop, when it is done, and how a
// switch landing on a pinch already in flight carries it on.

@Suite struct PinchTests {

    private let one = WorkspaceName("1")!, two = WorkspaceName("2")!, three = WorkspaceName("3")!
    private let width = 1600.0
    private let frame = 1.0 / 120

    private func pinch(_ from: WorkspaceName, _ to: WorkspaceName, interrupting previous: Pinch? = nil,
                       movers: Set<WindowId> = [], _ settings: PinchSettings = PinchSettings()) -> Pinch {
        Pinch(from: from, to: to, movers: movers, width: width, settings: settings, interrupting: previous)
    }

    /// Seconds from start until `p` says it is settled, to the frame.
    private func settle(_ p: Pinch) -> Double {
        var p = p, t = 0.0
        while !p.isSettled && t < 5 { p.advance(by: frame); t += frame }
        return t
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

    /// **A switch landing mid-pinch never jumps**: every workspace carries on from the presence it has,
    /// at every point a second switch could land — on to a third workspace, or straight back — and
    /// whatever the overlap, which moves where the fades are but not where they start from.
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

    // `[animation.pinch]`

    /// **The defaults are the approved take**, phase for phase.
    @Test func theDefaultsAreTheApprovedTimeline() {
        let t = Pinch.Timeline(PinchSettings(), width: width)
        #expect(t.floor == 1 - 2 * 80 / width)
        #expect(t.shrink == SpringParams(response: 0.24, dampingRatio: 1))
        #expect(t.popAt == 0.16)
        #expect(t.pop == SpringParams(response: 0.38, dampingRatio: 0.62))
        #expect(t.fadeOut == Pinch.Span(start: 0.04, length: 0.10))
        #expect(t.fadeIn == Pinch.Span(start: 0.14, length: 0.12))
    }

    /// `duration` is measured against `referenceDuration`, so the default pinch has to take it.
    @Test func theDefaultPinchSettlesInTheReferenceDuration() {
        let took = settle(pinch(one, two))
        #expect(abs(took - Pinch.referenceDuration) <= 0.02, "settled in \(took) s")
    }

    /// **`duration` stretches every phase by one factor**: both fades end twice as late, and the whole
    /// thing comes to rest in about twice the time.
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

    /// `depth = 0` is a dissolve in place: the strip never leaves full size.
    @Test func noDepthNeverScales() {
        var p = pinch(one, two, PinchSettings(depth: 0))
        for _ in 0..<120 {
            p.advance(by: frame)
            #expect(p.scale.current == 1)
        }
        #expect(p.isSettled)
    }

    /// …and however deep, never below half size.
    @Test func depthIsFlooredAtHalfSize() {
        #expect(Pinch.Timeline(PinchSettings(depth: 10_000), width: width).floor == 0.5)
    }

    /// A critically damped pop comes back to full size without passing it.
    @Test func aDampingRatioOfOneNeverOvershoots() {
        var p = pinch(one, two, PinchSettings(dampingRatio: 1))
        for _ in 0..<240 {
            p.advance(by: frame)
            #expect(p.scale.current <= 1 + 1e-9)
        }
        #expect(p.isSettled)
    }

    /// **`overlap = 1` is a cross-fade that never shows the wallpaper**: the workspace arriving is fully
    /// in before the one leaving starts to go, so whatever covers a spot, something opaque does.
    @Test func fullOverlapFadesTheArrivingWorkspaceInFirst() {
        var p = pinch(one, two, PinchSettings(overlap: 1))
        for sample in run(&p, for: 1, watching: [one, two]) {
            #expect(sample[0] == 1 || sample[1] == 1, "neither opaque: \(sample)")
        }
        #expect(p.presence(of: one) == 0)
        #expect(p.presence(of: two) == 1)
    }

    /// Between the two, the share of wallpaper showing through where both workspaces have a window —
    /// `(1 − leaving)(1 − arriving)` — falls the further the fades overlap.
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

    /// **Overlap moves the fade out and never the fade in**: the arriving workspace enters at the bottom
    /// of the pinch whatever the overlap, as it does in the approved take.
    @Test func overlapNeverMovesTheFadeIn() {
        let base = Pinch.Timeline(PinchSettings(), width: width)
        for overlap in [0.25, 0.5, 0.75, 1] {
            let t = Pinch.Timeline(PinchSettings(overlap: overlap), width: width)
            #expect(t.fadeIn == base.fadeIn)
        }
        #expect(Pinch.Timeline(PinchSettings(overlap: 1), width: width).fadeOut.start == base.fadeIn.end)
    }

    /// …and moves it no further than the pop already takes, so the settle does not move either.
    @Test func fullOverlapSettlesAsTheDefaultDoes() {
        #expect(abs(settle(pinch(one, two, PinchSettings(overlap: 1))) - settle(pinch(one, two))) < 1e-9)
    }

    /// Overlap past 1 is 1, the way an opacity past 1 is.
    @Test func overlapIsClampedToOne() {
        #expect(Pinch.Timeline(PinchSettings(overlap: 3), width: width)
                == Pinch.Timeline(PinchSettings(overlap: 1), width: width))
    }

    /// **A pinch keeps the settings it began under**; the next one takes whatever they are by then.
    @Test func aSecondSwitchRunsOnTheSettingsItFinds() {
        var first = pinch(one, two)
        for _ in 0..<12 { first.advance(by: frame) }
        let slower = PinchSettings(duration: 1)
        let second = pinch(two, three, interrupting: first, slower)
        #expect(first.timeline == Pinch.Timeline(PinchSettings(), width: width))
        #expect(second.timeline == Pinch.Timeline(slower, width: width))
    }

    /// A window the edit carried across is drawn whole — it is moving, not dissolving.
    @Test func moversAreNamedForTheCoverToDrawWhole() {
        let p = pinch(one, two, movers: [WindowId(7)])
        #expect(p.movers == [WindowId(7)])
    }
}
