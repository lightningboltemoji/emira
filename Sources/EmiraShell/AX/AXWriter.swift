import AppKit
import EmiraCore
import Foundation

public struct WindowMove: Sendable {
    public let record: WindowRegistry.Record
    public let target: Rect
    /// The write is identical to a tiled `setFrame`; what its landing means is not.
    public let isPark: Bool
    public let crossesDisplays: Bool

    public init(record: WindowRegistry.Record, target: Rect, isPark: Bool = false,
                crossesDisplays: Bool = false) {
        self.record = record
        self.target = target
        self.isPark = isPark
        self.crossesDisplays = crossesDisplays
    }
}

public struct WindowLanding: Sendable, Equatable {
    public let id: WindowId
    public let accepted: Bool
    public let frame: Rect?

    public init(id: WindowId, accepted: Bool, frame: Rect?) {
        self.id = id
        self.accepted = accepted
        self.frame = frame
    }
}

@MainActor
public protocol WindowWriter {
    /// One app's windows, in order. Calls `completion` exactly once, even for an empty group or an app
    /// that's gone.
    func place(_ moves: [WindowMove], of app: pid_t,
               then completion: @escaping @MainActor ([WindowLanding]) -> Void)

    /// Puts the request on the `FocusIntent` record, since its echo is told from the user's own Cmd-Tab
    /// only by what we asked for. Calls `completion` once it has activated the app, and not when a newer
    /// focus superseded it or every route to the front was refused.
    func focus(_ window: WindowRegistry.Record, then completion: @escaping @MainActor () -> Void)

    /// `focus` for stacking: the pin fence bringing a pin's app above what is landing across it. Apart
    /// from `focus` because the core doesn't hold the focus it causes, and the record has to know which
    /// of its requests it does.
    func bringForward(_ window: WindowRegistry.Record, then completion: @escaping @MainActor () -> Void)

    /// Raise a window within its app's stack, without touching focus.
    func raise(_ window: WindowRegistry.Record)

    /// `focus`, unless the system says the window can no longer hold it, and then silent.
    func restoreFocus(_ window: WindowRegistry.Record, then completion: @escaping @MainActor () -> Void)

    /// Onto the focus sink standing on `display`. `focus`'s record and completion contract, and silent
    /// with no sink.
    func focusNothing(on display: Rect, then completion: @escaping @MainActor () -> Void)

    /// Says whether the app answered. Whether the window goes is a destroy observation: an app may
    /// refuse, or put up a save sheet and close later, or never.
    func close(_ window: WindowRegistry.Record, then completion: @escaping @MainActor (Bool) -> Void)
}

@MainActor
public final class AXWindowWriter: WindowWriter {

    private let client: AXClient
    private let intent: FocusIntent
    private let sink: FocusSink?

    public init(client: AXClient, intent: FocusIntent, sink: FocusSink? = nil) {
        self.client = client
        self.intent = intent
        self.sink = sink
    }

    public func place(_ moves: [WindowMove], of app: pid_t,
                      then completion: @escaping @MainActor ([WindowLanding]) -> Void) {
        client.perform(app: app) { application in
            // One suspension around the whole group: each toggle makes Chromium and JVM apps rebuild their
            // accessibility tree.
            application.withEnhancedUserInterfaceSuspended {
                moves.map { move in
                    let outcome = move.record.element.place(at: move.target,
                                                            crossing: move.crossesDisplays)
                    return WindowLanding(id: move.record.id,
                                         accepted: outcome.accepted, frame: outcome.actual)
                }
            }
        } then: { landings in
            completion(landings)
        }
    }

    /// Two focus commands to two apps are two lanes with nothing between them, so a congested one could
    /// activate after a later command's and leave the wrong app in front. A superseded request drops its
    /// activation instead: newest wins. Its `makeKey` still runs, since that can't bring an app forward
    /// on its own. `AXFrontmost` goes out only when `activate()` is refused, so the common path keeps its
    /// latency.
    public func focus(_ window: WindowRegistry.Record,
                      then completion: @escaping @MainActor () -> Void) {
        focus(window, correcting: false, then: completion)
    }

    public func bringForward(_ window: WindowRegistry.Record,
                             then completion: @escaping @MainActor () -> Void) {
        focus(window, correcting: false, for: .stacking, then: completion)
    }

    /// `canHoldFocus` is asked before `makeKey`, which alone brings a hidden app back, and again at the
    /// last instant before activating.
    public func restoreFocus(_ window: WindowRegistry.Record,
                             then completion: @escaping @MainActor () -> Void) {
        guard Self.canHoldFocus(pid: window.pid, window: window.number) else { return }
        focus(window, correcting: true, then: completion)
    }

    public func focusNothing(on display: Rect, then completion: @escaping @MainActor () -> Void) {
        guard let sink, let pid = sink.readyPid() else { return }
        let ticket = intent.request(nil)
        sink.stand(on: display)
        client.perform(app: pid) { $0.makeFrontmost() } then: { [intent] raised in
            guard raised, intent.isCurrent(ticket) else { return }
            completion()
        }
    }

    private func focus(_ window: WindowRegistry.Record, correcting: Bool,
                       for purpose: FocusIntent.Purpose = .focus,
                       then completion: @escaping @MainActor () -> Void) {
        let ticket = intent.request(window.id, for: purpose)
        let element = window.element
        let pid = window.pid
        let number = window.number
        client.perform(app: pid) { _ in
            element.makeKey()
        } then: { [intent, client] _ in
            guard intent.isCurrent(ticket) else { return }
            guard !correcting || Self.canHoldFocus(pid: pid, window: number) else { return }
            // Nil when the process exited between the two halves — a normal race, and the observers
            // will report the truth.
            if NSRunningApplication(processIdentifier: pid)?.activate() == true {
                return completion()
            }
            let application = client.application(for: pid)
            client.perform(app: pid) { _ in
                application.makeFrontmost()
            } then: { raised in
                guard raised else { return }   // nothing came forward: nothing to report
                completion()
            }
        }
    }

    /// `.accessory` must pass: an agent with a window can hold focus.
    private static func canHoldFocus(pid: pid_t, window number: CGWindowID) -> Bool {
        guard let app = NSRunningApplication(processIdentifier: pid),
              !app.isTerminated, !app.isHidden, app.activationPolicy != .prohibited
        else { return false }
        let listed = CGWindowListCopyWindowInfo([.optionIncludingWindow], number) as? [[String: Any]]
        guard let info = listed?.first else { return false }   // no longer a window at all
        return info[kCGWindowIsOnscreen as String] as? Bool ?? false
    }

    public func raise(_ window: WindowRegistry.Record) {
        let element = window.element
        client.perform(app: window.pid) { _ in
            element.raise()
        } then: { _ in }
    }

    public func close(_ window: WindowRegistry.Record,
                      then completion: @escaping @MainActor (Bool) -> Void) {
        let element = window.element
        client.perform(app: window.pid) { _ in
            (try? element.close()) != nil
        } then: { completion($0) }
    }
}
