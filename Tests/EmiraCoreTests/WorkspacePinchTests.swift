import Foundation
import Testing
@testable import EmiraCore

// `[animation] workspace = "pinch"`, driven through the reducer: which switches pinch, what a pinching
// cover draws each frame, and what it leaves alone.

@Suite struct WorkspacePinchTests {

    static let pinch: Config = {
        var config = EngineFix.halfWidth
        config.workspaceSwitch = .pinch
        return config
    }()

    private let home = WorkspaceName.first
    private let other = WorkspaceName("2")!
    private let display = MonitorId(1)

    /// Two workspaces, two windows each, at rest and focused on `home`.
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

    /// One frame a pinching cover drew on `display`: its scale, and each layer's opacity and rect.
    struct Frame {
        var scale: Double
        var opacity: [LayerId: Double] = [:]
        var rect: [LayerId: Rect] = [:]
    }

    /// The frames in a stream, split where each begins — at its scale.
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

    /// Which layer stands for which window, as the cover was raised.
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

    private func pinches(_ fx: [Effect]) -> Bool {
        fx.contains { if case .setCoverScale = $0 { return true }; return false }
    }

    // A switch

    /// **The strips dissolve where they stand.** Nothing on either is put in motion, the workspace
    /// being left is drawn where it was on screen, and the two are never drawn at once.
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
            #expect(out == 0 || into == 0, "both workspaces drawn at once: \(out), \(into)")
        }
    }

    /// Down and back: the strip shrinks toward its floor, and the cover holds until it is full size again,
    /// the arriving workspace whole and the one left gone.
    @Test func theCoverHoldsUntilThePinchHasPoppedBack() throws {
        let s = twoWorkspaces()
        let (next, commandFx) = Engine.reduce(s, .command(.focusWorkspace(.name(other))))
        let (after, fx) = EngineFix.settleRecording(next, commandFx)
        #expect(!after.motion.isTransitioning)

        let drawn = frames(in: fx, on: display)
        let floor = 1 - 2 * Pinch.inset / EngineFix.displayFrame.width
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

    /// **A window the edit moves across travels whole**: `move-to-workspace-and-focus` carries it from
    /// where it was to where it lands, opaque, while both strips dissolve around it.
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
    }

    /// **A switch landing mid-pinch never jumps**: there and straight back, no layer's opacity steps
    /// further in one frame than a fade ever does on its own.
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

    // What does not pinch

    @Test func theDefaultStillSlides() {
        let s = twoWorkspaces(EngineFix.halfWidth)
        let (next, commandFx) = Engine.reduce(s, .command(.focusWorkspace(.name(other))))
        let (_, fx) = EngineFix.settleRecording(next, commandFx)
        #expect(!pinches(fx))
        #expect(!fx.contains { if case .setLayerOpacity = $0 { return true }; return false })
    }

    /// `snap` has nothing to animate, so there is nothing to pinch.
    @Test func snapNeverPinches() {
        var config = Self.pinch
        config.transitionMode = .snap
        let s = twoWorkspaces(config)
        let (next, commandFx) = Engine.reduce(s, .command(.focusWorkspace(.name(other))))
        let (_, fx) = EngineFix.settleRecording(next, commandFx)
        #expect(!pinches(fx))
    }

    // Two displays

    static let fullWidthPinch: Config = {
        var config = MonitorSessionTests.fullWidth
        config.workspaceSwitch = .pinch
        return config
    }()

    /// Moving to another display changes what no display shows, so nothing pinches.
    @Test func aDisplayWhoseWorkspaceStaysPutDoesNotPinch() {
        let s = MonitorSessionTests.sendToRight(MonitorSessionTests.desktop(2, config: Self.fullWidthPinch))
        let (next, commandFx) = Engine.reduce(s, .command(.focusMonitor(.index(2))))
        let (_, fx) = EngineFix.settleRecording(next, commandFx)
        #expect(!pinches(fx))
    }

    /// **Each display pinches its own change.** The display a workspace reaches dissolves it in; the one
    /// it left has none of it to draw by then, as under a slide, and dissolves in what it falls back to.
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
