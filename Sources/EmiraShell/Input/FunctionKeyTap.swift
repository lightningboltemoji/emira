import CoreGraphics
import Foundation
import EmiraCore

// The tap runs on its own thread and never waits for the main actor: matching is one lookup under a
// lock, and the hop to the main actor is `async`, after the decision to consume. So a main actor blocked
// on AX can't delay a keystroke.

private struct Match: Hashable {
    let keyCode: Int64
    let flags: UInt64
}

/// Everything else macOS sets (`maskNonCoalesced` on every event, caps lock, the arrows' numeric-pad
/// bit) is masked out, or an exact compare would never match.
private let matchedFlags: CGEventFlags = [
    .maskCommand, .maskAlternate, .maskControl, .maskShift, .maskSecondaryFn,
]

/// Shared with the tap thread, so every member is behind the lock.
private final class Registry: @unchecked Sendable {
    private let lock = NSLock()
    private var bindings: [Match: HotkeyId] = [:]
    private var held: Set<Int64> = []
    private var deliver: (@Sendable (HotkeyId) -> Void)?
    private var tap: CFMachPort?
    private var runLoop: CFRunLoop?
    private var isStopping = false

    func setDeliver(_ deliver: (@Sendable (HotkeyId) -> Void)?) {
        lock.lock(); defer { lock.unlock() }
        self.deliver = deliver
    }

    func setTap(_ tap: CFMachPort?) {
        lock.lock(); defer { lock.unlock() }
        self.tap = tap
    }

    func currentTap() -> CFMachPort? {
        lock.lock(); defer { lock.unlock() }
        return tap
    }

    func insert(_ match: Match, _ id: HotkeyId) {
        lock.lock(); defer { lock.unlock() }
        bindings[match] = id
    }

    func remove(_ id: HotkeyId) {
        lock.lock(); defer { lock.unlock() }
        bindings = bindings.filter { $0.value != id }
    }

    func removeAll() {
        lock.lock(); defer { lock.unlock() }
        bindings.removeAll()
    }

    var isEmpty: Bool {
        lock.lock(); defer { lock.unlock() }
        return bindings.isEmpty
    }

    func id(for match: Match) -> HotkeyId? {
        lock.lock(); defer { lock.unlock() }
        return bindings[match]
    }

    func hold(_ keyCode: Int64) {
        lock.lock(); defer { lock.unlock() }
        held.insert(keyCode)
    }

    func releaseHeld(_ keyCode: Int64) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return held.remove(keyCode) != nil
    }

    func releaseAllHeld() {
        lock.lock(); defer { lock.unlock() }
        held.removeAll()
    }

    /// `false` once `stop()` has run: the thread must leave rather than enter a loop nothing will stop.
    func adoptRunLoop(_ runLoop: CFRunLoop) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard !isStopping else { return false }
        self.runLoop = runLoop
        return true
    }

    /// Safe in either order with `adoptRunLoop`, since both take the lock.
    func stopRunLoop() {
        lock.lock()
        isStopping = true
        let runLoop = self.runLoop
        self.runLoop = nil
        lock.unlock()
        if let runLoop { CFRunLoopStop(runLoop) }
    }

    func beginRun() {
        lock.lock(); defer { lock.unlock() }
        isStopping = false
    }

    /// Hops before entering `deliver`: that closure carries the main actor's isolation, and calling it
    /// from this thread traps at runtime.
    func fire(_ id: HotkeyId) {
        lock.lock()
        let deliver = self.deliver
        lock.unlock()
        guard let deliver else { return }
        DispatchQueue.main.async { deliver(id) }
    }
}

/// At file scope because a closure written inside a `@MainActor` type inherits its isolation, and the
/// executor check the compiler emits for it traps on the tap's own thread.
private func functionKeyTapCallback(
    _ proxy: CGEventTapProxy, _ type: CGEventType, _ event: CGEvent,
    _ context: UnsafeMutableRawPointer?
) -> Unmanaged<CGEvent>? {
    guard let context else { return Unmanaged.passUnretained(event) }
    let registry = Unmanaged<Registry>.fromOpaque(context).takeUnretainedValue()

    // The window server reports a disabled tap only here, and only re-enabling revives it. The releases
    // were dropped meanwhile, so `held` is cleared or it would swallow a later press's release.
    if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
        registry.releaseAllHeld()
        if let tap = registry.currentTap() { CGEvent.tapEnable(tap: tap, enable: true) }
        return Unmanaged.passUnretained(event)
    }
    guard type == .keyDown || type == .keyUp else { return Unmanaged.passUnretained(event) }

    let keyCode = event.getIntegerValueField(.keyboardEventKeycode)

    if type == .keyUp, registry.releaseHeld(keyCode) { return nil }

    let match = Match(keyCode: keyCode, flags: event.flags.intersection(matchedFlags).rawValue)
    guard let id = registry.id(for: match) else {
        return Unmanaged.passUnretained(event)   // not ours: untouched, always
    }

    // Auto-repeats are swallowed too, or they'd type into the app while the key is held. Only the first
    // press fires.
    if type == .keyDown {
        registry.hold(keyCode)
        if event.getIntegerValueField(.keyboardEventAutorepeat) == 0 { registry.fire(id) }
    }
    return nil
}

@MainActor
public final class FunctionKeyTap: HotkeyBinder {

    private let registry = Registry()
    private var thread: Thread?
    /// So a refusal draws one system prompt, not one per binding.
    private var isRefused = false

    public init() {}

    public func start(_ onPress: @escaping @MainActor (HotkeyId) -> Void) {
        registry.setDeliver { [weak self] id in
            MainActor.assumeIsolated {
                guard self != nil else { return }   // stopped between the press and the hop
                onPress(id)
            }
        }
    }

    public func bind(_ chord: KeyChord, to id: HotkeyId) -> Bool {
        guard chord.modifiers.contains(.function) else { return false }
        guard install() else { return false }
        registry.insert(Match(keyCode: Int64(chord.key.virtualKeyCode),
                              flags: chord.modifiers.tapFlags.rawValue), id)
        return true
    }

    public func unbind(_ id: HotkeyId) {
        registry.remove(id)
    }

    public func stop() {
        registry.removeAll()
        registry.releaseAllHeld()
        registry.setDeliver(nil)
        if let tap = registry.currentTap() {
            // Disabled before the run loop is ended, so that between the two the tap is already
            // passing keystrokes through untouched.
            CGEvent.tapEnable(tap: tap, enable: false)
        }
        registry.setTap(nil)
        registry.stopRunLoop()
        thread = nil
        isRefused = false
    }

    /// `false` is what a missing Accessibility grant looks like from here.
    private func install() -> Bool {
        if registry.currentTap() != nil { return true }
        if isRefused { return false }

        let mask: CGEventMask = (1 << CGEventType.keyDown.rawValue)
            | (1 << CGEventType.keyUp.rawValue)

        // The registry travels unretained as `userInfo`; this object owns it and outlives the tap.
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
            eventsOfInterest: mask,
            callback: functionKeyTapCallback,
            userInfo: Unmanaged.passUnretained(registry).toOpaque())
        else {
            isRefused = true
            return false
        }

        registry.setTap(tap)
        registry.beginRun()

        // The source is made on the thread that runs it, and the tap enabled only once it has a run
        // loop: events arriving before that would sit in the port unanswered.
        let thread = Thread { [registry] in
            guard let tap = registry.currentTap() else { return }
            let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
            CFRunLoopAddSource(CFRunLoopGetCurrent(), source, .commonModes)
            guard registry.adoptRunLoop(CFRunLoopGetCurrent()) else {
                CFRunLoopSourceInvalidate(source)
                return
            }
            CGEvent.tapEnable(tap: tap, enable: true)
            CFRunLoopRun()
            CFRunLoopSourceInvalidate(source)
        }
        thread.name = "com.emira.fn-tap"
        thread.qualityOfService = .userInteractive   // it is in the path of every keystroke
        thread.start()
        self.thread = thread
        return true
    }
}

extension KeyModifiers {
    var tapFlags: CGEventFlags {
        var flags: CGEventFlags = []
        if contains(.command)  { flags.insert(.maskCommand) }
        if contains(.option)   { flags.insert(.maskAlternate) }
        if contains(.control)  { flags.insert(.maskControl) }
        if contains(.shift)    { flags.insert(.maskShift) }
        if contains(.function) { flags.insert(.maskSecondaryFn) }
        return flags
    }
}
