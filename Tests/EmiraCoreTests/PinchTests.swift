import Foundation
import Testing
@testable import EmiraCore
import EmiraMotion

@Suite struct PinchTests {

    private let one = WorkspaceName("1")!, two = WorkspaceName("2")!, three = WorkspaceName("3")!
    private let width = 1600.0
    private let frame = 1.0 / 120

    private func pinch(interrupting previous: Pinch? = nil, _ settings: PinchSettings = PinchSettings()) -> Pinch {
        Pinch(switching: settings, width: width, interrupting: previous)
    }

    private func scroll(_ travel: Double, interrupting previous: Pinch? = nil,
                        _ settings: PinchSettings = PinchSettings(scrollDepth: 24),
                        under spring: SpringParams = .smooth) -> Pinch {
        Pinch(scrolling: travel, settings: settings, under: spring, width: width, interrupting: previous)
    }

    private func dissolve(_ from: WorkspaceName, _ to: WorkspaceName, interrupting previous: Dissolve? = nil,
                          movers: Set<WindowId> = [], _ settings: PinchSettings = PinchSettings()) -> Dissolve {
        Dissolve(from: from, to: to, movers: movers, settings: settings, interrupting: previous)
    }

    private func settle(_ p: Pinch) -> Double {
        var p = p, t = 0.0
        while !p.isSettled && t < 5 { p.advance(by: frame); t += frame }
        return t
    }

    /// A workspace switch's whole: the pinch and the dissolve, done when both are.
    private func settle(_ p: Pinch, _ d: Dissolve) -> Double {
        var p = p, d = d, t = 0.0
        while !(p.isSettled && d.isSettled) && t < 5 {
            p.advance(by: frame); d.advance(by: frame); t += frame
        }
        return t
    }

    private func run(_ d: inout Dissolve, for seconds: Double,
                     watching names: [WorkspaceName]) -> [[Double]] {
        var samples: [[Double]] = []
        for _ in 0..<Int((seconds / frame).rounded()) {
            d.advance(by: frame)
            samples.append(names.map(d.presence(of:)))
        }
        return samples
    }

    // The envelope

    @Test func theScaleDipsToItsFloorThenPopsBackPastAndSettles() {
        var p = pinch()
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

    /// Not done while the pop is still to come, whatever the scale reads in passing.
    @Test func itIsNotSettledUntilThePopIsOver() {
        var p = pinch()
        p.advance(by: Pinch.popAt / 2)
        #expect(!p.isSettled)
        p.advance(by: Pinch.popAt)
        #expect(!p.isSettled)
        for _ in 0..<240 { p.advance(by: frame) }
        #expect(p.isSettled)
    }

    @Test func aSecondPinchCarriesTheScaleItFinds() {
        var first = pinch()
        for _ in 0..<Int((0.25 / frame).rounded()) { first.advance(by: frame) }
        for second in [pinch(interrupting: first), scroll(800, interrupting: first)] {
            #expect(second.scale.current == first.scale.current)
            #expect(second.scale.velocity == first.scale.velocity)
            #expect(second.scale.target < 1)
        }
    }

    // `[animation.pinch]`

    @Test func theDefaultsAreTheApprovedTimeline() {
        let t = Pinch(switching: PinchSettings(), width: width, interrupting: nil).timeline
        #expect(t.floor == 1 - 2 * 80 / width)
        #expect(t.shrink == SpringParams(response: 0.24, dampingRatio: 1))
        #expect(t.popAt == 0.16)
        #expect(t.pop == SpringParams(response: 0.38, dampingRatio: 0.62))
        let d = dissolve(one, two)
        #expect(d.fadeIn == Dissolve.Span(start: 0.14, length: 0.12))
        #expect(d.fadeOut == Dissolve.Span(start: 0.26, length: 0.10))
    }

    @Test func theDefaultSwitchSettlesInTheReferenceDuration() {
        let took = settle(pinch(), dissolve(one, two))
        #expect(abs(took - Pinch.referenceDuration) <= 0.02, "settled in \(took) s")
    }

    @Test func twiceTheDurationIsTwiceAsLong() {
        let long = PinchSettings(duration: 2 * Pinch.referenceDuration)
        let base = (pinch().timeline, dissolve(one, two))
        let slow = (pinch(long).timeline, dissolve(one, two, long))
        #expect(abs(slow.1.fadeOut.end - 2 * base.1.fadeOut.end) < 1e-12)
        #expect(abs(slow.1.fadeIn.end - 2 * base.1.fadeIn.end) < 1e-12)
        #expect(abs(slow.0.popAt - 2 * base.0.popAt) < 1e-12)
        let ratio = settle(pinch(long), dissolve(one, two, long)) / settle(pinch(), dissolve(one, two))
        #expect(abs(ratio - 2) < 0.1, "settles \(ratio)× as long")
    }

    @Test func noDepthNeverScales() {
        var p = pinch(PinchSettings(depth: 0))
        for _ in 0..<120 {
            p.advance(by: frame)
            #expect(p.scale.current == 1)
        }
        #expect(p.isSettled)
    }

    @Test func depthIsFlooredAtHalfSize() {
        #expect(pinch(PinchSettings(depth: 10_000)).timeline.floor == 0.5)
    }

    @Test func aDampingRatioOfOneNeverOvershoots() {
        for start in [pinch(PinchSettings(dampingRatio: 1)),
                      scroll(width, PinchSettings(dampingRatio: 1, scrollDepth: 40))] {
            var p = start
            for _ in 0..<240 {
                p.advance(by: frame)
                #expect(p.scale.current <= 1 + 1e-9)
            }
            #expect(p.isSettled)
        }
    }

    @Test func aSecondSwitchRunsOnTheSettingsItFinds() {
        var first = pinch()
        for _ in 0..<12 { first.advance(by: frame) }
        let slower = PinchSettings(duration: 1)
        let second = pinch(interrupting: first, slower)
        #expect(first.timeline == pinch().timeline)
        #expect(second.timeline == pinch(slower).timeline)
    }

    // A scroll's

    @Test func aScrollIsAsDeepAsItsTravelUpToAScreen() {
        let depth = 24.0
        let settings = PinchSettings(scrollDepth: depth)
        #expect(scroll(width, settings).timeline.floor == 1 - 2 * depth / width)
        #expect(scroll(2 * width, settings).timeline.floor == 1 - 2 * depth / width)
        #expect(abs(scroll(width / 4, settings).timeline.floor - (1 - 2 * (depth / 4) / width)) < 1e-12)
        #expect(scroll(-width, settings).timeline.floor == 1 - 2 * depth / width)
    }

    @Test func noScrollDepthKeepsAScrollFlat() {
        var p = scroll(width, PinchSettings())
        for _ in 0..<120 {
            p.advance(by: frame)
            #expect(p.scale.current == 1)
        }
        #expect(p.isSettled)
    }

    /// A cover shows stills until both have settled, so a pinch that outlasted its scroll would hold
    /// back every focus change. Measured to the last frame out of the band, since a pop's tail can
    /// graze the edge and leave it again.
    @Test func atTheDefaultSpringAScrollPinchSettlesNoLaterThanItsScroll() {
        func lastUnsettled(_ settled: () -> Bool, _ advance: () -> Void) -> Double {
            var t = 0.0, last = 0.0
            while t < 1.5 {
                advance()
                t += frame
                if !settled() { last = t }
            }
            return last
        }
        func scrolled(_ travel: Double) -> Double {
            var a = Animator(value: 0, params: .smooth)
            a.retarget(to: travel)
            return lastUnsettled({ a.isSettled(epsilon: Motion.settleEpsilon,
                                               velocityEpsilon: Motion.settleVelocityEpsilon) },
                                 { a.advance(by: frame) })
        }
        for depth in [12.0, 24, 40, 80, 96] {
            for travel in stride(from: 80.0, through: 3200, by: 80) {
                var p = scroll(travel, PinchSettings(scrollDepth: depth))
                let pinched = lastUnsettled({ p.isSettled }, { p.advance(by: frame) })
                #expect(pinched <= scrolled(travel) + 1e-9,
                        "\(depth) pt over \(travel) pt settles in \(pinched) s, the scroll in \(scrolled(travel)) s")
            }
        }
    }

    @Test func aScrollIsTimedByTheScrollSpringNotTheSwitch() {
        let settings = PinchSettings(scrollDepth: 24)
        let base = scroll(width, settings).timeline
        // Four times as stiff is half the period.
        let stiff = scroll(width, settings, under: SpringParams(stiffness: 3200, dampingRatio: 1)).timeline
        #expect(abs(stiff.popAt - base.popAt / 2) < 1e-12)
        #expect(abs(stiff.pop.naturalFrequency - 2 * base.pop.naturalFrequency) < 1e-9)
        #expect(abs(base.popAt - Pinch.popAt * Pinch.scrollDuration / Pinch.referenceDuration) < 1e-12)
        var slow = settings
        slow.duration = 2
        #expect(scroll(width, slow).timeline == base)
        var loose = settings
        loose.dampingRatio = 0.3
        #expect(scroll(width, loose).timeline.pop.dampingRatio == 0.3)
    }

    // The dissolve

    @Test func noOverlapNeverShowsBothWorkspacesAtOnce() {
        var d = dissolve(one, two, PinchSettings(overlap: 0))
        #expect(d.presence(of: one) == 1)
        #expect(d.presence(of: two) == 0)
        for sample in run(&d, for: 1, watching: [one, two]) {
            #expect(sample[0] == 0 || sample[1] == 0, "both on screen: \(sample)")
        }
        #expect(d.presence(of: one) == 0)
        #expect(d.presence(of: two) == 1)
    }

    @Test func itIsNotSettledUntilTheFadesAreOver() {
        var d = dissolve(one, two)
        d.advance(by: max(d.fadeIn.end, d.fadeOut.end) - frame)
        #expect(!d.isSettled)
        d.advance(by: 1)
        #expect(d.isSettled)
    }

    @Test func aSecondSwitchCarriesEveryPresenceOn() {
        for overlap in [0, 0.5, 1] {
            let settings = PinchSettings(overlap: overlap)
            for landing in stride(from: 0.02, through: 0.30, by: 0.02) {
                for back in [true, false] {
                    var first = dissolve(one, two, settings)
                    for _ in 0..<Int((landing / frame).rounded()) { first.advance(by: frame) }
                    let next = back ? one : three
                    let second = dissolve(two, next, interrupting: first, settings)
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
            var first = dissolve(one, two)
            for _ in 0..<Int((0.2 / frame).rounded()) { first.advance(by: frame) }
            let next = back ? one : three
            var second = dissolve(two, next, interrupting: first)
            for _ in 0..<240 { second.advance(by: frame) }
            #expect(second.presence(of: next) == 1)
            for name in [one, two, three] where name != next {
                #expect(second.presence(of: name) == 0, "\(name) is still showing")
            }
            #expect(second.isSettled)
        }
    }

    /// Whatever covers a spot, something opaque does, so the wallpaper never shows.
    @Test func fullOverlapFadesTheArrivingWorkspaceInFirst() {
        var d = dissolve(one, two, PinchSettings(overlap: 1))
        for sample in run(&d, for: 1, watching: [one, two]) {
            #expect(sample[0] == 1 || sample[1] == 1, "neither opaque: \(sample)")
        }
        #expect(d.presence(of: one) == 0)
        #expect(d.presence(of: two) == 1)
    }

    @Test func moreOverlapShowsLessWallpaper() {
        func wash(_ overlap: Double) -> Double {
            var d = dissolve(one, two, PinchSettings(overlap: overlap))
            return run(&d, for: 1, watching: [one, two]).map { (1 - $0[0]) * (1 - $0[1]) }.max()!
        }
        let washes = [0, 0.25, 0.5, 0.75, 1].map(wash)
        #expect(washes.first! > 0.99)
        #expect(washes.last! == 0)
        for (a, b) in zip(washes, washes.dropFirst()) { #expect(b < a, "\(washes)") }
    }

    @Test func overlapNeverMovesTheFadeIn() {
        let base = dissolve(one, two)
        for overlap in [0.25, 0.5, 0.75, 1] {
            #expect(dissolve(one, two, PinchSettings(overlap: overlap)).fadeIn == base.fadeIn)
        }
        #expect(dissolve(one, two, PinchSettings(overlap: 1)).fadeOut.start == base.fadeIn.end)
    }

    @Test func noOverlapSettlesAsTheDefaultDoes() {
        #expect(abs(settle(pinch(), dissolve(one, two, PinchSettings(overlap: 0)))
                    - settle(pinch(), dissolve(one, two))) < 1e-9)
    }

    @Test func overlapIsClampedToOne() {
        #expect(dissolve(one, two, PinchSettings(overlap: 3)) == dissolve(one, two, PinchSettings(overlap: 1)))
    }

    @Test func moversAreNamedForTheCoverToDrawWhole() {
        #expect(dissolve(one, two, movers: [WindowId(7)]).movers == [WindowId(7)])
    }
}
