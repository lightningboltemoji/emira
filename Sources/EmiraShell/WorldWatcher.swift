import CoreGraphics
import EmiraCore
import Foundation

// Nothing keyed on a pid or a `WindowId` outlives the thing it is keyed on.

@MainActor
public final class WorldWatcher {

    /// The races this covers are measured in frames, so the second attempt is nearly always the last.
    /// The final one is patient (`AXClient.patientTimeout`): the race left for it is a slow app.
    public static let maxScanAttempts = 3

    public static let rescanDelay: TimeInterval = 0.15

    public static let reconcileInterval: TimeInterval = 3

    /// An on-screen layer-0 entry AX will never describe is a real thing, and without a cap it would cost
    /// a scan of its app every interval.
    public static let maxReconcileRounds = 3

    /// A backstop: the ordinary answer arrives with the scan. It bounds a scan slower than the close, and
    /// costs one dead window on the strip for a quarter second when it fires.
    public static let successionGrace: TimeInterval = 0.25

    /// AppKit's own fade finishes in under 0.3 s.
    public static let fadeAllowance: TimeInterval = 0.4

    public static let dragSettleQuiet: TimeInterval = 0.06

    /// For a window that never stops reporting, one animating its own size; the last frame that arrived
    /// stands.
    public static let dragSettleLimit: TimeInterval = 0.25

    /// Twice the ~70 ms an app's own animation leaves between reports in its ease-out tail. Uncapped: a
    /// window still moving has no right moment to re-place.
    public static let stillnessQuiet: TimeInterval = 0.12

    /// About 5 s at one `AXClient.defaultTimeout` an attempt; after that `reconcile` asks.
    public static let maxUnansweredAttempts = 20

    public static let maxFocusReadAttempts = 2

    private let source: any ObservationSource
    private let enumerator: AXEnumerator
    private let registry: WindowRegistry
    private let scheduler: any DelayScheduler
    private let intent: FocusIntent
    private let writes: FrameWrites
    private let sink: EventSink
    private let heartbeat: (any Heartbeat)?

    public var onIncompleteScan: (@MainActor (AXEnumerator.Report) -> Void)?

    /// The on-screen windows differ from the last sweep's, which a plane masked against them (`Scrims`)
    /// has no other way to hear.
    public var onStackChanged: (@MainActor () -> Void)?

    /// The window server will show the window in its own time and say nothing when it does.
    public var onWindowAnnounced: (@MainActor () -> Void)?

    /// A move no write of ours answers for. Nothing in the core recuts for it.
    public var onWindowMoved: (@MainActor () -> Void)?

    /// A click or an activation, whether or not any app reports a focus for it.
    public var onRestacked: (@MainActor () -> Void)?

    public var isPainting: @MainActor () -> Bool = { false }

    public var onPointerMoved: (@MainActor (Point) -> Void)?

    private var apps: [pid_t: ScanTarget] = [:]

    private var observing: Set<pid_t> = []

    private var reading: Set<WindowId> = []

    private var moved: Set<WindowId> = []

    private var overdue: Set<WindowId> = []

    /// One slot: a newer question is about a newer report.
    private var owedFocus: (@MainActor () -> Void)?

    /// Whether each app's scan out is asking about windows emira met already open.
    private var scanning: [pid_t: Bool] = [:]

    /// Apps whose scan was asked for again while one was out, re-scanned once when it returns. Requests
    /// merge toward "met already open", since a window wrongly announced as born is resized, and toward
    /// the lowest attempt, so a retry keeps its place in the budget and a request starts over.
    private var rescan: [pid_t: (alreadyOpen: Bool, attempt: Int)] = [:]

    private var vanishing: Set<WindowId> = []

    /// Apps whose last scan left something unaccounted for, kept past the report because `vanish` needs
    /// it when a later destroy arrives.
    private var pendingArrivals: Set<pid_t> = []

    /// Only so a hide puts back exactly what it took: a window minimized before ⌘H isn't part of it.
    private var minimized: Set<WindowId> = []

    private var hidden: [pid_t: Set<WindowId>] = [:]

    private var isStopped = false

    /// Unmanaged on-screen entries, and the rounds each has been asked about. Cleared per number as it
    /// binds or goes, so a recycled number starts with a full budget.
    private var unaccounted: [CGWindowID: Int] = [:]

    /// A window that takes focus as it opens is reported before it binds, as this element.
    private var unboundFocus: AXWindow?

    private var fullScreen: Set<WindowId> = []

    /// Window numbers are issued in order.
    private var bootWatermark: CGWindowID?

    private var rejectedSince: [pid_t: [AXWindow: Int]] = [:]

    private var unshown: Set<WindowId> = []

    private var shownCheck = 0

    private var reconcileRound = 0

    /// Budgeted like `unaccounted`: a window on another Space is off screen for good.
    private var offGlass: [WindowId: Int] = [:]

    private var onGlass: Set<CGWindowID> = []

    /// The window last reported focused in the present, never a stale echo of ours. It outlives its
    /// window, since it names what a new report displaces.
    private var focus: WindowId?

    /// Its own record, since a closed window is gone from the registry. Dropped when the app quits: there
    /// macOS does pick the next app.
    private var focusApp: pid_t?

    /// `nil` until the first activation, which admits every app.
    private var active: pid_t?

    private var isSettling = false

    /// A window moving under a press is the drag's, whichever window the press was on.
    private var isButtonDown = false

    /// A stamp per window, like `settleId` and `quietId`: `DelayScheduler` can't cancel, so a stamp is
    /// how a timer learns it's stale.
    private var stillness: [WindowId: Int] = [:]

    private var settleId = 0

    private var quietId = 0

    public init(source: any ObservationSource, enumerator: AXEnumerator, registry: WindowRegistry,
                scheduler: any DelayScheduler, intent: FocusIntent, writes: FrameWrites = FrameWrites(),
                sink: EventSink, heartbeat: (any Heartbeat)? = nil) {
        self.source = source
        self.enumerator = enumerator
        self.registry = registry
        self.scheduler = scheduler
        self.intent = intent
        self.writes = writes
        self.sink = sink
        self.heartbeat = heartbeat
    }

    /// `completion` runs once the boot scan's windows have been dispatched.
    public func start(completion: @escaping @MainActor (AXEnumerator.Report) -> Void = { _ in }) {
        source.start { [weak self] observation in self?.handle(observation) }
        intent.onCleared = { [weak self] ours in self?.settleFocus(after: ours) }
        heartbeat?.start(every: Self.reconcileInterval) { [weak self] in self?.reconcile() }
        bootWatermark = enumerator.windowList().map(\.number).max()
        enumerator.enumerate { [weak self] report in
            self?.absorb(report, attempt: 0, alreadyOpen: true)
            completion(report)
        }
    }

    /// A latch rather than an unregistration: tearing down live observers at exit buys nothing and
    /// crashes if subtly wrong.
    public func stop() {
        isStopped = true
        // A tick mid-cascade would scan apps and re-adopt windows on their way off the strip.
        heartbeat?.stop()
    }

    /// Every `sink` call goes through here: a read already out on a lane when `stop()` lands still comes
    /// back.
    private func emit(_ event: Event) {
        guard !isStopped else { return }
        sink(event)
    }

    public func handle(_ observation: WorldObservation) {
        guard !isStopped else { return }
        switch observation {

        case .appLaunched(let target):
            // A relaunched app can restore windows before we see any notification.
            ensureWatching(target, attempt: 0)
            scan([target], attempt: 0)

        case .appTerminated(let pid):
            apps[pid] = nil
            if active == pid { active = nil }
            if focusApp == pid { focusApp = nil }
            observing.remove(pid)
            scanning[pid] = nil
            rescan[pid] = nil
            hidden[pid] = nil
            pendingArrivals.remove(pid)
            rejectedSince[pid] = nil
            source.unwatch(app: pid)
            // Nothing waits on a successor: the process that would have produced one is gone.
            for id in registry.forget(app: pid) {
                reading.remove(id)
                moved.remove(id)
                overdue.remove(id)
                vanishing.remove(id)
                stillness[id] = nil
                offGlass[id] = nil
                unshown.remove(id)
                emit(.windowDestroyed(id))
            }

        // Through `retire`, not `vanish`: an app on its way out has no successor to offer. The app stays
        // tracked, so a `.prohibited` that wasn't a quit costs one reconciliation rather than going
        // silently unmanaged.
        case .appDeparting(let pid):
            if focusApp == pid { focusApp = nil }
            for record in registry.records(ofApps: [pid]) { retire(record.id) }

        // Not a destroy, which would bring these back as fresh columns, their width and place forgotten.
        // Windows the Dock already held stay out, since unhiding doesn't restore them.
        case .appHidden(let pid):
            let taken = registry.records(ofApps: [pid])
                .map(\.id)
                .filter { isLive($0) && !minimized.contains($0) }
            guard !taken.isEmpty else { return }
            hidden[pid] = Set(taken)
            for id in taken { emit(.windowHidden(id)) }

        case .appUnhidden(let pid):
            for id in (hidden.removeValue(forKey: pid) ?? []).sorted() where isLive(id) {
                emit(.windowUnhidden(id))
            }

        case .windowAppeared(let pid):
            onWindowAnnounced?()
            guard let target = apps[pid] else { return }
            scan([target], attempt: 0)

        case .windowVanished(let id):
            vanish(id)

        case .windowMoved(let id):
            guard isLive(id), !writes.isWriting(id) else { return }
            onWindowMoved?()
            guard !reading.contains(id) else { moved.insert(id); return }
            readFrame(of: id)

        case .windowMinimized(let id):
            guard isLive(id) else { return }
            minimized.insert(id)
            emit(.windowMinimized(id))

        case .windowDeminimized(let id):
            guard isLive(id) else { return }
            minimized.remove(id)
            emit(.windowDeminimized(id))

        // The fade check runs either way: a report is when a window may have gone.
        case .focusMoved(let id):
            guard isActive(registry.record(id)?.pid) else { return checkShownAfterFade() }
            unboundFocus = nil
            resolveFocus(id)

        case .focusMovedUnmanaged(let pid, let element):
            guard isActive(pid) else { return checkShownAfterFade() }
            unboundFocus = element
            readFocus(of: pid)

        // News only where no `focusMoved` already named the window, as apps that post both do first.
        // Then a question rather than an answer: main is not key while a panel holds the keyboard.
        case .windowBecameMain(let id):
            guard let pid = registry.record(id)?.pid, isActive(pid) else { return checkShownAfterFade() }
            guard id != focus else { return }
            readFocus(of: pid)

        case .mouseDown:
            // A press arriving mid-settle closes it first: the bracket the core reads is a latch, and
            // two `dragBegan`s either side of no `dragEnded` would arm it twice over one release.
            endSettle()
            isButtonDown = true
            emit(.dragBegan)
            onRestacked?()

        case .mouseUp:
            isButtonDown = false
            beginSettle()

        case .pointerMoved(let point):
            onPointerMoved?(point)

        case .appActivated(let pid):
            active = pid
            unboundFocus = nil
            emit(.appActivated)
            readFocus(of: pid)
            onRestacked?()
        }
    }

    private func isNewborn(_ id: WindowId) -> Bool {
        guard let bootWatermark, let number = registry.record(id)?.number else { return false }
        return number > bootWatermark && (unaccounted[number] ?? 0) <= 1
    }

    /// The write's echoes were dropped, and a window that goes full screen under a write shows it nowhere
    /// else.
    public func landed(_ id: WindowId, at frame: Rect) {
        guard isLive(id) else { return }
        checkFullScreen(id, frame)
    }

    /// Only a frame filling a display or its visible part can be entering full screen; AX says which,
    /// since a window filled to the screen by hand looks alike.
    private func checkFullScreen(_ id: WindowId, _ frame: Rect) {
        let was = fullScreen.contains(id)
        guard was || enumerator.screenAreas().contains(where: {
            $0.isClose(to: frame, within: Tolerance.identity)
        }) else { return }
        source.isFullScreen(id) { [weak self] now in
            guard let self, let now, now != fullScreen.contains(id), isLive(id) else { return }
            if now { fullScreen.insert(id) } else { fullScreen.remove(id) }
            emit(.windowFullScreen(id, now))
        }
    }

    private func isElsewhere(_ id: WindowId) -> Bool {
        guard let pid = registry.record(id)?.pid else { return false }
        return fullScreen.contains { registry.record($0)?.pid == pid }
    }

    private func isActive(_ pid: pid_t?) -> Bool {
        active == nil || pid == active
    }

    /// A lane can hold the read past the next keypress, and a focus request in between makes its answer
    /// news about the past, which the core would read as the user asking to go back. So it carries
    /// `FocusIntent.newest` from the moment it leaves. A busy app leaves the standing belief until it has
    /// said: the element named is as likely a window arriving.
    private func readFocus(of pid: pid_t) {
        guard apps[pid] != nil else { return }
        readFocus(of: pid, since: intent.newest, attempt: 1)
    }

    /// A retry keeps the first attempt's marker: the report left then. `settling` marks the clearing's
    /// read, which is judged against `ours`.
    private func readFocus(of pid: pid_t, since asked: FocusIntent.Ticket, attempt: Int,
                           settling: Bool = false, ours: WindowId? = nil) {
        source.focusedWindow(of: pid) { [weak self] read in
            guard let self, !isStopped, intent.isCurrent(asked), isActive(pid) else { return }
            let again: @MainActor () -> Void = { [weak self] in
                guard let self, apps[pid] != nil else { return }
                readFocus(of: pid, since: asked, attempt: attempt + 1, settling: settling, ours: ours)
            }
            switch read {
            case .unanswered where attempt < Self.maxUnansweredAttempts: again()
            case .unanswered: owedFocus = again
            case .unreadable where attempt < Self.maxFocusReadAttempts: again()
            case .unreadable: break
            case .window(let id):
                guard settling else { return resolveFocus(id) }
                noteFocus(id)
                guard id != ours else { return }
                emit(.focusChanged(id, origin: .system))
            }
        }
    }

    /// Passed on unfiltered, except an answer naming `ours`: the focus the core last wrote, which it may
    /// since have chosen to leave.
    private func settleFocus(after ours: WindowId?) {
        guard let active, apps[active] != nil else { return }
        readFocus(of: active, since: intent.newest, attempt: 1, settling: true, ours: ours)
    }

    // Retirement (the destroy that waits for one answer)

    /// A vanished window isn't: all that's still open about it is where its id goes.
    private func isLive(_ id: WindowId) -> Bool {
        registry.record(id) != nil && !vanishing.contains(id)
    }

    /// `AXUIElementDestroyed` proves an element died, not that the window left: ⌘W destroys a native
    /// tab group's selected tab while the group carries on under the next. Only the id waits; `isLive` is
    /// false from here, so nothing about the window reaches the core in between. It's retired by `absorb`
    /// when the scan answers, or by `successionGrace` if the scan settles nothing.
    private func vanish(_ id: WindowId) {
        guard let record = registry.record(id), !vanishing.contains(id) else { return }
        reading.remove(id)
        moved.remove(id)
        overdue.remove(id)
        stillness[id] = nil
        guard let target = apps[record.pid] else {
            retire(id)
            return
        }
        // A successor is possible with a scan of the app already out (AppKit makes a group's next tab main
        // before destroying the closing one), an arrival the last scan couldn't place, or another entry of
        // the app on this window's frame. Without one the wait buys only latency.
        guard scanning[record.pid] != nil || pendingArrivals.contains(record.pid)
                || couldBeSucceeded(record) else {
            retire(id)
            return
        }
        vanishing.insert(id)
        // `alreadyOpen`: anything else this scan finds is a window nothing announced.
        scan([target], attempt: 0, alreadyOpen: true)
        scheduler.schedule(after: Self.successionGrace) { [weak self] in
            guard let self, vanishing.contains(id) else { return }
            retire(id)
        }
    }

    /// Asked of the window server, since the app is mid-teardown. An empty list is a failed read, which is
    /// not evidence.
    private func couldBeSucceeded(_ record: WindowRegistry.Record) -> Bool {
        let list = enumerator.windowList()
        guard !list.isEmpty else { return true }
        return list.contains { entry in
            entry.pid == record.pid && entry.number != record.number
                && WindowIdentity.sameFrame(entry.frame, record.frame)
        }
    }

    private func retire(_ id: WindowId) {
        vanishing.remove(id)
        guard let record = registry.record(id) else { return }
        source.unwatch(window: id, of: record.pid)
        registry.forget(id)
        reading.remove(id)
        moved.remove(id)
        overdue.remove(id)
        stillness[id] = nil
        minimized.remove(id)
        fullScreen.remove(id)
        offGlass[id] = nil
        unshown.remove(id)
        hidden[record.pid]?.remove(id)
        emit(.windowDestroyed(id))
    }

    // Reconciliation (the standing question the notification stream cannot answer)

    private func reconcile() {
        guard !isStopped else { return }

        // The registrations first, since every gap below is downstream of one, and ahead of the paint
        // gate, being AX work on the lanes. An app or window whose registration was refused is deaf to us
        // until asked again, and a budget must end where this must not. Both are idempotent, so a healthy
        // desktop pays a lookup each.
        var watched: [pid_t: [WindowId]] = [:]
        for id in registry.ids where !vanishing.contains(id) {
            guard let record = registry.record(id) else { continue }
            watched[record.pid, default: []].append(id)
        }
        for (_, target) in apps.sorted(by: { $0.key < $1.key }) {
            register(target)
            if let ids = watched[target.pid] { source.watch(windows: ids, of: target.pid) }
        }
        // A move no report will repeat, unless a write out is answering for the window already.
        for id in overdue.sorted() where !reading.contains(id) && !writes.isWriting(id) {
            readFrame(of: id, attempt: Self.maxUnansweredAttempts)
        }
        if let ask = owedFocus {
            owedFocus = nil
            ask()
        }

        guard !isPainting() else { return }
        reconcileRound += 1

        let list = enumerator.windowList()
        // An empty list is a failed read, and believing it would retire the whole strip at once.
        guard !list.isEmpty else { return }
        let listed = Set(list.map(\.number))
        registry.pruneDeparted(keeping: listed)

        // Not `isOnScreen`: background tabs, other Spaces and the Dock are off screen and live. Through
        // `vanish`, so a window that closed unheard still gets the succession its notification would have
        // bought it.
        for id in registry.ids {
            guard let record = registry.record(id), !listed.contains(record.number) else { continue }
            vanish(id)
        }

        noteShown(list)

        let showing = Set(list.lazy.filter(\.isOnScreen).map(\.number))

        // On screen only, for the reason `Report.unclaimed` is.
        let strays = list.filter { $0.isOnScreen && registry.id(forNumber: $0.number) == nil }
        // A number that bound, or whose window closed, forfeits its history.
        unaccounted = unaccounted.filter { number, _ in strays.contains { $0.number == number } }

        var targets: [pid_t: ScanTarget] = [:]
        for stray in strays {
            let round = (unaccounted[stray.number] ?? 0) + 1
            unaccounted[stray.number] = round
            guard round <= Self.maxReconcileRounds, targets[stray.pid] == nil else { continue }
            if let target = apps[stray.pid] {
                targets[stray.pid] = target
                continue
            }
            // An app absent from `apps` is invisible to every notification we hold. Asked per pid rather
            // than of the sweep, which is what admits an accessory app: the window server has named it.
            if let target = enumerator.target(for: stray.pid) { targets[stray.pid] = target }
        }

        // An ordered-out window keeps its entry for as long as its process lives, so off screen buys a
        // scan and the join is the arbiter.
        let offScreen = Set(registry.ids.filter { id in
            guard let record = registry.record(id), !vanishing.contains(id),
                  listed.contains(record.number), !showing.contains(record.number),
                  !minimized.contains(id), hidden[record.pid]?.contains(id) != true
            else { return false }
            return true
        })
        // A window back on the glass, or gone from the list entirely, forfeits its history.
        offGlass = offGlass.filter { offScreen.contains($0.key) }
        for id in offScreen.sorted() {
            guard let record = registry.record(id) else { continue }
            let round = (offGlass[id] ?? 0) + 1
            offGlass[id] = round
            guard round <= Self.maxReconcileRounds, targets[record.pid] == nil,
                  let target = apps[record.pid] else { continue }
            targets[record.pid] = target
        }

        if showing != onGlass {
            onGlass = showing
            onStackChanged?()
        }

        guard !targets.isEmpty else { return }
        // `alreadyOpen`: emira didn't watch these open.
        scan(Array(targets.values), attempt: 0, alreadyOpen: true)
    }

    /// At most one scan per app in flight: rapid ⌘N presses would otherwise pile full re-scans onto one
    /// lane, each answering later than the window list it is joined against, which is the skew that costs
    /// a window its identity.
    private func scan(_ targets: [ScanTarget], attempt: Int, alreadyOpen: Bool = false) {
        let admitted = targets.filter { target in
            guard let inFlight = scanning[target.pid] else { return true }
            // The scan in flight is one of the requests that answer stands for, so its question merges
            // too: what the replay is left to announce is whatever that scan missed.
            let earlier = rescan[target.pid]
            rescan[target.pid] = ((earlier?.alreadyOpen ?? false) || alreadyOpen || inFlight,
                                  min(earlier?.attempt ?? attempt, attempt))
            return false
        }
        guard !admitted.isEmpty else { return }
        for target in admitted { scanning[target.pid] = alreadyOpen }
        enumerator.enumerate(apps: admitted, ignoring: unmanageable,
                             patient: attempt + 1 >= Self.maxScanAttempts) { [weak self] report in
            self?.absorb(report, attempt: attempt, alreadyOpen: alreadyOpen)
        }
    }

    private var unmanageable: AXEnumerator.Unmanageable {
        let entries = unaccounted.filter { $0.value >= Self.maxReconcileRounds }.keys
        let windows = rejectedSince.values.flatMap { since in
            since.filter { reconcileRound - $0.value + 1 >= Self.maxReconcileRounds }.keys
        }
        return AXEnumerator.Unmanageable(entries: Set(entries), windows: Set(windows))
    }

    /// `alreadyOpen` is carried down the retry chain: a boot window that needed a second attempt is no
    /// less already open.
    private func absorb(_ report: AXEnumerator.Report, attempt: Int, alreadyOpen: Bool = false) {
        for target in report.apps {
            scanning[target.pid] = nil
            ensureWatching(target, attempt: attempt, alreadyOpen: alreadyOpen)
        }

        let incomplete = Set(report.incompleteApps.map(\.pid))
        for target in report.apps {
            if incomplete.contains(target.pid) { pendingArrivals.insert(target.pid) }
            else { pendingArrivals.remove(target.pid) }
        }

        // A refusal forgets its date the first time a scan doesn't repeat it, so what `unmanageable`
        // writes off has stood for the whole budget.
        for target in report.apps {
            let refused = report.rejected[target.pid] ?? []
            var since = (rejectedSince[target.pid] ?? [:]).filter { refused.contains($0.key) }
            for window in refused where since[window] == nil { since[window] = reconcileRound }
            rejectedSince[target.pid] = since.isEmpty ? nil : since
        }

        // Watch before announcing: `windowCreated` pumps the reducer synchronously, and its placement
        // moves the window. A succession changed the element under its id, and `watch(windows:)` is
        // idempotent by id, so the old registration is dropped first or the new one would be skipped.
        for id in report.succeeded {
            guard let record = registry.record(id) else { continue }
            source.unwatch(window: id, of: record.pid)
        }

        var byApp: [pid_t: [WindowId]] = [:]
        for id in report.snapshots.map(\.id) + report.rebound + report.succeeded {
            guard let record = registry.record(id) else { continue }
            byApp[record.pid, default: []].append(id)
        }
        for (pid, ids) in byApp {
            source.watch(windows: ids, of: pid)
        }

        // Before anything is announced, or a new column would tile against a layout still holding the
        // ones it replaces.
        for id in report.departed where !isElsewhere(id) { retire(id) }

        // The deferred destroys this scan can settle, before the arrivals for the same reason. A scan that
        // still listed the window read AX before the element died, and settles nothing.
        let inherited = Set(report.succeeded)
        let stillListed = Set(report.rebound)
        let asked = Set(report.apps.map(\.pid))
        for id in vanishing.sorted() {
            guard let record = registry.record(id) else { vanishing.remove(id); continue }
            guard asked.contains(record.pid) else { continue }
            if inherited.contains(id) { vanishing.remove(id); continue }
            // Nor has one that may have missed an arrival ruled a successor out: waiting costs a retry
            // interval, and not waiting costs the column.
            guard !stillListed.contains(id), !report.mayHaveMissedAnArrival else { continue }
            retire(id)
        }

        for snapshot in report.snapshots {
            let met = alreadyOpen && !isNewborn(snapshot.id)
            emit(.windowCreated(met ? snapshot.metAlreadyOpen() : snapshot))
            // After the announcement, so the core knows the window. A window adopted already in full
            // screen moves no further, so nothing else would ask.
            checkFullScreen(snapshot.id, snapshot.frame)
        }
        // No later report corrects focus reported before the window bound: the element it named is the
        // answer, or failing that the active app is asked again.
        if let pending = unboundFocus, let id = registry.id(for: pending) {
            unboundFocus = nil
            resolveFocus(id)
        } else if focus == nil, let active,
           report.snapshots.contains(where: { registry.record($0.id)?.pid == active }) {
            readFocus(of: active)
        }

        // Asked for while the scan was out: ask again now, with the question that was asked.
        for target in report.apps {
            guard let request = rescan.removeValue(forKey: target.pid) else { continue }
            scan([target], attempt: request.attempt, alreadyOpen: request.alreadyOpen)
        }

        // The "asked too early" race: retry only the apps that failed.
        guard report.isIncomplete else { return }
        // Reported on the last attempt only — the earlier ones are the race being waited out, and saying
        // so every 150 ms would make the ordinary case look like a fault.
        if attempt + 1 >= Self.maxScanAttempts { onIncompleteScan?(report) }

        guard attempt + 1 < Self.maxScanAttempts else { return }
        let targets = report.incompleteApps
        scheduler.schedule(after: Self.rescanDelay) { [weak self] in
            self?.scan(targets, attempt: attempt + 1, alreadyOpen: alreadyOpen)
        }
    }

    /// A starting app is the same "asked too early" race as a failed bind, so its refusal is retried in
    /// the same budget, and after that is `reconcile`'s.
    private func ensureWatching(_ target: ScanTarget, attempt: Int, alreadyOpen: Bool = false) {
        apps[target.pid] = target
        register(target) { [weak self] in
            guard let self, attempt + 1 < Self.maxScanAttempts, apps[target.pid] != nil else { return }
            scheduler.schedule(after: Self.rescanDelay) { [weak self] in
                self?.scan([target], attempt: attempt + 1, alreadyOpen: alreadyOpen)
            }
        }
    }

    private func register(_ target: ScanTarget, onFailure: @MainActor @escaping () -> Void = {}) {
        guard !observing.contains(target.pid) else { return }
        // Optimistic, cleared on failure, so a second scan arriving mid-flight can't register twice.
        observing.insert(target.pid)
        source.watch(app: target) { [weak self] ok in
            guard let self, !ok else { return }
            observing.remove(target.pid)
            onFailure()
        }
    }

    // Focus (the report that isn't self-describing)

    private func resolveFocus(_ id: WindowId?) {
        checkShownAfterFade()
        switch intent.resolve(id) {
        // `focus` isn't advanced: it names the window a new report displaces, which this isn't.
        case .stale:
            return

        // We named this window ourselves, so it can't be macOS covering for one that died.
        case .expected:
            noteFocus(id)
            emit(.focusChanged(id, origin: .ours))
            return

        case .external:
            break
        }

        let displaced = focus
        let left = focusApp
        noteFocus(id)
        guard let displaced, displaced != id else {
            emit(.focusChanged(id, origin: .system))
            return
        }
        // Another app's window is focus leaving, and asking about the closing window would drop a click
        // away in the middle of a close.
        if let left, let from = focusApp, from != left {
            emit(.focusChanged(id, origin: .system))
            return
        }
        guard isLive(displaced) else { return }   // already known dead — free answer
        // A queued read too, so it carries the request order it left under.
        confirmAlive(displaced, thenFocus: id, since: intent.newest, attempt: 1)
    }

    private func confirmAlive(_ displaced: WindowId, thenFocus id: WindowId?,
                              since asked: FocusIntent.Ticket, attempt: Int) {
        source.isAlive(displaced) { [weak self] alive in
            guard let self, isLive(displaced), intent.isCurrent(asked), focus == id else { return }
            guard let alive else {
                let again: @MainActor () -> Void = { [weak self] in
                    self?.confirmAlive(displaced, thenFocus: id, since: asked, attempt: attempt + 1)
                }
                guard attempt < Self.maxUnansweredAttempts else { owedFocus = again; return }
                return again()
            }
            guard alive else { return }
            emit(.focusChanged(id, origin: .system))
        }
    }

    private func noteFocus(_ id: WindowId?) {
        focus = id
        focusApp = id.flatMap { registry.record($0)?.pid }
        if id != nil { unboundFocus = nil }
    }

    // Drawn (the fact no notification carries)

    /// Every managed window: which ones emira places is the core's to know.
    private func noteShown(_ list: [WindowListEntry]) {
        let drawn = Dictionary(list.map { ($0.number, $0.isDrawn) }, uniquingKeysWith: { first, _ in first })
        for id in registry.ids.sorted() where !vanishing.contains(id) {
            guard let number = registry.record(id)?.number, let shown = drawn[number],
                  shown == unshown.contains(id)          // i.e. the reading has changed
            else { continue }
            if shown { unshown.remove(id) } else { unshown.insert(id) }
            emit(.windowShown(id, shown))
        }
    }

    /// A focus report is when a float can be buried, or an app hands focus back from a window it is
    /// fading out. Only the latest report's.
    private func checkShownAfterFade() {
        shownCheck &+= 1
        checkShown(after: Self.fadeAllowance, generation: shownCheck)
    }

    /// Behind `reconcile`'s paint gate: a focus report usually starts a transition.
    private func checkShown(after delay: TimeInterval, generation mine: Int) {
        scheduler.schedule(after: delay) { [weak self] in
            guard let self, !isStopped, shownCheck == mine else { return }
            guard !isPainting() else { return checkShown(after: delay, generation: mine) }
            let list = enumerator.windowList()
            guard !list.isEmpty else { return }         // a failed read, for `reconcile`'s reason
            noteShown(list)
        }
    }

    // The settle (the release that waits for the window to stop)

    /// Nothing is written while a settle is open, so the reports it waits on carry no echo of our own.
    private func beginSettle() {
        endSettle()   // an up with no down under it: whatever was open belongs to the earlier release
        // Ahead of the wait: a press that moved nothing is finished now, so an app resizing itself during
        // the wait can't be latched as the hand's.
        emit(.dragReleased)
        isSettling = true
        settleId += 1
        let settle = settleId
        scheduler.schedule(after: Self.dragSettleLimit) { [weak self] in
            guard let self, isSettling, settleId == settle else { return }
            endSettle()
        }
        waitForQuiet()
    }

    private func waitForQuiet() {
        quietId += 1
        let (settle, quiet) = (settleId, quietId)
        scheduler.schedule(after: Self.dragSettleQuiet) { [weak self] in
            guard let self, isSettling, settleId == settle, quietId == quiet else { return }
            // A read still out restarts the wait when it answers.
            guard reading.isEmpty else { return }
            endSettle()
        }
    }

    /// The only way `dragEnded` is emitted.
    private func endSettle() {
        guard isSettling else { return }
        isSettling = false
        emit(.dragEnded)
    }

    // Stillness (the frame change nobody asked for)

    /// Nothing is compared: whether the window is where it belongs is the layout's question.
    private func waitForStillness(of id: WindowId) {
        let stamp = (stillness[id] ?? 0) + 1
        stillness[id] = stamp
        scheduler.schedule(after: Self.stillnessQuiet) { [weak self] in
            guard let self, stillness[id] == stamp else { return }
            stillness[id] = nil
            // A press while we waited makes this the drag's; a read still out restarts the wait.
            guard !isButtonDown, !isSettling, !reading.contains(id), isLive(id) else { return }
            emit(.windowSelfPlaced(id))
        }
    }

    // Frame reads (the coalescer)

    /// At most one read per window is in flight: a drag reports at the refresh rate and AX won't say
    /// where, so a move arriving while the read is out is honoured once when it returns.
    private func readFrame(of id: WindowId, attempt: Int = 1) {
        reading.insert(id)
        overdue.remove(id)
        source.readFrame(of: id) { [weak self] read in
            guard let self else { return }
            reading.remove(id)
            // `gone` says nothing: `windowVanished` reports the close.
            if case .frame(let frame) = read {
                // So a tab succession has a current rectangle to recognise.
                registry.noteFrame(id, frame)
                emit(.windowFrameChanged(id, frame))
                checkFullScreen(id, frame)
            }
            // An answer is evidence the window was still moving, which with no hand on it opens the
            // window's own wait. No answer is evidence of nothing.
            if isSettling { waitForQuiet() }
            else if !isButtonDown, read != .unanswered { waitForStillness(of: id) }
            if read == .unanswered { return askAgain(id, after: attempt) }
            guard moved.remove(id) != nil, isLive(id) else { return }
            readFrame(of: id)
        }
    }

    /// A move its app has not answered for is still owed a frame, and nothing else will ask: that report
    /// was the only one. A write going out answers instead, with its own read-back or a landing.
    private func askAgain(_ id: WindowId, after attempt: Int) {
        moved.remove(id)
        guard isLive(id) else { return }
        guard attempt < Self.maxUnansweredAttempts, !writes.isWriting(id) else {
            overdue.insert(id)
            return
        }
        readFrame(of: id, attempt: attempt + 1)
    }
}
