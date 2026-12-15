import Foundation
import EmiraCore

// A router, not a compositor: each effect goes to the machinery that runs it — Core Animation on our
// own layers (presentation), ScreenCaptureKit (capture), AX into other processes (truth), the
// filesystem (config). Order is preserved by chunking into maximal contiguous same-plane runs rather
// than partitioning by plane, so cover-before-teleport holds because the reducer emits it that way.
// One `CATransaction` per presentation run, since a tick's blits must reach the screen as one frame
// or the lockstep motion shears — and with a display's worth of it each, one frame across *every*
// surface, or two screens shear apart instead of two layers. The plane opens it, keeping this file
// framework-free.

/// One display's presentation mechanism: raise a cover built from the core's layer bindings, blit
/// layer frames, cross-fade away. `Reconstruction` is the real one; tests use a recording double.
@MainActor
public protocol CoverSurface: AnyObject {
    /// Build the reconstruction from the core's ordered bindings (z-order bottom→top) and show it. The
    /// cover is opaque from this moment but not yet *visible*: `onScreen` is the report that the display
    /// has shown it, which is what entitles the real windows to teleport behind it. At most once per
    /// raise, and never for a cover replaced or faded before it arrives.
    func raiseCover(_ bindings: [LayerBinding], onScreen: @escaping @MainActor () -> Void)

    /// Add layers to a cover that is already up, for windows a retarget pulled into scope — above
    /// everything already there. No-op for a binding already present.
    func extendCover(_ bindings: [LayerBinding])

    /// Hold the cover clear of these pins' silhouettes, so they stay live and on top of it. Empty is
    /// flush with the display, which is what every cover is until something is pinned. Takes effect on
    /// the next raise as well as immediately, so a cover raised over a standing pin is never drawn over
    /// it even for one frame.
    func setClearing(_ pins: [PinnedFrame])

    /// Move one reconstruction layer to `rect` (core top-left coordinates) for this frame.
    func setLayerFrame(_ layer: LayerId, to rect: Rect)

    /// Set one layer's opacity for this frame. No-op for an absent layer.
    func setLayerOpacity(_ layer: LayerId, to opacity: Double)

    /// Scale the window layers about the display's centre for this frame, the desktop behind them still.
    /// Every raise starts at `1`.
    func setScale(_ scale: Double)

    /// Take one layer off the screen without dropping it — the core has no rect for it this frame. The
    /// next `setLayerFrame` brings it back. No-op for an absent layer.
    func hideLayer(_ layer: LayerId)

    /// Cross-fade one layer's contents to the window's own still, which has landed since the cover was
    /// built over a stand-in. Geometry is untouched: wherever the last tick put the layer is where it
    /// stays. No-op for an absent layer, or one whose window still has nothing better to show.
    func refreshLayer(_ layer: LayerId)

    /// Bring every stand-in to the veil the desktop is drawing its window at now, animated in place.
    /// Geometry is untouched, as `refreshLayer` leaves it.
    func refreshVeils()

    /// Move one layer to the top of the cover's z-order, where it stays until something else is
    /// elevated — which window slides *over* the one it trades places with. No-op for an absent layer.
    func elevate(_ layer: LayerId)

    /// Take the cover away and drop the reconstruction. Runs *outside* the frame — a window-alpha
    /// animation, not a layer blit. `duration` is how long the dissolve lasts; every length reveals the
    /// same desktop, since a cover is only ever taken down once the reals have landed under it.
    func dismiss(over duration: TimeInterval, completion: @escaping @MainActor () -> Void)

    /// Every window this cover stands in for, as it is drawn now, bottom to top — including those it
    /// shows nowhere, at opacity `0`. Whether the cover is up at all is the plane's to say.
    var drawn: [DrawnWindow] { get }
}

/// The whole presentation plane — every display's surface, the frame boundary their blits share, and
/// the route from a `LayerId` to the display it was minted on.
///
/// A `CoverSurface` is one display's layer tree; a `CoverPlane` is all of them at once. The transaction
/// lives here and not there because with N surfaces a frame is only a frame if it wraps every blit in
/// the run. The **cover calls name their display and the layer calls do not**: a cover belongs to one
/// screen (D7), while a `LayerId` already names one layer on one screen, so the per-frame path routes
/// on what it carries rather than being told twice.
@MainActor
public protocol CoverPlane: AnyObject {
    /// Open the frame every subsequent call in this run blits inside. Always balanced by `endFrame()`.
    func beginFrame()

    func endFrame()

    /// Build `monitor`'s reconstruction from the core's ordered bindings and show it. `onScreen` is the
    /// report that *that display* has shown it, which is what entitles the windows it covers to
    /// teleport behind it.
    func raiseCover(on monitor: MonitorId, _ bindings: [LayerBinding],
                    onScreen: @escaping @MainActor () -> Void)

    /// Add layers to `monitor`'s already-raised cover, for windows a retarget pulled into scope.
    func extendCover(on monitor: MonitorId, _ bindings: [LayerBinding])

    /// Hold `monitor`'s cover clear of the pins standing on it.
    func setClearing(on monitor: MonitorId, _ pins: [PinnedFrame])

    /// Move one reconstruction layer to `rect` this frame, on whichever display holds it.
    func setLayerFrame(_ layer: LayerId, to rect: Rect)

    /// Set one layer's opacity for this frame, on whichever display holds it.
    func setLayerOpacity(_ layer: LayerId, to opacity: Double)

    /// Scale `monitor`'s window layers about its centre for this frame.
    func setScale(on monitor: MonitorId, _ scale: Double)

    /// Take one layer off the screen until it is placed again, on whichever display holds it.
    func hideLayer(_ layer: LayerId)

    /// Cross-fade one layer's contents to the window's own still, which has landed since the cover was
    /// built over a stand-in.
    func refreshLayer(_ layer: LayerId)

    /// Bring every cover's stand-ins to the veils the desktop is drawing their windows at now. Whole
    /// plane rather than one display: the scrim set that moves it is the whole desktop's.
    func refreshVeils()

    /// Move one layer to the top of its cover's z-order.
    func elevate(_ layer: LayerId)

    /// Take `monitor`'s cover away and drop its reconstruction. Runs *outside* the frame — a window
    /// alpha animation, not a layer blit.
    func dismiss(on monitor: MonitorId, over duration: TimeInterval,
                 completion: @escaping @MainActor () -> Void)

    /// Every window the covers that are up are drawing, as each is drawn now. A cover counts from its
    /// raise to the start of its dismissal: by then the reals stand where the stand-ins do, and what is
    /// fading is a picture of the truth.
    var drawn: [DrawnWindow] { get }
}

/// The `Executor` that splits an effect batch across the two planes.
@MainActor
public final class CompositingExecutor: Executor {

    /// Which machinery executes an effect.
    enum Plane: Equatable {
        case presentation
        case capture
        case truth
        /// The hoisted floats. Its own plane rather than a corner of the presentation one: a hoist is
        /// not inside a transition's frame, owes no ack, and is drawn in windows of its own that
        /// outlive every cover.
        case hoist
        /// The peeking columns another display would draw. Its own plane for the hoist plane's reasons:
        /// windows of ours that outlive every cover, owing no ack.
        case peek
        /// The see-through unfocused windows. Its own plane for the hoist plane's reasons, and one
        /// more: a scrim is *standing*, so it belongs to no transition at all — it is what the desktop
        /// looks like between them.
        case scrim
        /// The cursor. Not the presentation plane: it composites above our overlay as it does above
        /// every other window, which is the whole reason it needs hiding at all.
        case pointer
        /// Outside the desktop entirely: a child process. Its own plane rather than a corner of the
        /// truth plane, because it shares nothing with AX — no window, no per-app lane, no ack.
        case system
        /// The daemon's own settings. Nothing here executes it: it goes back to the daemon, which owns the
        /// layer over the config file and reloads.
        case config
    }

    /// Where an `override` goes. The daemon holds the layer and the reload it causes; `nil` drops it.
    public var onOverride: (@MainActor (OverrideIntent) -> Void)?

    /// Called when a cover comes down, with the frames blitted while *it* was up. The one smoothness
    /// measurement there is: `Spring` is analytic, so a six-frame lurch and a seventy-six-frame glide
    /// trace the same offset-vs-wall-clock curve and no state dump separates them. Reported per
    /// display, since two covers are two transitions and averaging them would describe neither.
    public var onCoverDismissed: (@MainActor (_ monitor: MonitorId, _ framesBlitted: Int,
                                              _ duration: TimeInterval) -> Void)?

    /// Called after every presentation run: a frame committed, a cover raised or taken down. Whoever
    /// reads `CoverPlane.drawn` asks then, since nothing else changes what it says.
    public var onPresented: (@MainActor () -> Void)?

    /// The mode a cover being taken down was raised under, read for one decision: how long it takes to
    /// leave. What a mode does to the *geometry* is settled in the core.
    public var transitionMode: TransitionMode = .smooth

    /// A cover's exit, per mode — long enough to carry a window that redrew underneath it, short enough
    /// not to be the slowest thing in the transition it ends. Calibrated by eye, and free to be: a cover
    /// comes down only onto a desktop that already matches it, so no length hides a geometry difference.
    static let smoothFade: TimeInterval = 0.22
    static let snapFade: TimeInterval = 0.04

    var dismissalDuration: TimeInterval {
        switch transitionMode {
        case .smooth:     Self.smoothFade
        // `off` raises no cover of its own; it can only price the exit of one whose transition outlived a
        // reload, where two frames and the cut it would otherwise get are the same thing to look at.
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
    /// Per display, frames blitted since that cover was raised and when it reached the glass. One run of blits
    /// counts as a frame for every cover that is up: a tick emits the layer frames of every cover with
    /// motion to make in one run, so the alternative would need this file to know which display a
    /// `LayerId` is on — which is exactly the routing D11 keeps in the plane.
    private var framesBlitted: [MonitorId: Int] = [:]
    private var coverRaisedAt: [MonitorId: Date] = [:]

    /// `store` is the same object that backs `surface`'s pixels.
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
                // One batch per cover, because a batch either opens one — and owes that display's
                // base — or grows one. Grouped rather than split per effect, so a scope stays one
                // batch and pays one `SCShareableContent` fetch.
                for batch in Self.captureTargets(run.effects) {
                    store.capture(batch.targets, on: batch.monitor, feedback: feedback)
                }
                for effect in run.effects {
                    guard case .keepStills(let monitor, let kept) = effect else { continue }
                    store.keep(kept.sorted { $0.key < $1.key }.map { CaptureTarget(id: $0.key, size: $0.value) },
                               on: monitor)
                }
            case .hoist:
                // Last wins, and there is only ever one in a run: the core emits the whole set, so two
                // in a batch would be a decision superseded before it reached the screen.
                for effect in run.effects {
                    guard case .setHoists(let bindings) = effect else { continue }
                    hoists.setHoists(bindings, feedback: feedback)
                }
            case .peek:
                // Last wins, for the hoists' reason.
                for effect in run.effects {
                    guard case .setPeeks(let bindings) = effect else { continue }
                    peeks.setPeeks(bindings, feedback: feedback)
                }
            case .scrim:
                // Each names its own display, so two in a run are two screens rather than one decision
                // superseded — a scrim is one display's, as `setCoverClearing` is.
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
                // A cover standing over that desktop follows it. The set a transition changes arrives
                // at the teleport, so the veil moves *with* the motion rather than waiting behind the
                // cross-fade for it to finish. A no-op when no cover is up, which is most of the time.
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

    /// The command lines named by a run of `exec` effects, in order — a total unwrap like
    /// `captureIds`, since a run is same-plane by construction.
    static func execLines(_ effects: [Effect]) -> [String] {
        effects.compactMap { if case .exec(let line) = $0 { line } else { nil } }
    }

    /// The windows named by a run of `capture` effects, in order, each with the size the core recorded
    /// for it — grouped into one batch per cover, in the order the covers first appear. The run is
    /// same-plane by construction, so this is a total unwrap, not a filter.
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

    /// Maximal contiguous same-plane runs, in order — a tick's blits stay one run, hence one frame.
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

    /// Every blit inside a single frame, then — for each display the batch closed — that dismissal,
    /// *after* the frame is committed. The last tick of a scroll emits its final blits and
    /// `endTransition` together, so dismissing first would fade away from, or cut to, a stale frame.
    ///
    /// One frame still spans every display in the run (that is what the transaction is for), while the
    /// raises and dismissals inside it are each one screen's.
    private func present(_ effects: [Effect], feedback: EventSink) {
        surface.beginFrame()
        var dismissing: [MonitorId] = []
        var blitted = false
        for effect in effects {
            switch effect {
            case .beginTransition(let monitor, let bindings):
                scrims.setCovered(true, on: monitor)
                // Stamped when the cover is *on the glass*, not when it was asked for: the fence can
                // wait out a window-server deferral, and counting that as animation would report a
                // whole transition as a slow one.
                surface.raiseCover(on: monitor, bindings) { [weak self] in
                    self?.coverRaisedAt[monitor] = Date()
                    feedback(.coverOnScreen(monitor))
                }
                framesBlitted[monitor] = 0
            case .setCoverClearing(let monitor, let pins):
                // Not counted as a blit: a cover changing shape is not a frame of motion, and it rides
                // in this run precisely so the raise beside it lands in the same transaction.
                surface.setClearing(on: monitor, pins)
            case .extendCover(let monitor, let bindings):
                // The `setLayerFrame`s that place these are in this same run, so the new layers are
                // created and positioned inside one transaction.
                surface.extendCover(on: monitor, bindings)
            case .elevateLayer(let layer):
                // Not counted as a blit: re-stacking is not a frame of motion.
                surface.elevate(layer)
            case .setLayerFrame(let layer, let rect):
                surface.setLayerFrame(layer, to: rect)
                blitted = true
            case .setLayerOpacity(let layer, let opacity):
                // Not counted as a blit: it rides beside its layer's `setLayerFrame`, which is.
                surface.setLayerOpacity(layer, to: opacity)
            case .setCoverScale(let monitor, let scale):
                surface.setScale(on: monitor, scale)
            case .hideLayer(let layer):
                // Not counted as a blit: a stand-in leaving the screen is a correction, not a frame of
                // motion, and the pass that emits it emits the moving layers' frames in the same run.
                surface.hideLayer(layer)
            case .refreshLayer(let layer):
                // Not counted as a blit either: a layer sharpening in place is not a frame of motion,
                // and counting it would inflate the one smoothness measurement there is.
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
        // One run of blits is one frame, however many layers and however many screens they reached.
        if blitted { for monitor in Array(framesBlitted.keys) { framesBlitted[monitor]? += 1 } }
        for monitor in dismissing { dismiss(monitor, feedback: feedback) }
        onPresented?()
    }

    /// Take one display's cover down and report what it cost.
    private func dismiss(_ monitor: MonitorId, feedback: EventSink) {
        let frames = framesBlitted.removeValue(forKey: monitor) ?? 0
        let duration = Date().timeIntervalSince(coverRaisedAt.removeValue(forKey: monitor) ?? Date())
        // Closed at `endTransition`, not when the fade lands: a command arriving during the cross-fade
        // opens a *new* cover on that display and must take its own base, not inherit the fading one's
        // desktop.
        let token = store.closeCover(on: monitor)
        scrims.setCovered(false, on: monitor)       // the fade reveals the scrim from its first frame
        surface.dismiss(on: monitor, over: dismissalDuration) { [onCoverDismissed, store] in
            // Released only once the cover is *down* — `CALayer.contents` holds the stills for the
            // whole cross-fade. And only *these* stills: `discard` ignores a superseded token.
            store.discard(token)
            onCoverDismissed?(monitor, frames, duration)
            feedback(.crossfadeDone(monitor))
        }
    }
}
