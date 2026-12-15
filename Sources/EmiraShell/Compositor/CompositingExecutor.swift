import Foundation
import EmiraCore

/// Layer calls are no-ops for an absent layer.
@MainActor
public protocol CoverSurface: AnyObject {
    /// `bindings` are bottom to top. `onScreen` fires at most once, when the display has shown the
    /// cover, and never for one replaced or faded first.
    func raiseCover(_ bindings: [LayerBinding], onScreen: @escaping @MainActor () -> Void)

    /// Above everything already there; a binding already present is skipped.
    func extendCover(_ bindings: [LayerBinding])

    /// Holds for later raises too, so a cover raised over a standing pin never draws over it.
    func setClearing(_ pins: [PinnedFrame])

    func setLayerFrame(_ layer: LayerId, to rect: Rect)

    func setLayerOpacity(_ layer: LayerId, to opacity: Double)

    /// About the display's centre, the desktop behind still. Every raise starts at `1`.
    func setScale(_ scale: Double)

    /// Until the next `setLayerFrame`.
    func hideLayer(_ layer: LayerId)

    /// Cross-fades to the window's own still, landed since the cover was built; geometry is untouched.
    func refreshLayer(_ layer: LayerId)

    /// Animates every stand-in to the veil the desktop now draws its window at.
    func refreshVeils()

    func elevate(_ layer: LayerId)

    /// Outside the frame: a window-alpha animation, not a layer blit.
    func dismiss(over duration: TimeInterval, completion: @escaping @MainActor () -> Void)

    /// Bottom to top, including windows it shows nowhere, at opacity `0`. Whether the cover is up is
    /// the plane's to say.
    var drawn: [DrawnWindow] { get }
}

@MainActor
public protocol CoverPlane: AnyObject {
    func beginFrame()
    func endFrame()
    func raiseCover(on monitor: MonitorId, _ bindings: [LayerBinding],
                    onScreen: @escaping @MainActor () -> Void)
    func extendCover(on monitor: MonitorId, _ bindings: [LayerBinding])
    func setClearing(on monitor: MonitorId, _ pins: [PinnedFrame])
    func setLayerFrame(_ layer: LayerId, to rect: Rect)
    func setLayerOpacity(_ layer: LayerId, to opacity: Double)
    func setScale(on monitor: MonitorId, _ scale: Double)
    func hideLayer(_ layer: LayerId)
    func refreshLayer(_ layer: LayerId)
    func refreshVeils()
    func elevate(_ layer: LayerId)
    func dismiss(on monitor: MonitorId, over duration: TimeInterval,
                 completion: @escaping @MainActor () -> Void)

    /// A cover counts from its raise to the start of its dismissal, when the real windows already
    /// stand where its stand-ins do.
    var drawn: [DrawnWindow] { get }
}

@MainActor
public final class CompositingExecutor: Executor {

    enum Plane: Equatable {
        case presentation
        case capture
        case truth
        /// Hoists, peeks and veils aren't presentation: they're windows of ours that outlive every
        /// cover and owe no ack.
        case hoist
        case peek
        case scrim
        /// Not presentation: the cursor composites above our overlay.
        case pointer
        /// A child process. Not truth: it shares nothing with AX.
        case system
        /// Nothing here executes it: it goes back to the daemon, which owns the override layer.
        case config
    }

    public var onOverride: (@MainActor (OverrideIntent) -> Void)?

    public var onCoverDismissed: (@MainActor (_ monitor: MonitorId, _ framesBlitted: Int,
                                              _ duration: TimeInterval) -> Void)?

    /// After every presentation run, the only time `CoverPlane.drawn` changes.
    public var onPresented: (@MainActor () -> Void)?

    /// Read only for how long a cover takes to leave.
    public var transitionMode: TransitionMode = .smooth

    static let smoothFade: TimeInterval = 0.22
    static let snapFade: TimeInterval = 0.04

    var dismissalDuration: TimeInterval {
        switch transitionMode {
        case .smooth:     Self.smoothFade
        // `off` raises no cover; this prices one whose transition outlived a reload.
        case .snap, .off: Self.snapFade
        }
    }

    private let surface: any CoverPlane
    private let hoists: any HoistPlane
    private let peeks: any PeekPlane
    private let scrims: any ScrimPlane
    private let store: any CaptureStore
    private let truth: any Executor
    private let pointer: any Executor
    private let launcher: any ProcessLauncher
    /// One run of blits counts as a frame for every cover up: counting per display would need the
    /// routing the plane keeps.
    private var framesBlitted: [MonitorId: Int] = [:]
    private var coverRaisedAt: [MonitorId: Date] = [:]

    /// `store` must be the one backing `surface`'s pixels.
    public init(surface: any CoverPlane, hoists: any HoistPlane, store: any CaptureStore,
                truth: any Executor, pointer: any Executor,
                scrims: any ScrimPlane = NoScrims(),
                peeks: any PeekPlane = NoPeeks(),
                launcher: any ProcessLauncher = ShellLauncher()) {
        self.surface = surface
        self.hoists = hoists
        self.peeks = peeks
        self.scrims = scrims
        self.store = store
        self.truth = truth
        self.pointer = pointer
        self.launcher = launcher
    }

    public func execute(_ effects: [Effect], feedback: EventSink) {
        for run in Self.runs(of: effects) {
            switch run.plane {
            case .presentation: present(run.effects, feedback: feedback)
            case .capture:
                // One batch per cover, not per effect: opening a cover owes its display's base, and a
                // batch pays one `SCShareableContent` fetch.
                for batch in Self.captureTargets(run.effects) {
                    store.capture(batch.targets, on: batch.monitor, feedback: feedback)
                }
                for effect in run.effects {
                    guard case .keepStills(let monitor, let kept) = effect else { continue }
                    store.keep(kept.sorted { $0.key < $1.key }.map { CaptureTarget(id: $0.key, size: $0.value) },
                               on: monitor)
                }
            case .hoist:
                for effect in run.effects {
                    guard case .setHoists(let bindings) = effect else { continue }
                    hoists.setHoists(bindings, feedback: feedback)
                }
            case .peek:
                for effect in run.effects {
                    guard case .setPeeks(let bindings) = effect else { continue }
                    peeks.setPeeks(bindings, feedback: feedback)
                }
            case .scrim:
                for effect in run.effects {
                    switch effect {
                    case .setTarp(let monitor, let tarp):
                        scrims.setTarp(tarp, on: monitor)
                    case .setScrims(let monitor, let bindings, let change, let moving):
                        scrims.setScrims(bindings, on: monitor, change: change, moving: moving)
                    case .setDesktopShown(let monitor, let shown):
                        scrims.setDesktopShown(shown, on: monitor)
                    default:
                        continue
                    }
                }
                // A cover over that desktop follows it, so a veil changed at the teleport moves with the
                // motion rather than waiting for the dissolve.
                surface.refreshVeils()
            case .truth:        truth.execute(run.effects, feedback: feedback)
            case .pointer:      pointer.execute(run.effects, feedback: feedback)
            case .system:       for line in Self.execLines(run.effects) { launcher.launch(line) }
            case .config:
                for effect in run.effects {
                    guard case .override(let intent) = effect else { continue }
                    onOverride?(intent)
                }
            }
        }
    }

    static func execLines(_ effects: [Effect]) -> [String] {
        effects.compactMap { if case .exec(let line) = $0 { line } else { nil } }
    }

    /// One batch per cover, in the order the covers first appear.
    static func captureTargets(_ effects: [Effect]) -> [(monitor: MonitorId, targets: [CaptureTarget])] {
        var order: [MonitorId] = []
        var batches: [MonitorId: [CaptureTarget]] = [:]
        for effect in effects {
            guard case .capture(let monitor, let id, let size) = effect else { continue }
            if batches[monitor] == nil { order.append(monitor) }
            batches[monitor, default: []].append(CaptureTarget(id: id, size: size))
        }
        return order.map { ($0, batches[$0] ?? []) }
    }

    /// Maximal same-plane runs, in order, so a tick's blits stay one run and hence one frame.
    static func runs(of effects: [Effect]) -> [(plane: Plane, effects: [Effect])] {
        var runs: [(plane: Plane, effects: [Effect])] = []
        var index = effects.startIndex
        while index < effects.endIndex {
            let plane = self.plane(of: effects[index])
            var end = index
            while end < effects.endIndex, self.plane(of: effects[end]) == plane { end += 1 }
            runs.append((plane, Array(effects[index..<end])))
            index = end
        }
        return runs
    }

    /// Exhaustive on purpose: a new `Effect` case must be assigned a plane, never default into one.
    static func plane(of effect: Effect) -> Plane {
        switch effect {
        case .beginTransition, .extendCover, .elevateLayer, .setLayerFrame, .hideLayer, .refreshLayer,
             .endTransition, .setCoverClearing, .setLayerOpacity, .setCoverScale:
            return .presentation
        case .capture, .keepStills:
            return .capture
        case .setHoists:
            return .hoist
        case .setPeeks:
            return .peek
        case .setScrims, .setTarp, .setDesktopShown:
            return .scrim
        case .setFrame, .park, .focus, .restoreFocus, .focusNothing, .confirmFocus, .raise, .closeWindow:
            return .truth
        case .setCursorHidden, .warpPointer:
            return .pointer
        case .exec:
            return .system
        case .override:
            return .config
        }
    }

    /// Dismissals run after the frame commits: a scroll's last tick emits its final blits and
    /// `endTransition` together.
    private func present(_ effects: [Effect], feedback: EventSink) {
        surface.beginFrame()
        var dismissing: [MonitorId] = []
        var blitted = false
        for effect in effects {
            switch effect {
            case .beginTransition(let monitor, let bindings):
                scrims.setCovered(true, on: monitor)
                // Stamped on the glass, not at the ask: a fence waiting out a window-server deferral
                // isn't animation.
                surface.raiseCover(on: monitor, bindings) { [weak self] in
                    self?.coverRaisedAt[monitor] = Date()
                    feedback(.coverOnScreen(monitor))
                }
                framesBlitted[monitor] = 0
            case .setCoverClearing(let monitor, let pins):
                surface.setClearing(on: monitor, pins)
            case .extendCover(let monitor, let bindings):
                surface.extendCover(on: monitor, bindings)
            case .elevateLayer(let layer):
                surface.elevate(layer)
            case .setLayerFrame(let layer, let rect):
                surface.setLayerFrame(layer, to: rect)
                // Only a layer frame is a frame of motion for the smoothness count.
                blitted = true
            case .setLayerOpacity(let layer, let opacity):
                surface.setLayerOpacity(layer, to: opacity)
            case .setCoverScale(let monitor, let scale):
                surface.setScale(on: monitor, scale)
            case .hideLayer(let layer):
                surface.hideLayer(layer)
            case .refreshLayer(let layer):
                surface.refreshLayer(layer)
            case .endTransition(let monitor):
                dismissing.append(monitor)
            case .setFrame, .park, .capture, .keepStills, .setHoists, .setPeeks, .setScrims, .setTarp,
                 .setDesktopShown, .focus,
                 .restoreFocus, .focusNothing,
                 .confirmFocus, .raise, .closeWindow,
                 .setCursorHidden, .warpPointer, .exec, .override:
                break                       // routed to another plane; unreachable here
            }
        }
        surface.endFrame()
        if blitted { for monitor in Array(framesBlitted.keys) { framesBlitted[monitor]? += 1 } }
        for monitor in dismissing { dismiss(monitor, feedback: feedback) }
        onPresented?()
    }

    private func dismiss(_ monitor: MonitorId, feedback: EventSink) {
        let frames = framesBlitted.removeValue(forKey: monitor) ?? 0
        let duration = Date().timeIntervalSince(coverRaisedAt.removeValue(forKey: monitor) ?? Date())
        // Closed now, not when the fade lands: a cover opened during the fade takes its own base.
        let token = store.closeCover(on: monitor)
        scrims.setCovered(false, on: monitor)       // the fade reveals the scrim from its first frame
        surface.dismiss(on: monitor, over: dismissalDuration) { [onCoverDismissed, store] in
            // Only once the cover is down: its layers hold the stills through the fade.
            store.discard(token)
            onCoverDismissed?(monitor, frames, duration)
            feedback(.crossfadeDone(monitor))
        }
    }
}
