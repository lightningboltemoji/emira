import Foundation
import Testing
import EmiraMotion
@testable import EmiraCore

// A 1000 pt display. Under `full` one column is the viewport, so every focus change across columns
// scrolls a screen's width; under `half` two columns share it, so a step to a neighbour on screen
// scrolls nothing and one off it scrolls half a screen.

@Suite struct ScrollPinchTests {

    private let display = MonitorId(1)
    private let depth = 24.0

    private func config(depth: Double = 24, width: Double = 1, style: WindowStyle = .slidePinch,
                        workspace: WorkspaceStyle = .slide, snapAll: Bool = false,
                        trackpad: TrackpadScrollMode = .off) -> Config {
        var config = Config(widthPresets: PresetCycle([.proportion(width)]))
        config.windowStyle = style
        config.windowPinch.depth = depth
        config.workspaceStyle = workspace
        config.snapAll = snapAll
        config.trackpadScroll = trackpad
        return config
    }

    private func press(_ s: State, _ command: Command) -> (State, [Effect]) {
        Engine.reduce(s, .command(command))
    }

    private func settled(_ s: State, _ command: Command) -> State {
        let (next, fx) = press(s, command)
        return EngineFix.settle(next, fx)
    }

    /// `EngineFix.settleRecording`, stopping after `ticks` ticks, for a press landing mid-flight.
    private func drive(_ start: State, _ effects: [Effect], ticks: Int) -> (State, [Effect]) {
        let (s, emitted, _) = counting(start, effects, ticks: ticks)
        return (s, emitted)
    }

    private func counting(_ start: State, _ effects: [Effect],
                          ticks: Int) -> (State, [Effect], ticked: Int) {
        var s = start
        var queue = effects
        var emitted: [Effect] = []
        var ticked = 0
        while ticked < ticks {
            var feedback: [Event] = []
            for effect in queue {
                switch effect {
                case .capture(_, let w, _): feedback.append(.captureReady(w))
                case .beginTransition(let m, _): feedback.append(.coverOnScreen(m))
                case .setFrame(let w, _), .park(let w, _): feedback.append(.axLanded(w))
                case .focus(let w): feedback.append(.focusChanged(w, origin: .ours))
                default: continue
                }
            }
            queue = []
            if feedback.isEmpty {
                guard s.motion.isTransitioning else { break }
                feedback = [.tick(dt: 1.0 / 120)]
                ticked += 1
            }
            for event in feedback {
                let (next, out) = Engine.reduce(s, event)
                s = next
                queue += out
                emitted += out
            }
        }
        return (s, emitted, ticked)
    }

    private func scales(_ fx: [Effect]) -> [Double] {
        fx.compactMap { if case .setCoverScale(_, let scale) = $0 { return scale }; return nil }
    }

    private func floor(_ s: State, depth: Double) -> Double {
        1 - 2 * depth / s.metrics(of: display)!.workingArea.width
    }

    /// Ticks from the press until the cover comes down.
    private func ticksToClose(_ s: State, _ command: Command) -> Int {
        let (next, fx) = press(s, command)
        let (after, _, ticked) = counting(next, fx, ticks: 1000)
        #expect(!after.motion.isTransitioning)
        return ticked
    }

    // A scroll

    @Test func aScrollPinchesWithNoDissolve() throws {
        let s = EngineFix.world(4, config: config())
        let (next, fx) = press(s, .focus(.left))
        let session = try #require(next.motion.transition(of: display))
        #expect(session.pinch != nil)
        #expect(session.dissolve == nil)

        let (after, all) = EngineFix.settleRecording(next, fx)
        #expect(!after.motion.isTransitioning)
        let drawn = scales(all)
        let floor = floor(s, depth: depth)
        #expect(try #require(drawn.min()) < 1 - 0.5 * (1 - floor), "it never pulled back")
        #expect(try #require(drawn.min()) >= floor - 1e-9)
        #expect(abs(try #require(drawn.last) - 1) * 500 <= 0.5, "it came down short of full size")
        #expect(!all.contains { if case .setLayerOpacity = $0 { return true }; return false })
    }

    @Test func theDepthFollowsTheTravel() throws {
        // A screen's width.
        let full = EngineFix.world(4, config: config())
        let (wide, _) = press(full, .focus(.left))
        #expect(wide.motion.transition(of: display)?.pinch?.scale.target == floor(full, depth: depth))

        // Half of one: the second step is the first to leave the screen.
        let half = EngineFix.world(4, config: config(width: 0.5))
        let (onScreen, quiet) = press(half, .focus(.left))
        let stepped = EngineFix.settle(onScreen, quiet)
        let (narrow, _) = press(stepped, .focus(.left))
        let target = try #require(narrow.motion.transition(of: display)?.pinch?.scale.target)
        #expect(abs(target - floor(half, depth: depth / 2)) < 1e-12)
    }

    /// The pinch is timed inside the scroll, so the cover is up no longer than a flat scroll keeps it.
    @Test func theCoverComesDownWhenTheScrollAloneWould() {
        let flat = ticksToClose(EngineFix.world(4, config: config(depth: 0)), .focus(.left))
        for depth in [12.0, 24, 40, 80, 96] {
            let pinched = ticksToClose(EngineFix.world(4, config: config(depth: depth)), .focus(.left))
            #expect(pinched == flat, "\(depth) pt held the cover \(pinched - flat) frames longer")
        }
    }

    /// Hammering a direction re-aims each time and carries the scale, so the strip stays pulled back
    /// on the way and pops once on arrival.
    @Test func aBurstOfPressesPopsOnce() throws {
        var (s, fx) = press(EngineFix.world(4, config: config()), .focus(.left))
        var drawn: [Effect] = []
        for _ in 0..<2 {
            let (mid, midFx) = drive(s, fx, ticks: 6)
            drawn += midFx
            let was = try #require(mid.motion.transition(of: display)?.pinch).scale
            (s, fx) = press(mid, .focus(.left))
            let now = try #require(s.motion.transition(of: display)?.pinch).scale
            #expect(now.current == was.current)
            #expect(now.velocity == was.velocity)
        }
        let (after, rest) = EngineFix.settleRecording(s, fx)
        #expect(!after.motion.isTransitioning)
        let trace = scales(drawn + rest)
        let midway = 1 - 0.5 * (1 - floor(after, depth: depth))
        let rises = zip(trace, trace.dropFirst()).filter { $0 < midway && $1 >= midway }.count
        #expect(rises == 1, "the strip popped \(rises) times")
    }

    // What doesn't pinch

    @Test func noDepthKeepsTheStripFlat() {
        let s = EngineFix.world(4, config: config(depth: 0))
        let (next, fx) = press(s, .focus(.left))
        #expect(next.motion.transition(of: display)?.pinch == nil)
        let (_, all) = EngineFix.settleRecording(next, fx)
        #expect(scales(all).isEmpty)
    }

    /// Decoration never opens a cover.
    @Test func aFocusChangeThatDoesNotScrollOpensNoCover() {
        let s = EngineFix.world(4, config: config(width: 0.5))
        let (next, fx) = press(s, .focus(.left))
        #expect(!next.motion.isTransitioning)
        #expect(scales(fx).isEmpty)
    }

    /// A pinch depth left in the file under a style that doesn't pinch is a setting at rest.
    @Test func slideNeverPinches() {
        let s = EngineFix.world(4, config: config(style: .slide))
        let (next, fx) = press(s, .focus(.left))
        #expect(next.motion.transition(of: display)?.pinch == nil)
        let (_, all) = EngineFix.settleRecording(next, fx)
        #expect(scales(all).isEmpty)
    }

    @Test func snapNeverPinches() {
        for config in [config(style: .snap), config(snapAll: true)] {
            let s = EngineFix.world(4, config: config)
            let (next, fx) = press(s, .focus(.left))
            #expect(next.motion.transition(of: display)?.pinch == nil)
            let (_, all) = EngineFix.settleRecording(next, fx)
            #expect(scales(all).isEmpty)
        }
    }

    @Test func aSwapPinchesOnlyIfItScrolls() throws {
        let s = EngineFix.world(4, config: config(width: 0.5))
        // Onto the neighbour on screen: a swap, and the strip stays put.
        let (swapped, swapFx) = press(s, .moveWindow(.left))
        #expect(swapped.motion.isTransitioning)
        #expect(swapped.motion.transition(of: display)?.pinch == nil)
        let (still, stillFx) = EngineFix.settleRecording(swapped, swapFx)
        #expect(scales(stillFx).isEmpty)
        // Onward, off the screen's edge: the strip follows it.
        let (carried, carryFx) = press(still, .moveWindow(.left))
        #expect(carried.motion.transition(of: display)?.pinch != nil)
        let (_, carriedFx) = EngineFix.settleRecording(carried, carryFx)
        #expect(!scales(carriedFx).isEmpty)
    }

    // The trackpad

    @Test func aGlideNeverPinches() {
        var s = EngineFix.world(4, config: config(trackpad: .magnet))
        var fx: [Effect] = []
        func feed(_ e: Event) { let (n, f) = Engine.reduce(s, e); s = n; fx += f }
        feed(.trackpadScrollBegan)
        for w in s.motion.transition(of: display)?.windows ?? [] { feed(.captureReady(w)) }
        feed(.coverOnScreen(display))
        feed(.trackpadScrolled(by: -0.1))
        feed(.tick(dt: 1.0 / 120))
        feed(.trackpadScrollEnded(velocity: -1))
        // Every effect again, so the lift's placements are answered; the rest are answered twice, which
        // a reducer total over `Event` shrugs off.
        let (after, all) = EngineFix.settleRecording(s, fx)
        #expect(!after.motion.isTransitioning)
        #expect(after.motion.offset(of: display).current != 3000, "the glide went nowhere")
        #expect(scales(all).isEmpty)
    }

    /// Scaling under the fingers would break direct manipulation, so a hand landing mid-pinch lets it
    /// go back to full size.
    @Test func aHandLandingMidPinchLetsItGo() throws {
        let (next, fx) = press(EngineFix.world(4, config: config(trackpad: .magnet)), .focus(.left))
        var (s, _) = drive(next, fx, ticks: 6)
        #expect(try #require(s.motion.transition(of: display)?.pinch).scale.current < 1)
        (s, _) = Engine.reduce(s, .trackpadScrollBegan)
        #expect(s.trackpadScroll == .dragging(display))
        #expect(try #require(s.motion.transition(of: display)?.pinch).scale.target == 1)
        for _ in 0..<60 { (s, _) = Engine.reduce(s, .tick(dt: 1.0 / 120)) }
        let pinch = try #require(s.motion.transition(of: display)?.pinch)
        #expect(pinch.isSettled)
    }

    // A workspace switch

    /// Workspace 1 holds two full-width columns, so a focus change on it scrolls.
    private func twoWorkspaces() -> State {
        var s = EngineFix.world(4, config: config(workspace: .pinch))
        let other = WorkspaceName("2")!
        for _ in 0..<2 { s = settled(s, .moveToWorkspace(.name(other))) }
        s = settled(s, .focusWorkspace(.name(other)))
        s = settled(s, .focusWorkspace(.name(.first)))
        #expect(s.workspaces[.first].allWindowIds.count == 2)
        #expect(!s.motion.isTransitioning)
        return s
    }

    @Test func aSwitchOverAScrollPinchCarriesItIntoTheDissolve() throws {
        let s = twoWorkspaces()
        let (scrolling, fx) = press(s, .focus(.left))
        #expect(scrolling.motion.transition(of: display)?.pinch != nil)
        let (mid, _) = drive(scrolling, fx, ticks: 6)
        let was = try #require(mid.motion.transition(of: display)?.pinch).scale

        let (switched, switchFx) = press(mid, .focusWorkspace(.name(WorkspaceName("2")!)))
        let session = try #require(switched.motion.transition(of: display))
        #expect(session.dissolve != nil)
        let pinch = try #require(session.pinch)
        #expect(pinch.scale.current == was.current)
        #expect(pinch.scale.velocity == was.velocity)
        let width = try #require(switched.metrics(of: display)).workingArea.width
        #expect(pinch.timeline == Pinch(switching: switched.config.workspacePinch, width: width,
                                        interrupting: nil).timeline)
        let (after, _) = EngineFix.settleRecording(switched, switchFx)
        #expect(!after.motion.isTransitioning)
    }

    @Test func aScrollInsideASwitchKeepsTheSwitchsPinch() throws {
        let s = twoWorkspaces()
        let (switching, fx) = press(s, .focusWorkspace(.name(WorkspaceName("2")!)))
        let (mid, _) = drive(switching, fx, ticks: 6)
        let running = try #require(mid.motion.transition(of: display)?.pinch)

        let (scrolled, _) = press(mid, .focus(.left))
        #expect(scrolled.motion.offset(of: display).target != mid.motion.offset(of: display).target,
                "the press didn't scroll")
        #expect(scrolled.motion.transition(of: display)?.pinch == running)
    }
}
