import Foundation
import Testing
import EmiraMotion
@testable import EmiraCore

enum EngineFix {

    static let displayFrame = Rect(x: 0, y: 0, width: 1000, height: 800)

    /// Two columns fill the display exactly, so a third is unambiguously off view.
    static let halfWidth = Config(widthPresets: PresetCycle([.proportion(0.5)]))

    /// Snapping, so the reals move in the command's own batch rather than at the cover's raise.
    static let halfWidthSnap = Config(widthPresets: PresetCycle([.proportion(0.5)]),
                                      coverMode: .off)

    /// One column is the viewport, so every focus change across columns scrolls.
    static let fullWidth = Config(widthPresets: PresetCycle([.proportion(1.0)]))

    /// Without `fullscreen-when-alone`, which would answer for a lone column before the verb under
    /// test could.
    static func laddered(_ config: Config = Config()) -> Config {
        var laddered = config
        laddered.fullscreenWhenAlone = false
        return laddered
    }

    static func stacked(_ config: Config = Config()) -> Config {
        var stacked = config
        stacked.defaultLayout = .stack
        return stacked
    }

    static func booted(config: Config = Config(), display: Rect = displayFrame) -> State {
        let (s, _) = Engine.reduce(State(config: config),
                                   .screensChanged([MonitorInfo(id: MonitorId(1), frame: display)]))
        return s
    }

    static func snapshot(_ raw: UInt64, bundle: String = "com.test.app", title: String = "w",
                         role: WindowRole = .standard, frame: Rect = Rect(x: 300, y: 300, width: 200, height: 200),
                         wasAlreadyOpen: Bool = false) -> WindowSnapshot {
        WindowSnapshot(id: WindowId(raw), bundleId: bundle, title: title, role: role, frame: frame,
                       wasAlreadyOpen: wasAlreadyOpen)
    }

    /// Acks every capture, raise, write and focus, then ticks until nothing is transitioning.
    static func settle(_ start: State, _ effects: [Effect] = []) -> State {
        settleRecording(start, effects).state
    }

    /// Also returns every effect emitted on the way, since most of a transition's writes come after its
    /// first event.
    static func settleRecording(_ start: State,
                                _ effects: [Effect] = []) -> (state: State, effects: [Effect]) {
        var s = start
        var queue = effects
        var emitted = effects
        for _ in 0..<4000 {
            var feedback: [Event] = []
            for effect in queue {
                switch effect {
                case .capture(_, let w, _): feedback.append(.captureReady(w))
                case .beginTransition(let m, _): feedback.append(.coverOnScreen(m))
                case .setFrame(let w, _), .park(let w, _): feedback.append(.axLanded(w))
                // The app's echo is what records the activation in `World.focusedAt`, and so in
                // `StackOrder`; acked as `MockExecutor` acks it.
                case .focus(let w), .restoreFocus(let w):
                    feedback.append(.focusChanged(w, origin: .ours))
                case .confirmFocus(let w, _, _):
                    feedback.append(.focusChanged(w, origin: .ours))
                    feedback.append(.focusConfirmed(w))
                default: continue
                }
            }
            queue = []
            if feedback.isEmpty {
                guard s.motion.isTransitioning else { return (s, emitted) }
                feedback = [.tick(dt: 1.0 / 120)]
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

    static func world(_ count: UInt64, config: Config = Config()) -> State {
        var s = booted(config: config)
        for raw in 1...count {
            let (next, fx) = Engine.reduce(s, .windowCreated(snapshot(raw)))
            s = settle(next, fx)
        }
        return s
    }

    /// An arrival that opens a transition is settled before the next event, so building a world never
    /// leaves a half-raised cover; one joining a transition in flight is left alone.
    static func run(_ start: State, _ events: [Event]) -> (State, [Effect]) {
        var s = start
        var effects: [Effect] = []
        for e in events {
            let wasIdle = !s.motion.isTransitioning
            let (next, fx) = Engine.reduce(s, e)
            s = next
            effects += fx
            if wasIdle, isArrival(e), s.motion.isTransitioning { s = settle(s, fx) }
        }
        return (s, effects)
    }

    static func isArrival(_ event: Event) -> Bool {
        switch event {
        case .windowCreated, .windowDeminimized, .windowUnhidden: return true
        default: return false
        }
    }

    static func approx(_ a: Rect, _ b: Rect, tol: Double = 0.01) -> Bool {
        abs(a.minX - b.minX) <= tol && abs(a.minY - b.minY) <= tol &&
        abs(a.width - b.width) <= tol && abs(a.height - b.height) <= tol
    }

    static func placement(of id: WindowId, in effects: [Effect]) -> Rect? {
        for e in effects {
            switch e {
            case .setFrame(let w, let r) where w == id: return r
            case .park(let w, let r) where w == id: return r
            default: continue
            }
        }
        return nil
    }

    static func approxScalar(_ a: Double, _ b: Double, tol: Double = 0.5) -> Bool { abs(a - b) <= tol }

    static func capturedIds(in fx: [Effect]) -> [WindowId] {
        fx.compactMap { if case .capture(_, let w, _) = $0 { return w }; return nil }
    }

    static func layerFrame(of layer: LayerId, in fx: [Effect]) -> Rect? {
        var found: Rect?
        for e in fx { if case .setLayerFrame(let l, let r) = e, l == layer { found = r } }
        return found
    }

    static func hasEffect(_ fx: [Effect], _ predicate: (Effect) -> Bool) -> Bool { fx.contains(where: predicate) }

    /// A dismissal on `monitor`, at whatever fade it was priced.
    static func dismisses(_ monitor: MonitorId?, in fx: [Effect]) -> Bool {
        fx.contains { if case .endTransition(monitor, _) = $0 { true } else { false } }
    }

    /// The fade the dismissal on `monitor` was priced at.
    static func fade(on monitor: MonitorId?, in fx: [Effect]) -> Double? {
        for effect in fx { if case .endTransition(monitor, let fade) = effect { return fade } }
        return nil
    }

    /// Closes every open transition from any point in it. Unlike `settle`, it acks only what the
    /// transitions wait on.
    static func drive(_ start: State) -> (State, [Effect]) {
        var s = start
        var fx: [Effect] = []
        func feed(_ e: Event) { let (n, f) = Engine.reduce(s, e); s = n; fx += f }

        for monitor in s.motion.transitioningMonitors {
            for w in s.motion.transition(of: monitor)?.windows ?? [] { feed(.captureReady(w)) }
            feed(.coverOnScreen(monitor))
        }
        for monitor in s.motion.transitioningMonitors {
            for w in s.motion.transition(of: monitor)?.awaitingLanding ?? [] { feed(.axLanded(w)) }
        }
        var guardCount = 0
        while s.motion.isTransitioning && guardCount < 5000 {
            feed(.tick(dt: 1.0 / 120))
            guardCount += 1
        }
        return (s, fx)
    }

    /// Effects are answered a fixed number of frames later while events keep arriving, which `drive`,
    /// answering at once, can't show.
    struct LatentWorld {
        var state: State
        var frame = 0
        let captureLatency: Int
        let axLatency = 2
        /// A raise reaches the glass a refresh after it's committed.
        let coverLatency = 1
        var inbox: [Int: [Event]] = [:]

        init(_ state: State, captureLatency: Int) {
            self.state = state
            self.captureLatency = captureLatency
        }

        mutating func send(_ event: Event) {
            let (next, fx) = Engine.reduce(state, event)
            state = next
            for e in fx {
                switch e {
                case .capture(_, let w, _):
                    inbox[frame + captureLatency, default: []].append(.captureReady(w))
                case .beginTransition(let m, _):
                    inbox[frame + coverLatency, default: []].append(.coverOnScreen(m))
                case .setFrame(let w, _), .park(let w, _):
                    inbox[frame + axLatency, default: []].append(.axLanded(w))
                default: break
                }
            }
        }

        mutating func step() {
            for e in inbox.removeValue(forKey: frame) ?? [] { send(e) }
            send(.tick(dt: 1.0 / 120))
            frame += 1
        }

        /// How far the cover shows wallpaper where a window has no layer, as the shorter side of the
        /// worst exposed rectangle: a workspace a screen above or below overlaps horizontally all the
        /// while. Zero until the cover is up.
        func hole() -> Double {
            guard let monitor = state.monitors.focused, state.motion.isCovered(on: monitor),
                  let metrics = state.metrics() else { return 0 }
            let view = metrics.workingArea
            let frames = state.workspaces.naturalFrames(
                shown: state.monitors.shown,
                among: state.monitors.owned,
                scrollOffset: state.viewport.offset.current,
                metrics: metrics,
                widths: state.motion.currentColumnWidths)
            var worst = 0.0
            for id in state.workspaces.allWindowIds where state.motion.layerIds(for: id).isEmpty {
                guard let natural = frames[id] else { continue }
                // Exactly the rect `Engine.emitLayerFrames` would blit, if this window had a layer.
                let f = natural.displaced(by: state.motion.displacement(of: id))
                let width = min(min(f.maxX, view.maxX) - max(f.minX, view.minX), view.width)
                let height = min(min(f.maxY, view.maxY) - max(f.minY, view.minY), view.height)
                guard width > 0, height > 0 else { continue }
                worst = max(worst, min(width, height))
            }
            return worst
        }
    }

    static func oneThirdSnap() -> State {
        let config = Config(widthPresets: PresetCycle([.proportion(1.0 / 3.0)]),
                            fullscreenWhenAlone: false, coverMode: .off)
        return Self.run(Self.booted(config: config),
                        [.windowCreated(Self.snapshot(1))]).0
    }

    static func width(_ s: State, _ index: Int = 0) -> Double {
        s.layout.resolvedWidth(of: s.layout.columns[index], metrics: s.metrics()!)
    }

    static let third = 1000.0 / 3.0

}
