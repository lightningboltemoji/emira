import EmiraCore
import Foundation

/// The focus changes the shell asked for, which tell its own echo from the user's Cmd-Tab. One per
/// daemon, shared like `WindowRegistry`.
@MainActor
public final class FocusIntent {

    /// Long enough for two AX round trips on a lane a JVM services at its own pace, short enough that a
    /// genuine Cmd-Tab to a window we just asked for can't happen within it: that's the one report this
    /// can wrongly swallow.
    public static let defaultGrace: TimeInterval = 0.5

    public struct Ticket: Equatable, Sendable {
        fileprivate let number: UInt64
    }

    /// Both go on the record, since either provokes an echo; only `.focus` is a focus the core then holds.
    public enum Purpose: Equatable, Sendable {
        case focus
        case stacking
    }

    public enum Verdict: Equatable, Sendable {
        case expected
        /// The echo of a focus we asked for and then superseded.
        case stale
        case external
    }

    private let scheduler: any DelayScheduler
    private let grace: TimeInterval

    /// Never rewound: `isCurrent` must stay answerable long after a request is off the record.
    private var issued: UInt64 = 0

    /// Inside the current grace, newest last. Append-only: a request produces up to two reports (the
    /// app's notification and the activation read), so consuming an entry at its first echo would let
    /// the second through as external.
    private var requested: [WindowId?] = []

    /// The newest `.focus` request on the record.
    private var held: WindowId?

    /// Called as the record clears, with `held`, unless the newest request was for nothing.
    public var onCleared: (@MainActor (WindowId?) -> Void)?

    public init(scheduler: any DelayScheduler, grace: TimeInterval = FocusIntent.defaultGrace) {
        self.scheduler = scheduler
        self.grace = grace
    }

    public func request(_ id: WindowId?, for purpose: Purpose = .focus) -> Ticket {
        issued += 1
        requested.append(id)
        if purpose == .focus { held = id }
        let ticket = Ticket(number: issued)
        // `DelayScheduler` can't cancel, so the generation check keeps a superseded deadline from clearing
        // a record still being written to.
        scheduler.schedule(after: grace) { [weak self] in
            guard let self, issued == ticket.number else { return }
            // After a request for nothing the desktop can only name the window the sink took the
            // keyboard from, and reporting it would undo the verb that asked for nothing.
            let askedForNothing = requested.last.map { $0 == nil } ?? false
            requested.removeAll()
            let ours = held
            held = nil
            if !askedForNothing { onCleared?(ours) }
        }
        return ticket
    }

    /// A reading of the window server taken while this is false can be behind the record.
    public var isQuiet: Bool { requested.isEmpty }

    /// Not cleared when the report arrives: the write's completion and its echo cross different hops
    /// onto the main actor, and either may land first.
    public func isCurrent(_ ticket: Ticket) -> Bool { ticket.number == issued }

    /// Taken before a question leaves on a lane: `isCurrent` on it when the answer lands says whether
    /// anything was asked for in between.
    public var newest: Ticket { Ticket(number: issued) }

    /// Never edits the record. `nil` is `external`: swallowing it would leave the core's focus on a window
    /// the user has stopped typing into.
    public func resolve(_ id: WindowId?) -> Verdict {
        guard let id, let newest = requested.last else { return .external }
        if id == newest { return .expected }
        return requested.contains(id) ? .stale : .external
    }
}
