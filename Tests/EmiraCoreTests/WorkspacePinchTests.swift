import Foundation
import Testing
@testable import EmiraCore

@Suite struct WorkspacePinchTests {

    static let pinch: Config = {
        var config = EngineFix.halfWidth
        config.workspaceStyle = .pinch
        return config
    }()

    private let home = WorkspaceName.first
    private let other = WorkspaceName("2")!
    private let display = MonitorId(1)

    private func twoWorkspaces(_ config: Config = pinch) -> State {
        var s = EngineFix.world(4, config: config)
        for _ in 0..<2 { s = settled(s, .moveToWorkspace(.name(other))) }
        s = settled(s, .focusWorkspace(.name(other)))
        s = settled(s, .focusWorkspace(.name(home)))
        #expect(s.workspaces[home].allWindowIds.count == 2)
        #expect(s.workspaces[other].allWindowIds.count == 2)
        #expect(!s.motion.isTransitioning)
        return s
    }

    private func settled(_ s: State, _ command: Command) -> State {
        let (next, fx) = Engine.reduce(s, .command(command))
        return EngineFix.settle(next, fx)
    }

    /// `EngineFix.settleRecording`, stopping after `ticks` ticks — for a command landing mid-pinch.
    private func drive(_ start: State, _ effects: [Effect], ticks: Int) -> (State, [Effect]) {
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
        return (s, emitted)
    }

    struct Frame {
        var scale: Double
        var opacity: [LayerId: Double] = [:]
        var rect: [LayerId: Rect] = [:]
    }

    /// Each frame begins at its `setCoverScale`.
    private func frames(in fx: [Effect], on monitor: MonitorId) -> [Frame] {
        var frames: [Frame] = []
        var mine = false
        for effect in fx {
            switch effect {
            case .setCoverScale(let m, let scale):
                mine = m == monitor
                if mine { frames.append(Frame(scale: scale)) }
            case .setLayerOpacity(let layer, let opacity) where mine:
                frames[frames.count - 1].opacity[layer] = opacity
            case .setLayerFrame(let layer, let rect) where mine:
                frames[frames.count - 1].rect[layer] = rect
            default:
                continue
            }
        }
        return frames
    }

    private func layers(in fx: [Effect], on monitor: MonitorId) -> [WindowId: LayerId] {
        var layers: [WindowId: LayerId] = [:]
        for case .beginTransition(let m, let bindings) in fx where m == monitor {
            for binding in bindings { layers[binding.window] = binding.layer }
        }
        for case .extendCover(let m, let bindings) in fx where m == monitor {
            for binding in bindings { layers[binding.window] = binding.layer }
        }
        return layers
    }

    private func zOrder(in fx: [Effect], on monitor: MonitorId) -> [LayerId] {
        var order: [LayerId] = []
        for effect in fx {
            switch effect {
            case .beginTransition(let m, let bindings) where m == monitor:
                order = bindings.map(\.layer)
            case .extendCover(let m, let bindings) where m == monitor:
                order += bindings.map(\.layer)
            case .elevateLayer(let layer) where order.contains(layer):
                order.removeAll { $0 == layer }
                order.append(layer)
            default:
                continue
            }
        }
        return order
    }

    private func isAbove(_ upper: [LayerId], _ lower: [LayerId], in order: [LayerId]) -> Bool {
        let top = lower.compactMap { order.firstIndex(of: $0) }.max() ?? -1
        return upper.allSatisfy { (order.firstIndex(of: $0) ?? -1) > top }
    }

    private func pinches(_ fx: [Effect]) -> Bool {
        fx.contains { if case .setCoverScale = $0 { return true }; return false }
    }

    // A switch

    @Test func aSwitchDissolvesWhereTheStripsStandRatherThanSliding() throws {
        let s = twoWorkspaces()
        let leaving = s.workspaces[home].allWindowIds
        let arriving = s.workspaces[other].allWindowIds
        let before = Dictionary(uniqueKeysWithValues: leaving.map { ($0, s.world.windows[$0]!.frame) })

        let (next, commandFx) = Engine.reduce(s, .command(.focusWorkspace(.name(other))))
        for id in leaving + arriving {
            #expect(next.motion.windowAnimator(id) == nil, "\(id) was put in motion")
        }
        let (_, fx) = EngineFix.settleRecording(next, commandFx)
        let layers = layers(in: fx, on: display)
        let drawn = frames(in: fx, on: display)
        let first = try #require(drawn.first)

        for id in leaving {
            let layer = try #require(layers[id])
            #expect(first.opacity[layer] == 1)
            #expect(EngineFix.approx(try #require(first.rect[layer]), before[id]!, tol: 0.5),
                    "\(id) was not drawn where it stood")
        }
        for id in arriving {
            let layer = try #require(layers[id])
            #expect(first.opacity[layer] == 0)
            let rect = try #require(first.rect[layer])
            #expect(rect.minY >= 0 && rect.minY < EngineFix.displayFrame.height,
                    "\(id) is drawn a screen away, as a slide would")
        }
        for frame in drawn {
            let out = leaving.compactMap { layers[$0].flatMap { frame.opacity[$0] } }.max() ?? 0
            let into = arriving.compactMap { layers[$0].flatMap { frame.opacity[$0] } }.max() ?? 0
            #expect(out == 1 || into == 1, "the wallpaper showed through: \(out), \(into)")
        }
    }

    @Test func theCoverHoldsUntilThePinchHasPoppedBack() throws {
        let s = twoWorkspaces()
        let (next, commandFx) = Engine.reduce(s, .command(.focusWorkspace(.name(other))))
        let (after, fx) = EngineFix.settleRecording(next, commandFx)
        #expect(!after.motion.isTransitioning)

        let drawn = frames(in: fx, on: display)
        let floor = 1 - 2 * WorkspacePinch().depth / EngineFix.displayFrame.width
        #expect(drawn.map(\.scale).min()! < 1 - (1 - floor) / 2, "it never shrank")

        let last = try #require(drawn.last)
        #expect(abs(last.scale - 1) * EngineFix.displayFrame.width / 2 <= 0.5)
        let layers = layers(in: fx, on: display)
        for id in s.workspaces[other].allWindowIds { #expect(last.opacity[layers[id]!] == 1) }
        for id in s.workspaces[home].allWindowIds { #expect(last.opacity[layers[id]!] == 0) }

        // The last frame is drawn before the cover comes down, never after.
        let lastScale = try #require(fx.lastIndex { if case .setCoverScale = $0 { return true }; return false })
        let end = try #require(fx.firstIndex { if case .endTransition = $0 { return true }; return false })
        #expect(lastScale < end)
    }

    @Test func aWindowCarriedAcrossTravelsWhole() throws {
        let s = twoWorkspaces()
        let mover = try #require(s.world.focusedWindow)
        let (next, commandFx) = Engine.reduce(s, .command(.moveToWorkspaceAndFocus(.name(other))))
        #expect(next.motion.windowAnimator(mover) != nil, "the mover was not put in motion")
        for id in s.workspaces[home].allWindowIds + s.workspaces[other].allWindowIds where id != mover {
            #expect(next.motion.windowAnimator(id) == nil, "\(id) was put in motion")
        }

        let (_, fx) = EngineFix.settleRecording(next, commandFx)
        let layer = try #require(layers(in: fx, on: display)[mover])
        let drawn = frames(in: fx, on: display)
        #expect(!drawn.isEmpty)
        for frame in drawn { #expect(frame.opacity[layer] == 1) }
        // Whole, and over both workspaces, the one it joins included.
        #expect(zOrder(in: commandFx + fx, on: display).last == layer)
    }

    /// While the fades overlap, that is what makes them a cross-fade rather than both thinning to the
    /// wallpaper.
    @Test func theArrivingWorkspaceIsDrawnOverTheOneLeaving() {
        let s = twoWorkspaces()
        let (next, commandFx) = Engine.reduce(s, .command(.focusWorkspace(.name(other))))
        let (_, fx) = EngineFix.settleRecording(next, commandFx)
        let layers = layers(in: fx, on: display)
        let leaving = s.workspaces[home].allWindowIds.compactMap { layers[$0] }
        let arriving = s.workspaces[other].allWindowIds.compactMap { layers[$0] }
        #expect(leaving.count == 2 && arriving.count == 2)
        #expect(isAbove(arriving, leaving, in: zOrder(in: commandFx + fx, on: display)))
    }

    @Test func aSwitchBackDrawsTheWorkspaceComingBackOnTop() {
        let s = twoWorkspaces()
        let (next, commandFx) = Engine.reduce(s, .command(.focusWorkspace(.name(other))))
        let (mid, firstFx) = drive(next, commandFx, ticks: 12)
        let (back, backFx) = Engine.reduce(mid, .command(.focusWorkspace(.name(home))))
        let (_, restFx) = EngineFix.settleRecording(back, backFx)
        let fx = commandFx + firstFx + backFx + restFx
        let layers = layers(in: fx, on: display)
        let returning = s.workspaces[home].allWindowIds.compactMap { layers[$0] }
        let leaving = s.workspaces[other].allWindowIds.compactMap { layers[$0] }
        #expect(isAbove(returning, leaving, in: zOrder(in: fx, on: display)))
    }

    // `[animation.workspace.pinch]`

    @Test func theSettingsReachThePinch() throws {
        var config = Self.pinch
        config.workspacePinch = WorkspacePinch(depth: 40, dampingRatio: 0.9, duration: 0.8, overlap: 0.5)
        let s = twoWorkspaces(config)
        let (next, _) = Engine.reduce(s, .command(.focusWorkspace(.name(other))))
        let session = try #require(next.motion.transition(of: display))
        let width = try #require(next.metrics(of: display)).workingArea.width
        #expect(session.pinch?.timeline
                == Pinch(switching: config.workspacePinch, width: width, interrupting: nil).timeline)
        let dissolve = try #require(session.dissolve)
        #expect(dissolve.fadeIn == Dissolve(from: home, to: other, movers: [], settings: config.workspacePinch,
                                             interrupting: nil).fadeIn)
    }

    /// A pinch that changed course halfway would jump.
    @Test func aReloadMidPinchLeavesTheRunningPinchAlone() throws {
        let s = twoWorkspaces()
        let (next, commandFx) = Engine.reduce(s, .command(.focusWorkspace(.name(other))))
        let (mid, _) = drive(next, commandFx, ticks: 10)
        let running = try #require(mid.motion.transition(of: display)?.pinch)
        var reloaded = Self.pinch
        reloaded.workspacePinch = WorkspacePinch(depth: 0, dampingRatio: 1, duration: 2, overlap: 1)
        let (after, _) = Engine.reduce(mid, .configChanged(reloaded))
        #expect(after.motion.transition(of: display)?.pinch?.timeline == running.timeline)
    }

    @Test func aSecondSwitchMidPinchCarriesEveryLayerOn() {
        let s = twoWorkspaces()
        for landing in [6, 14, 20, 30] {
            let (next, commandFx) = Engine.reduce(s, .command(.focusWorkspace(.name(other))))
            let (mid, firstFx) = drive(next, commandFx, ticks: landing)
            #expect(mid.motion.transition(of: display)?.pinch != nil, "no pinch at tick \(landing)")
            let (back, backFx) = Engine.reduce(mid, .command(.focusWorkspace(.name(home))))
            let (after, restFx) = EngineFix.settleRecording(back, backFx)
            #expect(!after.motion.isTransitioning)
            #expect(after.monitors.shown == home)

            let drawn = frames(in: firstFx + restFx, on: display)
            for (previous, frame) in zip(drawn, drawn.dropFirst()) {
                for (layer, opacity) in frame.opacity {
                    guard let was = previous.opacity[layer] else { continue }
                    #expect(abs(opacity - was) < 0.2,
                            "layer \(layer.raw) jumped \(was) → \(opacity) landing at tick \(landing)")
                }
            }
        }
    }

    // The switch's style, apart from the strip's

    /// Full-width, so the window Cmd-Tab names on the other workspace is off screen there.
    private func cmdTabAcross(_ config: Config) throws -> State {
        let s = twoWorkspaces(config)
        let parked = s.workspaces[lastFocusOf: other]
        let target = try #require(s.workspaces[other].allWindowIds.first { $0 != parked })
        let (next, _) = Engine.reduce(s, .focusChanged(target, origin: .system))
        #expect(next.monitors.shown == other)
        #expect(next.world.focusedWindow == target)
        return next
    }

    /// The workspaces' travel is the switch's, and the aim at the window is the strip's own.
    @Test func aSnappedSwitchAppearsAtOnceAndTheStripStillSlidesToTheWindow() throws {
        var config = EngineFix.fullWidth
        config.workspaceStyle = .snap
        let next = try cmdTabAcross(config)
        #expect(next.motion.windowAnimators.isEmpty, "no workspace travelled")
        let offset = next.motion.offset(of: display)
        #expect(!EngineFix.approxScalar(offset.current, offset.target), "the strip didn't slide")
    }

    @Test func aSlidingSwitchOverASnappedStripMovesOnlyTheWorkspaces() throws {
        var config = EngineFix.fullWidth
        config.windowStyle = .snap
        let next = try cmdTabAcross(config)
        #expect(!next.motion.windowAnimators.isEmpty, "the workspaces didn't travel")
        let offset = next.motion.offset(of: display)
        #expect(EngineFix.approxScalar(offset.current, offset.target), "the strip slid")
    }

    @Test func aSnappedSwitchThatScrollsNothingLeavesQuickly() {
        var config = EngineFix.halfWidth
        config.workspaceStyle = .snap
        let s = twoWorkspaces(config)
        let (next, fx) = Engine.reduce(s, .command(.focusWorkspace(.name(other))))
        #expect(next.motion.isTransitioning, "a snapped switch is still covered")
        let (after, all) = EngineFix.settleRecording(next, fx)
        #expect(after.monitors.shown == other)
        #expect(EngineFix.fade(on: display, in: all) == Motion.snappedFade)
    }

    /// Its workspaces are drawn where they stand rather than at a dissolve's presences, and the pinch
    /// running pops back on its own.
    @Test func aSwitchThatDoesNotPinchEndsARunningDissolve() throws {
        let s = twoWorkspaces()
        let (next, commandFx) = Engine.reduce(s, .command(.focusWorkspace(.name(other))))
        let (mid, _) = drive(next, commandFx, ticks: 10)
        #expect(mid.motion.transition(of: display)?.dissolve != nil)
        var reloaded = Self.pinch
        reloaded.workspaceStyle = .slide
        let (slid, _) = Engine.reduce(mid, .configChanged(reloaded))
        let (back, backFx) = Engine.reduce(slid, .command(.focusWorkspace(.name(home))))
        #expect(back.motion.transition(of: display)?.dissolve == nil)
        let (after, fx) = EngineFix.settleRecording(back, backFx)
        #expect(!after.motion.isTransitioning)
        #expect(!fx.contains { if case .setLayerOpacity = $0 { return true }; return false })
    }

    // What does not pinch

    @Test func theDefaultStillSlides() {
        let s = twoWorkspaces(EngineFix.halfWidth)
        let (next, commandFx) = Engine.reduce(s, .command(.focusWorkspace(.name(other))))
        let (_, fx) = EngineFix.settleRecording(next, commandFx)
        #expect(!pinches(fx))
        #expect(!fx.contains { if case .setLayerOpacity = $0 { return true }; return false })
    }

    @Test func snapNeverPinches() {
        var config = Self.pinch
        config.snapAll = true
        let s = twoWorkspaces(config)
        let (next, commandFx) = Engine.reduce(s, .command(.focusWorkspace(.name(other))))
        let (_, fx) = EngineFix.settleRecording(next, commandFx)
        #expect(!pinches(fx))
    }

    // Two displays

    static let fullWidthPinch: Config = {
        var config = MonitorSessionTests.fullWidth
        config.workspaceStyle = .pinch
        return config
    }()

    @Test func aDisplayWhoseWorkspaceStaysPutDoesNotPinch() {
        let s = MonitorSessionTests.sendToRight(MonitorSessionTests.desktop(2, config: Self.fullWidthPinch))
        let (next, commandFx) = Engine.reduce(s, .command(.focusMonitor(.index(2))))
        let (_, fx) = EngineFix.settleRecording(next, commandFx)
        #expect(!pinches(fx))
    }

    @Test func handingAWorkspaceAcrossPinchesBothDisplays() throws {
        var s = MonitorSessionTests.sendToRight(MonitorSessionTests.desktop(3, config: Self.fullWidthPinch))
        // An occupied address of the left display's own, which is what it falls back to.
        let fallback = WorkspaceName("3")!
        s = settled(s, .moveToWorkspace(.name(fallback)))
        #expect(s.monitors.monitor(of: fallback) == MonitorSessionTests.left)

        let (next, commandFx) = Engine.reduce(s, .command(.moveWorkspaceToMonitor(.index(2))))
        let (after, fx) = EngineFix.settleRecording(next, commandFx)
        #expect(after.monitors.shown(on: MonitorSessionTests.left) == fallback)
        #expect(!after.motion.isTransitioning)
        #expect(!frames(in: fx, on: MonitorSessionTests.left).isEmpty, "the display left did not pinch")
        #expect(!frames(in: fx, on: MonitorSessionTests.right).isEmpty, "the display reached did not pinch")
    }
}
