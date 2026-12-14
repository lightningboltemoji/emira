import EmiraCore
import Foundation

// The truth plane's `Executor`; the framework calls live below it in `AXWriter.swift`. A batch is
// grouped into one lane job per app — per-app order is the only order that means anything across
// separate processes, and grouping collapses the `AXEnhancedUserInterface` toggle to once. An effect
// naming an unknown window fails loudly rather than evaporating, and "landed" and "landed where we
// asked" are different questions (see `report`).
//
// Nothing here is async or blocks: `execute` hands work to lanes and returns. The feedback for an unknown
// window is delivered synchronously from inside `execute`; `Runtime` queues rather than re-reducing.

/// Executes the truth-plane effects — AX geometry, focus and stacking — against real windows.
@MainActor
public final class AXExecutor: Executor {

    private let registry: WindowRegistry
    private let writer: any WindowWriter
    private let scheduler: any DelayScheduler
    /// Asks the window server whether a pin has reached the top (`Effect.confirmFocus`). `nil` where
    /// nothing can ask — a headless test, or a machine with no window server answer — and the report
    /// then goes out at once, which is the same degradation the grace expiring already gives.
    private let fence: PinFence?
    /// The writes out on the lanes, which `WorldWatcher` reads to drop their echoes.
    private let writes: FrameWrites
    /// Every attached display, in core coordinates — what says a write crosses displays, and where
    /// `focusNothing` stands the sink.
    private let displays: @MainActor () -> [MonitorInfo]

    /// - Parameter scheduler: for the one turn `appActivated` waits (see `execute`). Defaulted because
    ///   it is the only asynchrony in this type and every other test of it is about geometry; a test
    ///   that cares injects a manual one rather than every test that doesn't naming a real one.
    public init(registry: WindowRegistry, writer: any WindowWriter,
                scheduler: any DelayScheduler = DispatchScheduler(), fence: PinFence? = nil,
                writes: FrameWrites = FrameWrites(),
                displays: @escaping @MainActor () -> [MonitorInfo] = { [] }) {
        self.registry = registry
        self.writer = writer
        self.scheduler = scheduler
        self.fence = fence
        self.writes = writes
        self.displays = displays
    }

    public func execute(_ effects: [Effect], feedback: EventSink) {
        var groups: [pid_t: [WindowMove]] = [:]
        // Lane dispatch order, first-touched-first: a dictionary's order is not an order, and a hash
        // seed shouldn't be able to change which app's group goes out first.
        var lanes: [pid_t] = []
        let attached = displays()
        let screens = attached.map(\.frame)

        for effect in effects {
            switch effect {
            // Geometry: gathered now, dispatched per app below. `park` is the same *write* as
            // `setFrame`, but carried along because it decides what a drifted landing means (`report`).
            case .setFrame(let id, let rect), .park(let id, let rect):
                guard let record = registry.record(id) else {
                    feedback(.axFailed(id))
                    continue
                }
                let isPark = if case .park = effect { true } else { false }
                // A park is left out: what it lands at describes the slot, never the window's size.
                let crossing = !isPark
                    && record.frame.largestShare(among: screens) != rect.largestShare(among: screens)
                if groups[record.pid] == nil { lanes.append(record.pid) }
                groups[record.pid, default: []].append(
                    WindowMove(record: record, target: rect, isPark: isPark, crossesDisplays: crossing))

            // Focus and stacking: issued as encountered. They commute with placement — keyboard and
            // z-order versus geometry — so sending the geometry afterwards reorders nothing observable.
            // An unknown id is dropped rather than acked; there is no "focus failed" event.
            case .focus(let id):
                guard let record = registry.record(id) else { continue }
                // The one thing focus acks, and it is not about focus: bringing an app forward discards
                // a background cursor hide, *including* the redundant activation that moves focus
                // between two windows of one app — which `NSWorkspace` announces to nobody, so the
                // writer that asked for it is the only witness there is.
                //
                // Reported a turn after the writer says it activated something, because the window
                // server re-establishes the cursor *after* the activation call returns and a hide
                // re-asserted inside that window is thrown away along with the one it replaced. The
                // delay is here rather than in the writer: what it defers is an **event**, which is
                // this type's half of the seam, and the writer has no business knowing a cursor exists.
                writer.focus(record) { [scheduler] in
                    scheduler.schedule(after: 0) { feedback(.appActivated) }
                }

            // The correction's write, and the same ack: an activation is an activation whatever asked
            // for it. What separates it from `focus` is a question about the window's app that only the
            // system can answer and only at the moment of writing, so it is the writer's to ask.
            case .restoreFocus(let id):
                guard let record = registry.record(id) else { continue }
                writer.restoreFocus(record) { [scheduler] in
                    scheduler.schedule(after: 0) { feedback(.appActivated) }
                }

            // The same ack as `focus`, for the same reason: the sink coming forward is an activation.
            case .focusNothing(let monitor):
                guard let display = attached.first(where: { $0.id == monitor }) else { continue }
                writer.focusNothing(on: display.frame) { [scheduler] in
                    scheduler.schedule(after: 0) { feedback(.appActivated) }
                }

            // The same write as `focus`, reported when the *window server* has the pin on top — asked
            // from the activation on, since a read before it describes the desktop before anything was
            // asked. An unknown window is reported at once: nothing can raise it.
            case .confirmFocus(let id, let over, let band):
                guard let record = registry.record(id), let fence else {
                    feedback(.focusConfirmed(id))
                    continue
                }
                fence.confirm(id, over: over, within: band) { feedback(.focusConfirmed(id)) }
                writer.bringForward(record) { [scheduler] in
                    fence.activated(id)
                    scheduler.schedule(after: 0) { feedback(.appActivated) }
                }

            case .raise(let id):
                guard let record = registry.record(id) else { continue }
                writer.raise(record)

            // Lifetime: also issued as encountered, and also unacked. Whether the window actually goes
            // is the app's call, and the answer arrives as a destroy observation rather than here.
            case .closeWindow(let id):
                guard let record = registry.record(id) else { continue }
                close(record)

            // The other planes, routed by `CompositingExecutor` before they reach here. Exhaustive so a
            // new `Effect` case must be assigned a home rather than falling through.
            case .capture, .keepStills, .setHoists, .setPeeks, .setScrims, .setTarp, .setDesktopShown,
                 .setCoverClearing,
                 .beginTransition, .extendCover, .elevateLayer, .setLayerFrame, .setLayerOpacity,
                 .setCoverScale,
                 .hideLayer, .refreshLayer, .endTransition, .setCursorHidden, .warpPointer, .exec,
                 .override:
                break
            }
        }

        for pid in lanes {
            guard let moves = groups[pid] else { continue }
            let ids = moves.map(\.record.id)
            writes.begin(ids)
            writer.place(moves, of: pid) { [registry, writes] landings in
                writes.end(ids)
                // The echoes this write provoked were dropped, so its read-back is the frame on record.
                for landing in landings {
                    guard let frame = landing.frame else { continue }
                    registry.noteFrame(landing.id, frame)
                    writes.landed(landing.id, at: frame)
                }
                Self.report(landings, for: moves, to: feedback)
            }
        }
    }

    /// Close a window, asking again while its app has not answered: a command is given once, and nothing
    /// was pressed. Unlike a read this has no `reconcile` behind it, since a close that fires long after
    /// the user gave it is not a request they are still making.
    private func close(_ record: WindowRegistry.Record, attempt: Int = 1) {
        writer.close(record) { [weak self] answered in
            guard let self, !answered, attempt < WorldWatcher.maxUnansweredAttempts,
                  registry.record(record.id) != nil else { return }
            close(record, attempt: attempt + 1)
        }
    }

    /// Turn one app's landings into events. Two facts, two events, not alternatives: `Engine` updates
    /// `World` optimistically, so anything the app did differently is corrected here.
    ///
    ///  · `placementCorrected` when a *tiled* window landed elsewhere. Carries the request alongside the
    ///    reality, which lets the core stop building a column around a width the app refuses.
    ///  · `parkCorrected` when a *parked* one did. Also carries the request, and the core reads only the
    ///    chrome out of it: a window can refuse a resize at its 1 px sliver that it accepts once scrolled
    ///    back into view, so the size half would freeze the column at its parked width — but how far off
    ///    the bottom edge the app will go is a fact about the window, and re-asking is a write per pass.
    ///  · `axLanded`/`axFailed` for the *write*, not the geometry. A terminal that quantizes to character
    ///    cells accepts every set and lands short every time; `axFailed` means the app said no.
    ///
    ///    **A landing with no frame is one of them**: the read-back runs under the same messaging
    ///    timeout the sets did, so an app that took both writes and then went busy leaves where they put
    ///    it unknown, and the optimistic frame in `World` unverified.
    ///
    /// Order matters: truth first, then the verdict. `axLanded` can close a transition and snap the
    /// viewport, and the frame it snaps against should already be the real one.
    private static func report(_ landings: [WindowLanding], for moves: [WindowMove],
                               to feedback: EventSink) {
        let requested = Dictionary(moves.map { ($0.record.id, $0) },
                                   uniquingKeysWith: { _, last in last })
        for landing in landings {
            let move = requested[landing.id]
            let arrived = landing.frame.flatMap { actual in
                move.map { actual.isClose(to: $0.target, within: Tolerance.placement) }
            } ?? false
            if let actual = landing.frame, let move, !arrived {
                feedback(move.isPark
                    ? .parkCorrected(landing.id, requested: move.target, actual: actual)
                    : .placementCorrected(landing.id, requested: move.target, actual: actual))
            }
            // A window standing where it was sent has answered, whatever a setter said: one whose size
            // is not settable refuses even the size it already has, and every pass would write it again.
            let confirmed = landing.frame != nil && (landing.accepted || arrived)
            feedback(confirmed ? .axLanded(landing.id) : .axFailed(landing.id))
        }
    }

}
