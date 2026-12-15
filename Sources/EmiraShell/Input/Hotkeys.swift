import Foundation
import EmiraCore

public typealias HotkeyId = UInt32

/// `bind` returning `false` (another app holds the chord, or this registry can't take it) is a normal
/// outcome, not an error. A press arrives on the main actor with the id that was bound, and `unbind` of
/// an unknown id does nothing.
@MainActor
public protocol HotkeyBinder: AnyObject {
    /// Called once, before the first `bind`.
    func start(_ onPress: @escaping @MainActor (HotkeyId) -> Void)

    func bind(_ chord: KeyChord, to id: HotkeyId) -> Bool

    func unbind(_ id: HotkeyId)

    func stop()
}

@MainActor
public final class SplitHotkeyBinder: HotkeyBinder {

    private let carbon: any HotkeyBinder
    private let function: any HotkeyBinder

    /// Asking the wrong registry to unbind would silently leave the chord registered.
    private var owners: [HotkeyId: any HotkeyBinder] = [:]

    public init(carbon: any HotkeyBinder, function: any HotkeyBinder) {
        self.carbon = carbon
        self.function = function
    }

    public func start(_ onPress: @escaping @MainActor (HotkeyId) -> Void) {
        carbon.start(onPress)
        function.start(onPress)
    }

    public func bind(_ chord: KeyChord, to id: HotkeyId) -> Bool {
        let binder = chord.modifiers.contains(.function) ? function : carbon
        guard binder.bind(chord, to: id) else { return false }
        owners[id] = binder
        return true
    }

    public func unbind(_ id: HotkeyId) {
        owners.removeValue(forKey: id)?.unbind(id)
    }

    public func stop() {
        owners.removeAll()
        carbon.stop()
        function.stop()
    }
}

@MainActor
public final class HotkeyManager {

    public struct Outcome: Equatable {
        public var bound: [KeyChord] = []
        public var rejected: [KeyChord] = []
        public var isUnchanged = false

        public var summary: String {
            if isUnchanged { return "unchanged" }
            var text = bound.isEmpty ? "none bound" : "\(bound.count) bound"
            if !rejected.isEmpty {
                text += ", \(rejected.count) refused (taken by another app, or the AX grant revoked): "
                    + rejected.map(\.description).joined(separator: ", ")
            }
            return text
        }
    }

    private let binder: any HotkeyBinder
    private let sink: EventSink

    private var commands: [HotkeyId: Command] = [:]

    private var live: [KeyBinding]?

    /// Minted monotonically and never reused: a press racing an unbind arrives with an id nothing
    /// answers to and is dropped, where a recycled id would fire whatever command inherited it.
    private var nextId: HotkeyId = 1

    private var started = false

    /// `nil` when not suspended, unlike `[]`, which is a config that binds nothing.
    private var suspended: [KeyBinding]?

    public init(binder: any HotkeyBinder, sink: EventSink) {
        self.binder = binder
        self.sink = sink
    }

    /// An unchanged list must stay a no-op: every reload arrives here, and re-taking a chord opens a
    /// moment in which the keystroke reaches another app.
    @discardableResult
    public func apply(_ bindings: [KeyBinding]) -> Outcome {
        // A reload while suspended (the suspend itself applies `[]`) changes only what `resume` takes.
        if suspended != nil, !bindings.isEmpty {
            let changed = suspended != bindings
            suspended = bindings
            return Outcome(isUnchanged: !changed)
        }
        if let live, live == bindings { return Outcome(isUnchanged: true) }

        if !started {
            started = true
            binder.start { [weak self] id in self?.fire(id) }
        }

        for id in commands.keys { binder.unbind(id) }
        commands.removeAll()

        var outcome = Outcome()
        for binding in bindings {
            let id = nextId
            nextId += 1
            if binder.bind(binding.chord, to: id) {
                commands[id] = binding.command
                outcome.bound.append(binding.chord)
            } else {
                outcome.rejected.append(binding.chord)
            }
        }
        live = bindings
        return outcome
    }

    /// What to restore is held here, not by the caller, whose copy of the config goes stale across a
    /// reload.
    public func suspend() {
        guard suspended == nil else { return }
        suspended = live ?? []
        apply([])
    }

    public func resume() {
        guard let bindings = suspended else { return }
        suspended = nil
        apply(bindings)
    }

    public func stop() {
        guard started else { return }
        binder.stop()
        started = false
        commands.removeAll()
        live = nil
        suspended = nil
    }

    private func fire(_ id: HotkeyId) {
        guard let command = commands[id] else { return }   // a race with an unbind; see `nextId`
        sink(.command(command))
    }
}
