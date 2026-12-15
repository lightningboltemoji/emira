import AppKit
import EmiraCore

// A local monitor, installed only while listening so it can't outlive the recording and eat keystrokes.
// It runs before dispatch, so `⏎` and `⎋` record themselves rather than saving or cancelling; a second
// click on the bubble cancels. Chords the window server takes first (`⌘Space`, `⌘⇥`) never arrive, and
// look like modifiers held and let go with no key between: `.systemHeld`.

@MainActor
final class ChordRecorder {

    enum Reading: Equatable {
        case chord(KeyChord)
        /// A media key, the keypad, `fn` itself: refused out loud, since a recorder that ignored a press
        /// would look broken.
        case unnameable(keyCode: UInt16)
        case systemHeld(KeyModifiers)

        var refusal: String? {
            switch self {
            case .chord:
                return nil
            case .unnameable:
                return "emira has no name for that key."
            // A possibility, not a verdict: a hand let go without pressing anything looks the same from
            // in here.
            case .systemHeld:
                return "Nothing arrived — macOS may already own that combination."
            }
        }
    }

    /// macOS sets the fn flag on the arrows, the F-keys and home/end/page keys whether or not fn is
    /// held, so it's stripped from a function-class key; otherwise a bare `←` would read as `fn-left`,
    /// which the file refuses.
    static func read(keyCode: UInt16, flags: NSEvent.ModifierFlags) -> Reading {
        guard let key = Key(virtualKeyCode: keyCode) else { return .unnameable(keyCode: keyCode) }
        var modifiers = self.modifiers(flags)
        if key.isFunctionClass { modifiers.remove(.function) }
        return .chord(KeyChord(modifiers, key))
    }

    static func modifiers(_ flags: NSEvent.ModifierFlags) -> KeyModifiers {
        var modifiers: KeyModifiers = []
        if flags.contains(.command)  { modifiers.insert(.command) }
        if flags.contains(.option)   { modifiers.insert(.option) }
        if flags.contains(.control)  { modifiers.insert(.control) }
        if flags.contains(.shift)    { modifiers.insert(.shift) }
        if flags.contains(.function) { modifiers.insert(.function) }
        return modifiers
    }

    private(set) var isListening = false
    private var monitor: Any?
    private var held: KeyModifiers = []
    private var tookKey = false

    /// `onReading` gets every press until `stop()`, refusals included.
    func start(_ onReading: @escaping @MainActor (Reading) -> Void) {
        guard !isListening else { return }
        isListening = true
        held = []
        tookKey = false
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .flagsChanged]) {
            [weak self] event in
            guard let self else { return event }
            return self.take(event, reporting: onReading)
        }
    }

    func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        isListening = false
        held = []
        tookKey = false
    }

    /// Isolated: removing the monitor is main-actor work, and a recorder released while listening would
    /// leave one installed for good.
    isolated deinit {
        if let monitor { NSEvent.removeMonitor(monitor) }
    }

    func keyDown(keyCode: UInt16, flags: NSEvent.ModifierFlags) -> Reading {
        tookKey = true
        return Self.read(keyCode: keyCode, flags: flags)
    }

    /// Every combination macOS keeps carries one of these; a bare `⌥` or `⇧` let go is someone
    /// hesitating.
    static let reserved: KeyModifiers = [.command, .control]

    /// Accumulated rather than read off the last word: letting go of `⌘⇧` sends `⇧` and then nothing.
    func flagsChanged(_ flags: NSEvent.ModifierFlags) -> Reading? {
        let now = Self.modifiers(flags)
        guard now.isEmpty else {
            held.formUnion(now)
            return nil
        }
        defer {
            held = []
            tookKey = false
        }
        guard !tookKey, !held.isDisjoint(with: Self.reserved) else { return nil }
        return .systemHeld(held)
    }

    private func take(_ event: NSEvent, reporting onReading: @MainActor (Reading) -> Void) -> NSEvent? {
        switch event.type {
        case .keyDown:
            onReading(keyDown(keyCode: event.keyCode, flags: event.modifierFlags))
            return nil
        case .flagsChanged:
            // Passed through: AppKit tracks the modifier state off these.
            if let reading = flagsChanged(event.modifierFlags) { onReading(reading) }
            return event
        default:
            return event
        }
    }
}
