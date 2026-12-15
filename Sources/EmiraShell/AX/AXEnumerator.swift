import AppKit
import EmiraCore
import Foundation

// A scan reports only what changed: re-announcing a known window would yank focus, since the core
// focuses new windows.

public struct ScanTarget: Sendable, Equatable {
    public let pid: pid_t
    public let bundleId: String

    public init(pid: pid_t, bundleId: String) {
        self.pid = pid
        self.bundleId = bundleId
    }
}

public struct ScannedWindow: Sendable {
    public let observed: ObservedWindow
    let element: AXWindow

    init(observed: ObservedWindow, element: AXWindow) {
        self.observed = observed
        self.element = element
    }
}

/// The window list travels with each app's windows because the join matches on the frame: a window that
/// moves between the two reads matches nothing. One list per fan-out would be stale, for every app that
/// answered early, by the latency of the slowest.
public struct ScanAnswer: Sendable {
    public let windows: [ScannedWindow]
    public let entries: [WindowListEntry]
    /// `false` makes `windows` a prefix, so a window missing from it says nothing.
    public let isComplete: Bool

    public init(windows: [ScannedWindow], entries: [WindowListEntry], isComplete: Bool = true) {
        self.windows = windows
        self.entries = entries
        self.isComplete = isComplete
    }
}

@MainActor
public protocol WindowSource {
    /// The sweep, with nothing pointing at any one app: narrower than `target(for:)`.
    func applications() -> [ScanTarget]
    /// Calls `completion` exactly once, even for an app answering with nothing. `patient` gives each
    /// window `AXClient.patientTimeout`.
    func windows(of target: ScanTarget, patient: Bool,
                 then completion: @escaping @MainActor (ScanAnswer) -> Void)
    func windowList() -> [WindowListEntry]
    /// An app asked about because a window of it is already on screen, so wider than the sweep, which
    /// has to guess which apps are worth the footprint.
    func target(for pid: pid_t) -> ScanTarget?
    /// Every rectangle AppKit may fit a window into the first time it shows it: each display's frame
    /// and its visible frame.
    func screenAreas() -> [Rect]
}

public extension WindowSource {
    func target(for pid: pid_t) -> ScanTarget? {
        applications().first { $0.pid == pid }
    }

    func screenAreas() -> [Rect] { [] }
}

@MainActor
public final class AXEnumerator {

    public struct Report: Sendable {
        /// New to management, back to front: dispatch these as `windowCreated`, and only these, in this
        /// order.
        public let snapshots: [WindowSnapshot]
        /// Already managed, element refreshed.
        public let rebound: [WindowId]
        /// Ids already moved onto a successor (a native tab group selecting another tab). The caller owes
        /// each a fresh observer, since the element behind it has changed.
        public let succeeded: [WindowId]
        /// No longer listed, with nothing standing in for them: the caller forgets them.
        public let departed: [WindowId]
        /// No longer listed but still on screen: a live window this scan failed to read, so no departure.
        public let undescribed: [WindowId]
        public let apps: [ScanTarget]
        /// What a retry revisits, rather than the whole set, which would re-read every window to
        /// re-confirm what already bound.
        public let incompleteApps: [ScanTarget]
        public let seenWindows: Int
        public let unbound: [Unbound]
        /// On-screen entries of the scanned apps that AX didn't describe: a reason to ask again.
        public let unclaimed: Int
        /// `unbound` by element, which a later scan recognises the window by where title and frame can't.
        let rejected: [pid_t: Set<AXWindow>]

        public var scannedApps: Int { apps.count }
        public var boundWindows: Int { snapshots.count + rebound.count }
        public var isIncomplete: Bool { !incompleteApps.isEmpty }
        /// Narrower than `isIncomplete`, which also counts windows already managed, and those are no
        /// candidates to stand in for anybody.
        public var mayHaveMissedAnArrival: Bool { !unbound.isEmpty || unclaimed > 0 }

        public struct Unbound: Sendable, Equatable {
            public let bundleId: String
            public let title: String
            public let frame: Rect
            public let reason: WindowIdentity.Rejection.Reason
        }

        public var summary: String {
            var line = "\(boundWindows)/\(seenWindows) windows bound across \(scannedApps) apps"
            if !succeeded.isEmpty { line += "; \(succeeded.count) tab succession(s)" }
            if !departed.isEmpty { line += "; \(departed.count) no longer listed" }
            if !undescribed.isEmpty {
                line += "; \(undescribed.count) managed but undescribed (still on screen)"
            }
            if !unbound.isEmpty {
                line += "; unbound: " + unbound
                    .map { "\($0.bundleId) “\($0.title)” (\($0.reason.rawValue))" }
                    .joined(separator: ", ")
            }
            if unclaimed > 0 { line += "; \(unclaimed) listed but not described by AX" }
            return line
        }
    }

    /// Windows the caller has stopped trying to bind, which the join doesn't read as an arrival still to
    /// place. That's a question of history, which one scan doesn't have.
    public struct Unmanageable: Sendable, Equatable {
        public var entries: Set<CGWindowID>
        public var windows: Set<AXWindow>

        public init(entries: Set<CGWindowID> = [], windows: Set<AXWindow> = []) {
            self.entries = entries
            self.windows = windows
        }

        public static let none = Unmanageable()
    }

    private let source: any WindowSource
    private let registry: WindowRegistry

    public init(source: any WindowSource, registry: WindowRegistry) {
        self.source = source
        self.registry = registry
    }

    public func enumerate(completion: @escaping @MainActor (Report) -> Void) {
        enumerate(apps: source.applications(), completion: completion)
    }

    public func enumerate(apps targets: [ScanTarget], ignoring unmanageable: Unmanageable = .none,
                          patient: Bool = false,
                          completion: @escaping @MainActor (Report) -> Void) {
        guard !targets.isEmpty else {
            completion(Report(snapshots: [], rebound: [], succeeded: [], departed: [], undescribed: [],
                              apps: [], incompleteApps: [], seenWindows: 0, unbound: [], unclaimed: 0,
                              rejected: [:]))
            return
        }

        let gather = Gather(pending: targets.count)
        for target in targets {
            source.windows(of: target, patient: patient) { [self] answer in
                gather.answers[target.pid] = answer
                gather.pending -= 1
                guard gather.pending == 0 else { return }
                completion(finish(gather.answers, apps: targets, ignoring: unmanageable))
            }
        }
    }

    public func applications() -> [ScanTarget] { source.applications() }

    public func windowList() -> [WindowListEntry] { source.windowList() }

    public func screenAreas() -> [Rect] { source.screenAreas() }

    public func target(for pid: pid_t) -> ScanTarget? { source.target(for: pid) }

    /// One app at a time, against the list that app answered with: `bind` narrows by owner before it
    /// compares frames, so per-app costs no outcome.
    private func finish(_ answers: [pid_t: ScanAnswer], apps: [ScanTarget],
                        ignoring unmanageable: Unmanageable) -> Report {
        var snapshots: [WindowSnapshot] = []
        var rebound: [WindowId] = []
        var succeeded: [WindowId] = []
        var departed: [WindowId] = []
        var undescribed: [WindowId] = []
        var unbound: [Report.Unbound] = []
        var incompleteApps: [ScanTarget] = []
        var seenWindows = 0
        var unclaimed = 0
        var rejected: [pid_t: Set<AXWindow>] = [:]
        let screens = source.screenAreas()

        for target in apps {
            let answer = answers[target.pid] ?? ScanAnswer(windows: [], entries: [])
            seenWindows += answer.windows.count
            let outcome = join(answer, of: target, ignoring: unmanageable, onto: screens)

            snapshots += outcome.snapshots
            rebound += outcome.rebound
            succeeded += outcome.succeeded
            departed += outcome.departed
            undescribed += outcome.undescribed
            unbound += outcome.unbound
            unclaimed += outcome.unclaimed
            if !outcome.rejected.isEmpty { rejected[target.pid] = outcome.rejected }
            if outcome.isIncomplete { incompleteApps.append(target) }
        }

        return Report(snapshots: ordered(snapshots, along: apps.lazy.compactMap { answers[$0.pid] }
                                                          .first?.entries ?? []),
                      rebound: rebound,
                      succeeded: succeeded.sorted(), departed: departed, undescribed: undescribed,
                      apps: apps, incompleteApps: incompleteApps, seenWindows: seenWindows,
                      unbound: unbound, unclaimed: unclaimed, rejected: rejected)
    }

    /// Back to front along the window server's list, since adoption order seeds the core's record of
    /// stacking. A window the list doesn't mention is off screen, and goes furthest back.
    private func ordered(_ snapshots: [WindowSnapshot],
                         along entries: [WindowListEntry]) -> [WindowSnapshot] {
        guard snapshots.count > 1 else { return snapshots }
        let depth = Dictionary(entries.enumerated().map { ($1.number, $0) },
                               uniquingKeysWith: { first, _ in first })
        func rank(_ snapshot: WindowSnapshot) -> Int {
            registry.record(snapshot.id).flatMap { depth[$0.number] } ?? Int.max
        }
        // The id breaks the tie the list cannot: two windows it does not list at all.
        return snapshots.sorted { a, b in
            let (x, y) = (rank(a), rank(b))
            return x == y ? a.id < b.id : x > y
        }
    }

    private struct AppOutcome {
        var snapshots: [WindowSnapshot] = []
        var rebound: [WindowId] = []
        var succeeded: [WindowId] = []
        var departed: [WindowId] = []
        var undescribed: [WindowId] = []
        var unbound: [Report.Unbound] = []
        var rejected: Set<AXWindow> = []
        var unclaimed = 0
        var stoppedAnswering = false
        var isIncomplete: Bool {
            !unbound.isEmpty || unclaimed > 0 || !undescribed.isEmpty || stoppedAnswering
        }
    }

    /// A window we already know is never re-joined: the two sides are read at different instants and we
    /// move windows in between, so a stale read can report window A at the frame B has since taken and
    /// match B's entry uniquely.
    private func join(_ answer: ScanAnswer, of target: ScanTarget,
                      ignoring unmanageable: Unmanageable, onto screens: [Rect]) -> AppOutcome {
        var outcome = AppOutcome()
        outcome.stoppedAnswering = !answer.isComplete

        var fresh: [ScannedWindow] = []
        for window in answer.windows {
            if let id = registry.id(for: window.element) {
                if let record = registry.record(id) {
                    registry.adopt(window.observed, element: window.element, number: record.number)
                }
                outcome.rebound.append(id)
            } else {
                fresh.append(window)
            }
        }

        // Minus entries already bound, so a stale frame can't claim a known window's entry.
        let available = answer.entries.filter {
            $0.pid == target.pid && registry.id(forNumber: $0.number) == nil
        }
        let binding = WindowIdentity.bind(fresh.map(\.observed), to: available)

        // The second join: managed windows of this app that AX didn't describe this time, almost always a
        // native tab going to the background, which posts nothing. Absence is judged only from a whole
        // answer. One that described nothing (a timeout, a missing grant and a quitting process alike),
        // stopped partway, or disagrees with the window list (what a successor looks like a moment before
        // we can see it) would cost a column if believed, so the app is skipped and `isIncomplete` asks
        // again. A tab group always leaves its selected tab behind, so the case this exists for never
        // rides on a short scan.
        //
        // A disagreement the caller has written off (`unmanageable`) isn't that race: a successor is
        // moments old, and a window the app keeps for good would hold back its every departure.
        let matched = Set(binding.matches.map(\.number))
        let unplacedArrival = binding.rejections.contains {
            !unmanageable.windows.contains(fresh[$0.observed].element)
        }
        let unclaimedEntry = available.contains {
            $0.isOnScreen && !matched.contains($0.number) && !unmanageable.entries.contains($0.number)
        }
        let disagrees = unplacedArrival || unclaimedEntry
        let listed = Set(outcome.rebound)
        let unjudged = answer.windows.isEmpty || !answer.isComplete || disagrees
        let departures = unjudged ? [] : registry.records(ofApps: [target.pid])
            .filter { !listed.contains($0.id) }
            .map { WindowIdentity.Departure(id: $0.id, pid: $0.pid, frame: $0.frame) }
        let arrivals = binding.matches.map { fresh[$0.observed].observed }
        let (successions, orphaned) = WindowIdentity.succeed(departed: departures, arrived: arrivals,
                                                             onto: screens)

        // Applied before anything is adopted: a succeeded arrival must not also mint an id of its own.
        var leaving = orphaned
        var inherited: Set<Int> = []
        for succession in successions {
            let match = binding.matches[succession.arrived]
            let window = fresh[match.observed]
            guard registry.rebind(succession.departed, to: match.number,
                                  observed: window.observed, element: window.element) else {
                // The number already belongs to someone: the arrival keeps its own identity and the
                // departure leaves, as if no successor had been found.
                leaving.append(succession.departed)
                continue
            }
            inherited.insert(succession.arrived)
            outcome.succeeded.append(succession.departed)
        }

        // A departure with no successor rests on the app's silence alone, and is the one answer here
        // nobody can take back: no second `AXWindowCreated` comes for a window that never closed. A window
        // `snapshot` found no frame for drops out of its app's answer too, so a departure is believed only
        // when the window server shows nothing there: a background tab is ordered out, and a live window
        // AX declined to describe is still on screen. (AX keeps listing minimized windows.)
        let visible = Set(answer.entries.lazy.filter(\.isOnScreen).map(\.number))
        for id in leaving.sorted() {
            guard let number = registry.record(id)?.number else { continue }
            if visible.contains(number) { outcome.undescribed.append(id) } else {
                outcome.departed.append(id)
            }
        }

        var claimed: Set<CGWindowID> = []
        for (index, match) in binding.matches.enumerated() {
            // Bound to an id that already exists, so not news.
            guard !inherited.contains(index) else {
                claimed.insert(match.number)
                continue
            }
            guard let snapshot = registry.adopt(fresh[match.observed].observed,
                                                element: fresh[match.observed].element,
                                                number: match.number) else { continue }
            claimed.insert(match.number)
            outcome.snapshots.append(snapshot)
        }
        outcome.unbound = binding.rejections.map { rejection in
            let observed = fresh[rejection.observed].observed
            return Report.Unbound(bundleId: observed.bundleId, title: observed.title,
                                  frame: observed.frame, reason: rejection.reason)
        }
        outcome.rejected = Set(binding.rejections.map { fresh[$0.observed].element })

        // Only on-screen entries count: ordinary apps carry layer-0 entries that are never windows
        // (Ghostty, Safari and Finder each list off-screen strips at the origin), which would make every
        // scan of them incomplete. A window on another Space or in the Dock is adopted by the notification
        // that brings it back, or by reconciliation.
        outcome.unclaimed = available.count { $0.isOnScreen && !claimed.contains($0.number) }
        return outcome
    }

    @MainActor
    private final class Gather {
        var answers: [pid_t: ScanAnswer] = [:]
        var pending: Int

        init(pending: Int) {
            self.pending = pending
        }
    }
}

@MainActor
public final class AXWindowSource: WindowSource {

    private let client: AXClient

    public init(client: AXClient) {
        self.client = client
    }

    /// `.accessory` and `.prohibited` processes outnumber regular apps by an order of magnitude, and
    /// their AX trees cost footprint for nothing tileable.
    public func applications() -> [ScanTarget] {
        let me = ProcessInfo.processInfo.processIdentifier
        return NSWorkspace.shared.runningApplications.compactMap { app in
            guard app.activationPolicy == .regular, !app.isTerminated,
                  app.processIdentifier != me, app.processIdentifier > 0,
                  let appId = app.appId
            else { return nil }
            return ScanTarget(pid: app.processIdentifier, bundleId: appId)
        }
    }

    /// `.prohibited` stays out: it can't be activated, so its column could never take focus. Excluding
    /// us matters here, since the daemon is itself `.accessory`.
    public func target(for pid: pid_t) -> ScanTarget? {
        guard pid > 0, pid != ProcessInfo.processInfo.processIdentifier,
              let app = NSRunningApplication(processIdentifier: pid), !app.isTerminated,
              app.activationPolicy != .prohibited,
              let appId = app.appId
        else { return nil }
        return ScanTarget(pid: pid, bundleId: appId)
    }

    /// The first window the app doesn't answer for ends the pass: one timeout against a hung app, not one
    /// per window.
    public func windows(of target: ScanTarget, patient: Bool,
                        then completion: @escaping @MainActor (ScanAnswer) -> Void) {
        client.perform(app: target.pid) { application in
            var windows: [ScannedWindow] = []
            var isComplete = true
            for window in application.windows() {
                do {
                    guard let observed = try patient
                        ? window.snapshot(bundleId: target.bundleId, within: AXClient.patientTimeout)
                        : window.snapshot(bundleId: target.bundleId)
                    else { continue }
                    windows.append(ScannedWindow(observed: observed, element: window))
                } catch {
                    isComplete = false
                    break
                }
            }
            return ScanAnswer(windows: windows, entries: WindowListEntry.current(), isComplete: isComplete)
        } then: { answer in
            completion(answer)
        }
    }

    public func windowList() -> [WindowListEntry] {
        WindowListEntry.current()
    }

    /// Read live rather than from the display set the core was handed: this is a question about where
    /// AppKit puts a window right now.
    public func screenAreas() -> [Rect] {
        let geometry = ScreenGeometry.current()
        return NSScreen.screens.flatMap { [geometry.core($0.frame), geometry.core($0.visibleFrame)] }
    }
}
