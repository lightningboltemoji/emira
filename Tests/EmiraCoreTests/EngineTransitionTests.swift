import Foundation
import Testing
import EmiraMotion
@testable import EmiraCore

@Suite struct EngineTransitionTests {

    /// The gap is load-bearing: minimal-reveal scrolling leaves the next column one `columnGap` past the
    /// destination, so it enters the viewport almost at once after a retarget.
    static let spamConfig = Config(columnGap: 8, windowGap: 8)

    private static func worstHoleWhileSpamming(_ command: Command, settlingWith settle: Command,
                                               presses: Int, gapFrames: Int,
                                               captureLatency: Int) -> Double {
        var w = EngineFix.LatentWorld(EngineFix.booted(config: spamConfig), captureLatency: captureLatency)
        for i in 1...10 { w.send(.windowCreated(EngineFix.snapshot(UInt64(i)))) }
        for _ in 0..<12 {                                   // run to one end, unhurried
            w.send(.command(settle))
            var guardCount = 0
            while w.state.motion.isTransitioning && guardCount < 5000 { w.step(); guardCount += 1 }
        }

        var worst = 0.0
        for _ in 0..<presses {
            w.send(.command(command))
            worst = max(worst, w.hole())
            for _ in 0..<gapFrames { w.step(); worst = max(worst, w.hole()) }
        }
        var guardCount = 0
        while w.state.motion.isTransitioning && guardCount < 5000 {
            w.step(); worst = max(worst, w.hole()); guardCount += 1
        }
        return worst
    }

    /// Each paired with the command that first settles the strip at the opposite end, so the spam has
    /// runway.
    static let spammableCommands: [(Command, Command)] = [
        (.focus(.left), .focus(.right)),
        (.focus(.right), .focus(.left)),
        (.moveWindow(.left), .focus(.right)),
        (.moveWindow(.right), .focus(.left)),
        (.cycleWidth, .focus(.right)),
        (.centerColumn, .focus(.right)),
    ]

    @Test func transitionLifecycleRaisesCoverTeleportsAndCrossFades() {
        var (s, _) = EngineFix.run(EngineFix.booted(config: EngineFix.fullWidth), [
            .windowCreated(EngineFix.snapshot(1)),
            .windowCreated(EngineFix.snapshot(2)),
            .windowCreated(EngineFix.snapshot(3)),
        ])
        (s, _) = Engine.reduce(s, .command(.focus(.left)))       // open the scroll w3 → w2 (target 1000)
        let scope = s.transition?.windows ?? []
        #expect(Set(scope) == Set([WindowId(1), WindowId(2), WindowId(3)]))  // swept {w2,w3} + w1's shoulder
        #expect(s.motion.isCovered(on: s.monitors.focused) == false)                     // still capturing

        // Captures in: the cover is raised, and nothing real moves until it's composed.
        var fx: [Effect] = []
        for w in scope { let (n, f) = Engine.reduce(s, .captureReady(w)); s = n; fx += f }
        #expect(s.motion.phase(of: s.monitors.focused) == .raising)
        #expect(EngineFix.hasEffect(fx) { if case .beginTransition = $0 { return true }; return false })
        #expect(!EngineFix.hasEffect(fx) { if case .setFrame = $0 { return true }; return false })
        #expect(!EngineFix.hasEffect(fx) { if case .park = $0 { return true }; return false })

        // Composed: the reals teleport, w2 into view and w3 to parking.
        let teleports: [Effect]
        (s, teleports) = Engine.reduce(s, .coverOnScreen(MonitorId(1)))
        fx += teleports
        #expect(s.motion.isCovered(on: s.monitors.focused))
        #expect(EngineFix.hasEffect(teleports) { if case .setFrame(WindowId(2), _) = $0 { return true }; return false })
        #expect(EngineFix.hasEffect(teleports) { if case .park(WindowId(3), _) = $0 { return true }; return false })
        #expect(s.transition?.awaitingLanding == Set([WindowId(2), WindowId(3)]))

        // Unlanded reals hold the cover up.
        let (t, tfx) = Engine.reduce(s, .tick(dt: 1.0 / 120))
        #expect(EngineFix.hasEffect(tfx) { if case .setLayerFrame = $0 { return true }; return false })
        #expect(!tfx.contains(.endTransition(MonitorId(1))))
        s = t

        let (done, dfx) = EngineFix.drive(s)
        #expect(done.motion.isTransitioning == false)
        #expect(dfx.contains(.endTransition(MonitorId(1))))
        #expect(EngineFix.approxScalar(done.viewport.offset.current, 1000))
    }

    @Test func withTransitionOffAScrollSnapsAndCapturesNothing() {
        var config = EngineFix.fullWidth
        config.transitionMode = .off
        var (s, _) = EngineFix.run(EngineFix.booted(config: config), [
            .windowCreated(EngineFix.snapshot(1)),
            .windowCreated(EngineFix.snapshot(2)),
            .windowCreated(EngineFix.snapshot(3)),
        ])
        let (snapped, fx) = Engine.reduce(s, .command(.focus(.left)))
        s = snapped

        #expect(!s.motion.isTransitioning)
        #expect(!EngineFix.hasEffect(fx) { if case .capture = $0 { return true }; return false })
        #expect(!EngineFix.hasEffect(fx) { if case .beginTransition = $0 { return true }; return false })
        #expect(s.world.focusedWindow == WindowId(2))
        #expect(EngineFix.approxScalar(s.viewport.offset.current, 1000))
        #expect(EngineFix.placement(of: WindowId(2), in: fx) != nil)
    }

    @Test func withTransitionOffAnInViewFocusIsUnchanged() {
        var config = EngineFix.halfWidth
        config.transitionMode = .off
        var (s, _) = EngineFix.run(EngineFix.booted(config: config), [
            .windowCreated(EngineFix.snapshot(1)),
            .windowCreated(EngineFix.snapshot(2)),
        ])
        let (next, fx) = Engine.reduce(s, .command(.focus(.left)))
        s = next

        #expect(s.world.focusedWindow == WindowId(1))
        #expect(!s.motion.isTransitioning)
        #expect(EngineFix.approxScalar(s.viewport.offset.current, 0))
        #expect(fx.contains(.focus(WindowId(1))))
    }

    @Test func interruptRetargetsInFlightScrollWithoutOpeningASecondSession() {
        var (s, _) = EngineFix.run(EngineFix.booted(config: EngineFix.fullWidth), [
            .windowCreated(EngineFix.snapshot(1)),
            .windowCreated(EngineFix.snapshot(2)),
            .windowCreated(EngineFix.snapshot(3)),
        ])
        (s, _) = Engine.reduce(s, .command(.focus(.left)))
        (s, _) = EngineFix.drive(s)
        #expect(s.world.focusedWindow == WindowId(2))
        #expect(s.motion.isTransitioning == false)
        #expect(EngineFix.approxScalar(s.viewport.offset.current, 1000))

        (s, _) = Engine.reduce(s, .command(.focus(.right)))
        #expect(s.viewport.offset.target == 2000)
        for w in s.transition?.windows ?? [] { (s, _) = Engine.reduce(s, .captureReady(w)) }
        (s, _) = Engine.reduce(s, .coverOnScreen(MonitorId(1)))
        #expect(s.motion.isCovered(on: s.monitors.focused))
        for _ in 0..<6 { (s, _) = Engine.reduce(s, .tick(dt: 1.0 / 120)) }
        let vMid = s.viewport.offset.velocity
        let cMid = s.viewport.offset.current
        #expect(vMid != 0)
        #expect(cMid > 1000 && cMid < 2000)

        let (i, ifx) = Engine.reduce(s, .command(.focus(.left)))
        #expect(i.world.focusedWindow == WindowId(2))
        #expect(ifx.contains(.focus(WindowId(2))))
        #expect(i.motion.isTransitioning)
        #expect(i.motion.isCovered(on: i.monitors.focused))
        #expect(i.viewport.offset.target == 1000)
        #expect(i.viewport.offset.velocity == vMid)
        #expect(i.viewport.offset.current == cMid)
        #expect(EngineFix.capturedIds(in: ifx).isEmpty)
        #expect(EngineFix.hasEffect(ifx) { if case .setFrame(WindowId(2), _) = $0 { return true }; return false })
        #expect(i.transition?.awaitingLanding == Set([WindowId(2), WindowId(3)]))

        let (done, _) = EngineFix.drive(i)
        #expect(done.motion.isTransitioning == false)
        #expect(done.world.focusedWindow == WindowId(2))
        #expect(EngineFix.approxScalar(done.viewport.offset.current, 1000))
    }

    /// A window in the viewport with no layer is a window-shaped patch of wallpaper on the cover. The
    /// shoulder and the per-window capture gate (`TransitionSession.unboundWindows`) that prevent it
    /// only matter when captures take time, hence the latency. The press rates bracket reality: 4 frames
    /// (33 ms) is faster than a key repeat, 40 (333 ms) is a full settle.
    @Test(arguments: [4, 6, 10, 20, 40] as [Int], [4, 8] as [Int])
    func theCoverNeverShowsAHoleHoweverFastTheCommandsArrive(gapFrames: Int, captureLatency: Int) {
        for (command, settle) in Self.spammableCommands {
            let worst = Self.worstHoleWhileSpamming(command, settlingWith: settle, presses: 8,
                                                    gapFrames: gapFrames, captureLatency: captureLatency)
            #expect(worst == 0, "\(command) at \(gapFrames)-frame intervals, \(captureLatency)-frame captures")
        }
    }

    /// A shoulder is one column of lookahead. A scroll or resize never outruns it, but a structural edit
    /// re-orders the strip and can bring a column to the edge sooner, so the floor is captures no slower
    /// than one command interval.
    @Test(arguments: [6, 10, 15, 20, 30] as [Int])
    func theShoulderBuysAtLeastOneCommandIntervalOfRunway(gapFrames: Int) {
        for (command, settle) in Self.spammableCommands {
            let worst = Self.worstHoleWhileSpamming(command, settlingWith: settle, presses: 8,
                                                    gapFrames: gapFrames, captureLatency: gapFrames)
            #expect(worst == 0, "\(command) at \(gapFrames)-frame intervals and captures")
        }
    }

    @Test func aRetargetSweepsInANewWindowCapturesItAndGrowsTheCover() {
        var (s, _) = EngineFix.run(EngineFix.booted(config: EngineFix.fullWidth), [
            .windowCreated(EngineFix.snapshot(1)), .windowCreated(EngineFix.snapshot(2)),
            .windowCreated(EngineFix.snapshot(3)), .windowCreated(EngineFix.snapshot(4)),
        ])
        // w2 is the shoulder; w4 is the last column, so there's none to its right.
        (s, _) = Engine.reduce(s, .command(.focus(.left)))
        #expect(s.transition?.windows == [WindowId(2), WindowId(3), WindowId(4)])
        for w in s.transition?.windows ?? [] { (s, _) = Engine.reduce(s, .captureReady(w)) }
        (s, _) = Engine.reduce(s, .coverOnScreen(MonitorId(1)))
        #expect(s.motion.isCovered(on: s.monitors.focused))
        for _ in 0..<4 { (s, _) = Engine.reduce(s, .tick(dt: 1.0 / 120)) }

        // w2's pixels are already on the cover, so the widened scope newly names w1, the next shoulder.
        let (i, ifx) = Engine.reduce(s, .command(.focus(.left)))
        #expect(i.motion.isCovered(on: i.monitors.focused))
        #expect(EngineFix.capturedIds(in: ifx) == [WindowId(1)])
        #expect(i.transition?.windows == [WindowId(2), WindowId(3), WindowId(4), WindowId(1)])
        #expect(i.transition?.layerId(for: WindowId(2)) != nil)
        #expect(i.transition?.layerId(for: WindowId(1)) == nil)

        let (g, gfx) = Engine.reduce(i, .captureReady(WindowId(1)))
        let added: [LayerBinding] = gfx.compactMap { if case .extendCover(_, let b) = $0 { return b }; return nil }
            .flatMap { $0 }
        #expect(added.count == 1)
        #expect(added.first?.window == WindowId(1))
        let layer = try! #require(g.transition?.layerId(for: WindowId(1)))
        #expect(added.first?.layer == layer)
        #expect(!(g.transition?.bindings.dropLast().map(\.layer).contains(layer) ?? true))
        // Positioned in the run that creates it, so no frame shows it at its capture position.
        #expect(EngineFix.layerFrame(of: layer, in: gfx) != nil)

        let (done, _) = EngineFix.drive(g)
        #expect(done.motion.isTransitioning == false)
        #expect(done.world.focusedWindow == WindowId(2))
        #expect(EngineFix.approxScalar(done.viewport.offset.current, 1000))
    }

    @Test func aRetargetBeforeTheRaiseJoinsTheBatchInsteadOfGrowingTheCover() {
        var (s, _) = EngineFix.run(EngineFix.booted(config: EngineFix.fullWidth), [
            .windowCreated(EngineFix.snapshot(1)), .windowCreated(EngineFix.snapshot(2)),
            .windowCreated(EngineFix.snapshot(3)), .windowCreated(EngineFix.snapshot(4)),
        ])
        (s, _) = Engine.reduce(s, .command(.focus(.left)))       // opens the session; nothing captured
        let (i, ifx) = Engine.reduce(s, .command(.focus(.left))) // interrupt while still `.capturing`
        s = i

        #expect(EngineFix.capturedIds(in: ifx) == [WindowId(1)])      // the next shoulder along
        #expect(!s.motion.isCovered(on: s.monitors.focused))
        #expect(!EngineFix.hasEffect(ifx) { if case .setFrame = $0 { return true }; return false })

        var raiseFx: [Effect] = []
        for w in s.transition?.windows ?? [] {
            let (n, f) = Engine.reduce(s, .captureReady(w)); s = n; raiseFx += f
        }
        let bindings: [LayerBinding] = raiseFx
            .compactMap { if case .beginTransition(_, let b) = $0 { return b }; return nil }.flatMap { $0 }
        #expect(bindings.map(\.window) == [WindowId(2), WindowId(3), WindowId(4), WindowId(1)])
        #expect(!EngineFix.hasEffect(raiseFx) { if case .extendCover = $0 { return true }; return false })
    }

    @Test func aRefreshedCaptureRepaintsThatWindowsLayerAndNothingElse() throws {
        var (s, _) = EngineFix.run(EngineFix.booted(config: EngineFix.fullWidth), [
            .windowCreated(EngineFix.snapshot(1)), .windowCreated(EngineFix.snapshot(2)),
            .windowCreated(EngineFix.snapshot(3)),
        ])
        (s, _) = Engine.reduce(s, .command(.focus(.left)))
        for w in s.transition?.windows ?? [] { (s, _) = Engine.reduce(s, .captureReady(w)) }
        (s, _) = Engine.reduce(s, .coverOnScreen(MonitorId(1)))
        #expect(s.motion.isCovered(on: s.monitors.focused))

        let before = s
        let layer = try #require(s.transition?.layerId(for: WindowId(1)))
        let (after, fx) = Engine.reduce(s, .captureRefreshed(WindowId(1)))

        #expect(fx == [.refreshLayer(layer)])
        #expect(after.motion == before.motion)
    }

    /// The shell has already put those pixels in the store, and the raise will find them.
    @Test func aRefreshForAWindowWithNoLayerIsSilent() {
        var (s, _) = EngineFix.run(EngineFix.booted(config: EngineFix.fullWidth), [
            .windowCreated(EngineFix.snapshot(1)), .windowCreated(EngineFix.snapshot(2)),
            .windowCreated(EngineFix.snapshot(3)),
        ])
        (s, _) = Engine.reduce(s, .command(.focus(.left)))
        #expect(s.motion.isTransitioning && !s.motion.isCovered(on: s.monitors.focused))
        let (mid, midFx) = Engine.reduce(s, .captureRefreshed(WindowId(1)))
        #expect(midFx.isEmpty)
        #expect(mid.motion == s.motion)

        // With no session, which is where a batch outliving its cover lands.
        let idle = EngineFix.run(EngineFix.booted(config: EngineFix.fullWidth),
                                 [.windowCreated(EngineFix.snapshot(1))]).0
        #expect(!idle.motion.isTransitioning)
        let (after, fx) = Engine.reduce(idle, .captureRefreshed(WindowId(1)))
        #expect(fx.isEmpty)
        #expect(after.motion == idle.motion)
    }

    @Test func coverUnavailableAbandonsTheSessionAndSnaps() {
        var (s, _) = EngineFix.run(EngineFix.booted(config: EngineFix.fullWidth), [
            .windowCreated(EngineFix.snapshot(1)), .windowCreated(EngineFix.snapshot(2)),
        ])
        (s, _) = Engine.reduce(s, .command(.focus(.left)))
        #expect(s.motion.isTransitioning)
        let target = s.viewport.offset.target

        let (a, afx) = Engine.reduce(s, .coverUnavailable(MonitorId(1)))
        #expect(a.motion.isTransitioning == false)
        #expect(EngineFix.approxScalar(a.viewport.offset.current, target))
        #expect(EngineFix.placement(of: WindowId(1), in: afx) != nil)
        #expect(!EngineFix.hasEffect(afx) { if case .endTransition(MonitorId(1)) = $0 { return true }; return false })
    }

    /// Can't happen in practice; the reducer is total regardless.
    @Test func coverUnavailableNeverDropsARaisedCover() {
        var (s, _) = EngineFix.run(EngineFix.booted(config: EngineFix.fullWidth), [
            .windowCreated(EngineFix.snapshot(1)), .windowCreated(EngineFix.snapshot(2)),
        ])
        (s, _) = Engine.reduce(s, .command(.focus(.left)))
        for w in s.transition?.windows ?? [] { (s, _) = Engine.reduce(s, .captureReady(w)) }
        (s, _) = Engine.reduce(s, .coverOnScreen(MonitorId(1)))
        #expect(s.motion.isCovered(on: s.monitors.focused))

        let (a, afx) = Engine.reduce(s, .coverUnavailable(MonitorId(1)))
        #expect(a.motion.isCovered(on: a.monitors.focused))
        #expect(afx.isEmpty)
    }

    // Stills for the next cover

    /// A head batch films each window at its size before the transition, so one the transition resized
    /// would have no stand-in next time.
    @Test func theCoverComingDownNamesTheSizesWindowsRestAt() throws {
        let config = EngineFix.laddered(Config(coverMode: .immediate))
        let (built, builtFx) = EngineFix.run(EngineFix.booted(config: config),
                                             (1...2).map { .windowCreated(EngineFix.snapshot($0)) })
        let (resized, fx) = EngineFix.run(EngineFix.settle(built, builtFx), [.command(.cycleWidth)])
        let settled = EngineFix.settle(resized, fx)
        let focused = try #require(settled.world.focusedWindow)

        let (_, out) = Engine.reduce(settled, .crossfadeDone(MonitorId(1)))
        let kept = try #require(Self.keptStills(out, on: MonitorId(1)))
        #expect(kept[focused] == settled.world.windows[focused]?.frame.size)
    }

    /// The next cover's scope before it has a direction.
    @Test func theCoverComingDownNamesAShoulderAndNothingFurther() throws {
        let config = EngineFix.laddered(Config(coverMode: .immediateFresh))
        let (built, fx) = EngineFix.run(EngineFix.booted(config: config),
                                        (1...6).map { .windowCreated(EngineFix.snapshot($0)) })
        let settled = EngineFix.settle(built, fx)
        let (_, out) = Engine.reduce(settled, .crossfadeDone(MonitorId(1)))
        let kept = try #require(Self.keptStills(out, on: MonitorId(1)))

        let metrics = try #require(settled.metrics(of: MonitorId(1)))
        let offset = settled.motion.offset(of: MonitorId(1)).current
        let visible = Set(settled.layout.visibleWindowIds(scrollOffset: offset, metrics: metrics))
        #expect(visible.isSubset(of: Set(kept.keys)))
        #expect(kept.count == visible.count + 1, "the strip ends on the right, so one shoulder")
    }

    /// The set it replaces may name windows since moved elsewhere, which `immediate-fresh` would go on
    /// filming.
    @Test func aDisplayWithNothingOnItNamesAnEmptySet() throws {
        let config = EngineFix.laddered(Config(coverMode: .immediate))
        let (_, out) = Engine.reduce(EngineFix.booted(config: config), .crossfadeDone(MonitorId(1)))
        #expect(try #require(Self.keptStills(out, on: MonitorId(1))).isEmpty)
    }

    /// Only a mode that stands in matches by size, so only one that does asks.
    @Test func anExactCoverKeepsNothingOnTheWayDown() {
        let config = EngineFix.laddered(Config())
        let (built, builtFx) = EngineFix.run(EngineFix.booted(config: config),
                                             (1...2).map { .windowCreated(EngineFix.snapshot($0)) })
        let (resized, fx) = EngineFix.run(EngineFix.settle(built, builtFx), [.command(.cycleWidth)])
        let (_, out) = Engine.reduce(EngineFix.settle(resized, fx), .crossfadeDone(MonitorId(1)))
        #expect(!out.contains { if case .keepStills = $0 { true } else { false } })
    }

    static func keptStills(_ effects: [Effect], on monitor: MonitorId) -> [WindowId: Size]? {
        effects.lazy.compactMap { effect -> [WindowId: Size]? in
            if case .keepStills(monitor, let kept) = effect { kept } else { nil }
        }.first
    }
}
