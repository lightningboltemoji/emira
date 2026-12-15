import EmiraCore
import Foundation

@MainActor
public final class AXExecutor: Executor {

    private let registry: WindowRegistry
    private let writer: any WindowWriter
    private let scheduler: any DelayScheduler
    /// `nil` where nothing can ask the window server, and `confirmFocus` is then reported at once, as
    /// when its grace expires.
    private let fence: PinFence?
    private let writes: FrameWrites
    private let displays: @MainActor () -> [MonitorInfo]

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
        // First touched, first out: a dictionary's order changes with the hash seed.
        var lanes: [pid_t] = []
        let attached = displays()
        let screens = attached.map(\.frame)

        for effect in effects {
            switch effect {
            // `park` is the same write as `setFrame`, but decides what a drifted landing means.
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

            // Focus and stacking go out as encountered: they commute with placement, so sending the
            // geometry afterwards reorders nothing observable.
            case .focus(let id):
                guard let record = registry.record(id) else { continue }
                // `appActivated` is for the cursor: an activation discards a background cursor hide, even
                // one between two windows of an app, which `NSWorkspace` doesn't announce. A turn later,
                // since the window server re-establishes the cursor after the activation call returns
                // and a hide re-asserted before then is thrown away.
                writer.focus(record) { [scheduler] in
                    scheduler.schedule(after: 0) { feedback(.appActivated) }
                }

            case .restoreFocus(let id):
                guard let record = registry.record(id) else { continue }
                writer.restoreFocus(record) { [scheduler] in
                    scheduler.schedule(after: 0) { feedback(.appActivated) }
                }

            case .focusNothing(let monitor):
                guard let display = attached.first(where: { $0.id == monitor }) else { continue }
                writer.focusNothing(on: display.frame) { [scheduler] in
                    scheduler.schedule(after: 0) { feedback(.appActivated) }
                }

            // Reported when the window server has the pin on top, asked from the activation on, since a
            // read before it describes the desktop before anything was asked.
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

            // Unacked: whether the window goes is the app's call, answered by a destroy observation.
            case .closeWindow(let id):
                guard let record = registry.record(id) else { continue }
                close(record)

            // The other planes', routed elsewhere by `CompositingExecutor`.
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

    /// Asked again while the app hasn't answered, within a budget and with no `reconcile` behind it: a
    /// close that fires long after the user gave it isn't a request they're still making.
    private func close(_ record: WindowRegistry.Record, attempt: Int = 1) {
        writer.close(record) { [weak self] answered in
            guard let self, !answered, attempt < WorldWatcher.maxUnansweredAttempts,
                  registry.record(record.id) != nil else { return }
            close(record, attempt: attempt + 1)
        }
    }

    /// The correction first, then the verdict: `axLanded` can close a transition and snap the viewport,
    /// and the frame it snaps against should already be the real one. The verdict is on the write, not
    /// the geometry (a terminal quantising to character cells accepts every write and lands short), and
    /// a landing with no frame fails: the app went busy before the read-back, so where it is is unknown.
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
