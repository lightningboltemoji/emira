import Carbon.HIToolbox
import EmiraCore

// Carbon's UI is deprecated, but its hotkey registry has no replacement, and a hung emira can't stall
// the event stream through it the way it could through a tap.

/// `'emir'`. At file scope, since the C event handler below isn't on the main actor.
private let hotkeySignature: OSType = 0x656D_6972

@MainActor
public final class CarbonHotkeyBinder: HotkeyBinder {

    private var handler: EventHandlerRef?
    private var refs: [HotkeyId: EventHotKeyRef] = [:]
    private var onPress: (@MainActor (HotkeyId) -> Void)?

    public init() {}

    public func start(_ onPress: @escaping @MainActor (HotkeyId) -> Void) {
        self.onPress = onPress
        guard handler == nil else { return }

        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard),
                                 eventKind: UInt32(kEventHotKeyPressed))
        // The callback is a C function pointer, so `self` travels unretained as the user data; the
        // binder outlives the handler.
        InstallEventHandler(
            GetApplicationEventTarget(),
            { _, event, context in
                guard let event, let context else { return OSStatus(eventNotHandledErr) }
                var pressed = EventHotKeyID()
                let status = GetEventParameter(
                    event, EventParamName(kEventParamDirectObject),
                    EventParamType(typeEventHotKeyID), nil,
                    MemoryLayout<EventHotKeyID>.size, nil, &pressed)
                // `eventNotHandledErr` lets somebody else's hotkey carry on to whoever registered it.
                guard status == noErr, pressed.signature == hotkeySignature else {
                    return OSStatus(eventNotHandledErr)
                }
                // Carbon delivers on the main run loop, which *is* the main actor's executor.
                let binder = Unmanaged<CarbonHotkeyBinder>.fromOpaque(context).takeUnretainedValue()
                MainActor.assumeIsolated { binder.deliver(pressed.id) }
                return noErr
            },
            1, &spec, Unmanaged.passUnretained(self).toOpaque(), &handler)
    }

    public func bind(_ chord: KeyChord, to id: HotkeyId) -> Bool {
        guard let modifiers = chord.modifiers.carbonFlags else { return false }
        var ref: EventHotKeyRef?
        let status = RegisterEventHotKey(
            UInt32(chord.key.virtualKeyCode), modifiers,
            EventHotKeyID(signature: hotkeySignature, id: id),
            GetApplicationEventTarget(), 0, &ref)
        // The usual refusal is `eventHotKeyExistsErr` — another app holds the chord. Not an error.
        guard status == noErr, let ref else { return false }
        refs[id] = ref
        return true
    }

    public func unbind(_ id: HotkeyId) {
        guard let ref = refs.removeValue(forKey: id) else { return }
        UnregisterEventHotKey(ref)
    }

    public func stop() {
        for ref in refs.values { UnregisterEventHotKey(ref) }
        refs.removeAll()
        if let handler {
            RemoveEventHandler(handler)
            self.handler = nil
        }
        onPress = nil
    }

    private func deliver(_ id: HotkeyId) {
        onPress?(id)
    }
}

extension KeyModifiers {
    /// `nil` for a set with fn, which the registry can't express. Neither side distinguishes left from
    /// right.
    var carbonFlags: UInt32? {
        guard !contains(.function) else { return nil }
        var flags: UInt32 = 0
        if contains(.command) { flags |= UInt32(cmdKey) }
        if contains(.option)  { flags |= UInt32(optionKey) }
        if contains(.control) { flags |= UInt32(controlKey) }
        if contains(.shift)   { flags |= UInt32(shiftKey) }
        return flags
    }
}
