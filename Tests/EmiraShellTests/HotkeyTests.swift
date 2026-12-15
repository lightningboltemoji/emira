import Carbon.HIToolbox
import Foundation
import Testing
import EmiraCore
@testable import EmiraShell

@Suite @MainActor struct HotkeyTests {

    final class FakeBinder: HotkeyBinder {
        var refuses: Set<KeyChord> = []
        private(set) var live: [HotkeyId: KeyChord] = [:]
        var liveChords: [KeyChord] { Array(live.values) }
        /// Refused binds included, so a test can press an id the registry never gave back.
        private(set) var offered: [KeyChord: HotkeyId] = [:]
        private(set) var calls: [String] = []
        private(set) var isStarted = false
        private var onPress: (@MainActor (HotkeyId) -> Void)?

        func start(_ onPress: @escaping @MainActor (HotkeyId) -> Void) {
            isStarted = true
            self.onPress = onPress
            calls.append("start")
        }

        func bind(_ chord: KeyChord, to id: HotkeyId) -> Bool {
            calls.append("bind \(chord) #\(id)")
            offered[chord] = id
            guard !refuses.contains(chord) else { return false }
            live[id] = chord
            return true
        }

        func unbind(_ id: HotkeyId) {
            calls.append("unbind #\(id)")
            live.removeValue(forKey: id)
        }

        func stop() {
            calls.append("stop")
            isStarted = false
            live.removeAll()
            onPress = nil
        }

        func press(_ chord: KeyChord) {
            guard let id = live.first(where: { $0.value == chord })?.key else { return }
            onPress?(id)
        }

        func press(id: HotkeyId) { onPress?(id) }
    }

    static func manager(_ binder: FakeBinder) -> (HotkeyManager, Recorder) {
        let recorder = Recorder()
        let manager = HotkeyManager(binder: binder, sink: EventSink { event in recorder.record(event) })
        return (manager, recorder)
    }

    final class Recorder: @unchecked Sendable {
        private(set) var events: [Event] = []
        func record(_ event: Event) { events.append(event) }
        var commands: [Command] {
            events.compactMap { if case .command(let c) = $0 { return c } else { return nil } }
        }
    }

    static let focusLeft = KeyBinding(KeyChord([.option], .h), .focus(.left))
    static let focusRight = KeyBinding(KeyChord([.option], .l), .focus(.right))
    static let cycleWidth = KeyBinding(KeyChord([.option], .r), .cycleWidth)

    // A press is a command

    @Test func aPressBecomesTheCommandItIsBoundTo() {
        let binder = FakeBinder()
        let (manager, recorder) = Self.manager(binder)
        manager.apply([Self.focusLeft, Self.cycleWidth])

        binder.press(Self.focusLeft.chord)
        binder.press(Self.cycleWidth.chord)
        #expect(recorder.commands == [.focus(.left), .cycleWidth])
    }

    @Test func anUnboundChordProducesNothing() {
        let binder = FakeBinder()
        let (manager, recorder) = Self.manager(binder)
        manager.apply([Self.focusLeft])

        binder.press(Self.focusRight.chord)
        #expect(recorder.events.isEmpty)
    }

    @Test func applyingBindingsTakesThemAll() {
        let binder = FakeBinder()
        let (manager, _) = Self.manager(binder)
        let outcome = manager.apply([Self.focusLeft, Self.focusRight])

        #expect(binder.isStarted)
        #expect(outcome.bound == [Self.focusLeft.chord, Self.focusRight.chord])
        #expect(outcome.rejected.isEmpty)
        #expect(outcome.summary == "2 bound")
        #expect(Set(binder.live.values) == [Self.focusLeft.chord, Self.focusRight.chord])
    }

    @Test func aRefusedChordCostsOnlyItself() {
        let binder = FakeBinder()
        binder.refuses = [Self.focusRight.chord]
        let (manager, _) = Self.manager(binder)
        let outcome = manager.apply([Self.focusLeft, Self.focusRight, Self.cycleWidth])

        #expect(outcome.bound == [Self.focusLeft.chord, Self.cycleWidth.chord])
        #expect(outcome.rejected == [Self.focusRight.chord])
        #expect(outcome.summary
            == "2 bound, 1 refused (taken by another app, or the AX grant revoked): alt-l")
        binder.press(Self.cycleWidth.chord)
    }

    @Test func aRefusedChordLeavesNoCommandBehind() {
        let binder = FakeBinder()
        binder.refuses = [Self.focusLeft.chord]
        let (manager, recorder) = Self.manager(binder)
        manager.apply([Self.focusLeft])

        binder.press(Self.focusLeft.chord)
        #expect(recorder.events.isEmpty)
        guard let offered = binder.offered[Self.focusLeft.chord] else {
            Issue.record("the manager never offered an id for the refused chord")
            return
        }
        binder.press(id: offered)
        #expect(recorder.events.isEmpty)
    }

    /// Every config change reaches `apply`, and re-taking a chord leaves a moment when its keystroke
    /// reaches another app.
    @Test func anUnchangedBindingListIsANoOp() {
        let binder = FakeBinder()
        let (manager, _) = Self.manager(binder)
        manager.apply([Self.focusLeft, Self.focusRight])
        let before = binder.calls

        let outcome = manager.apply([Self.focusLeft, Self.focusRight])
        #expect(outcome.isUnchanged)
        #expect(outcome.summary == "unchanged")
        #expect(binder.calls == before)
    }

    @Test func aChangedBindingListIsReapplied() {
        let binder = FakeBinder()
        let (manager, recorder) = Self.manager(binder)
        manager.apply([Self.focusLeft])
        let outcome = manager.apply([Self.focusRight])

        #expect(!outcome.isUnchanged)
        #expect(outcome.bound == [Self.focusRight.chord])
        #expect(Set(binder.live.values) == [Self.focusRight.chord])
        binder.press(Self.focusLeft.chord)
        #expect(recorder.events.isEmpty)
    }

    @Test func rebindingReleasesBeforeItRetakes() {
        let binder = FakeBinder()
        let (manager, _) = Self.manager(binder)
        manager.apply([Self.focusLeft])
        manager.apply([Self.focusLeft, Self.focusRight])

        let unbind = binder.calls.firstIndex(of: "unbind #1")
        let rebind = binder.calls.firstIndex(of: "bind alt-h #2")
        #expect(unbind != nil && rebind != nil)
        #expect(unbind! < rebind!)
    }

    /// Or a removed binding would fire under its old id if the registry ever handed one back.
    @Test func aRemovedBindingLeavesNothingBehind() {
        let binder = FakeBinder()
        let (manager, recorder) = Self.manager(binder)
        manager.apply([Self.focusLeft, Self.focusRight])
        manager.apply([Self.focusLeft])

        #expect(binder.live.count == 1)
        binder.press(Self.focusLeft.chord)
        #expect(recorder.commands == [.focus(.left)])
    }

    @Test func anEmptyBindingListBindsNothingAndSaysSo() {
        let binder = FakeBinder()
        let (manager, _) = Self.manager(binder)
        let outcome = manager.apply([])

        #expect(outcome.bound.isEmpty)
        #expect(outcome.summary == "none bound")
        #expect(binder.live.isEmpty)
    }

    /// The key was down as the file was saved.
    @Test func aPressThatRacedAnUnbindIsDropped() {
        let binder = FakeBinder()
        let (manager, recorder) = Self.manager(binder)
        manager.apply([Self.focusLeft])
        manager.apply([Self.focusRight])

        binder.press(id: 1)
        #expect(recorder.events.isEmpty)
        #expect(!binder.calls.contains("bind alt-l #1"))
    }

    @Test func stoppingReleasesEverything() {
        let binder = FakeBinder()
        let (manager, _) = Self.manager(binder)
        manager.apply([Self.focusLeft])
        manager.stop()

        #expect(!binder.isStarted)
        #expect(binder.live.isEmpty)
    }

    // The Carbon half's one testable claim

    /// Asked through the reverse table too, so a collision fails here rather than trapping when that
    /// map is first built.
    @Test func theKeycodeTableIsInjective() {
        var codes: [UInt16: Key] = [:]
        for key in Key.allCases {
            let code = key.virtualKeyCode
            #expect(codes[code] == nil, "\(key.rawValue) and \(codes[code]?.rawValue ?? "") share \(code)")
            codes[code] = key
            #expect(Key(virtualKeyCode: code) == key,
                    "\(key.rawValue) does not come back from \(code) — the reverse table lost it")
        }
        #expect(codes.count == Key.allCases.count)
    }

    /// The recorder relies on this to refuse a press it can't name.
    @Test func anUnnamedKeycodeIsNil() {
        for code: UInt16 in [UInt16(kVK_Shift), UInt16(kVK_Command), UInt16(kVK_Option),
                             UInt16(kVK_Control), UInt16(kVK_CapsLock), UInt16(kVK_Function),
                             UInt16(kVK_ANSI_Keypad0), UInt16(kVK_VolumeUp)] {
            #expect(Key(virtualKeyCode: code) == nil, "\(code) named a key it should not")
        }
    }

    @Test func everyKeycodeIsApplesOwn() {
        let expected: [Key: Int] = [
            .a: kVK_ANSI_A, .b: kVK_ANSI_B, .c: kVK_ANSI_C, .d: kVK_ANSI_D, .e: kVK_ANSI_E,
            .f: kVK_ANSI_F, .g: kVK_ANSI_G, .h: kVK_ANSI_H, .i: kVK_ANSI_I, .j: kVK_ANSI_J,
            .k: kVK_ANSI_K, .l: kVK_ANSI_L, .m: kVK_ANSI_M, .n: kVK_ANSI_N, .o: kVK_ANSI_O,
            .p: kVK_ANSI_P, .q: kVK_ANSI_Q, .r: kVK_ANSI_R, .s: kVK_ANSI_S, .t: kVK_ANSI_T,
            .u: kVK_ANSI_U, .v: kVK_ANSI_V, .w: kVK_ANSI_W, .x: kVK_ANSI_X, .y: kVK_ANSI_Y,
            .z: kVK_ANSI_Z,

            .digit0: kVK_ANSI_0, .digit1: kVK_ANSI_1, .digit2: kVK_ANSI_2, .digit3: kVK_ANSI_3,
            .digit4: kVK_ANSI_4, .digit5: kVK_ANSI_5, .digit6: kVK_ANSI_6, .digit7: kVK_ANSI_7,
            .digit8: kVK_ANSI_8, .digit9: kVK_ANSI_9,

            .f1: kVK_F1, .f2: kVK_F2, .f3: kVK_F3, .f4: kVK_F4, .f5: kVK_F5, .f6: kVK_F6,
            .f7: kVK_F7, .f8: kVK_F8, .f9: kVK_F9, .f10: kVK_F10, .f11: kVK_F11, .f12: kVK_F12,
            .f13: kVK_F13, .f14: kVK_F14, .f15: kVK_F15, .f16: kVK_F16, .f17: kVK_F17,
            .f18: kVK_F18, .f19: kVK_F19, .f20: kVK_F20,

            .left: kVK_LeftArrow, .right: kVK_RightArrow, .up: kVK_UpArrow, .down: kVK_DownArrow,

            .enter: kVK_Return, .tab: kVK_Tab, .space: kVK_Space, .escape: kVK_Escape,
            // Named the other way round from Apple's constants, on purpose: the key labelled "delete"
            // on a Mac keyboard is `backspace` here, and ⌦ is `delete`.
            .backspace: kVK_Delete, .delete: kVK_ForwardDelete,

            .home: kVK_Home, .end: kVK_End, .pageup: kVK_PageUp, .pagedown: kVK_PageDown,

            .minus: kVK_ANSI_Minus, .equal: kVK_ANSI_Equal, .leftbracket: kVK_ANSI_LeftBracket,
            .rightbracket: kVK_ANSI_RightBracket, .backslash: kVK_ANSI_Backslash,
            .semicolon: kVK_ANSI_Semicolon, .quote: kVK_ANSI_Quote, .comma: kVK_ANSI_Comma,
            .period: kVK_ANSI_Period, .slash: kVK_ANSI_Slash, .backtick: kVK_ANSI_Grave,
        ]
        #expect(Set(expected.keys) == Set(Key.allCases))
        for key in Key.allCases {
            #expect(Int(key.virtualKeyCode) == expected[key],
                    "\(key.rawValue) is \(key.virtualKeyCode), Apple says \(expected[key] ?? -1)")
        }
    }

    @Test func theModifierFlagsAreCarbonsOwn() {
        #expect(KeyModifiers([]).carbonFlags == 0)
        #expect(KeyModifiers([.command]).carbonFlags == 0x0100)
        #expect(KeyModifiers([.shift]).carbonFlags == 0x0200)
        #expect(KeyModifiers([.option]).carbonFlags == 0x0800)
        #expect(KeyModifiers([.control]).carbonFlags == 0x1000)
        #expect(KeyModifiers([.command, .option]).carbonFlags == 0x0900)
    }

    /// An invented fn bit registers, then answers to the bare key: `fn-h` would take plain `h` from
    /// every app on the machine.
    @Test func carbonCannotExpressFunction() {
        #expect(KeyModifiers([.function]).carbonFlags == nil)
        #expect(KeyModifiers([.function, .command]).carbonFlags == nil)
        #expect(KeyModifiers([.command]).carbonFlags != nil)
    }

    @Test func theTapFlagsAreCoreGraphicsOwn() {
        #expect(KeyModifiers([.function]).tapFlags == .maskSecondaryFn)
        #expect(KeyModifiers([.command]).tapFlags == .maskCommand)
        #expect(KeyModifiers([.function, .shift]).tapFlags == [.maskSecondaryFn, .maskShift])
        #expect(KeyModifiers([]).tapFlags == [])
    }

    // MARK: - Routing

    @Test func fnChordsGoToTheTapAndNothingElseDoes() {
        let carbon = FakeBinder()
        let tap = FakeBinder()
        let split = SplitHotkeyBinder(carbon: carbon, function: tap)
        split.start { _ in }

        #expect(split.bind(KeyChord([.function], .h), to: 1))
        #expect(split.bind(KeyChord([.option], .h), to: 2))
        #expect(split.bind(KeyChord([.function, .shift], .j), to: 3))
        #expect(split.bind(KeyChord([], .f13), to: 4))

        #expect(Set(tap.liveChords) == [KeyChord([.function], .h), KeyChord([.function, .shift], .j)])
        #expect(Set(carbon.liveChords) == [KeyChord([.option], .h), KeyChord([], .f13)])
        // Both are started, because an id names a binding rather than a registry.
        #expect(carbon.isStarted && tap.isStarted)
    }

    /// Asking the wrong registry is silent, and leaves the chord held with nobody answering.
    @Test func unbindReachesTheRegistryThatTookTheChord() {
        let carbon = FakeBinder()
        let tap = FakeBinder()
        let split = SplitHotkeyBinder(carbon: carbon, function: tap)
        split.start { _ in }
        _ = split.bind(KeyChord([.function], .h), to: 7)
        _ = split.bind(KeyChord([.option], .h), to: 8)

        split.unbind(7)
        #expect(tap.liveChords.isEmpty)
        #expect(carbon.liveChords == [KeyChord([.option], .h)])

        split.unbind(8)
        #expect(carbon.liveChords.isEmpty)
    }

    /// Recorded as bound, a config reload would unbind an id its registry never took.
    @Test func aRefusedChordIsNotRecorded() {
        let carbon = FakeBinder()
        let tap = FakeBinder()
        tap.refuses = [KeyChord([.function], .h)]
        let split = SplitHotkeyBinder(carbon: carbon, function: tap)
        split.start { _ in }

        #expect(!split.bind(KeyChord([.function], .h), to: 1))
        split.unbind(1)
        #expect(tap.calls.filter { $0.hasPrefix("unbind") }.isEmpty)
    }

    @Test func stoppingStopsBoth() {
        let carbon = FakeBinder()
        let tap = FakeBinder()
        let split = SplitHotkeyBinder(carbon: carbon, function: tap)
        split.start { _ in }
        split.stop()
        #expect(!carbon.isStarted && !tap.isStarted)
    }

    @Test func aPressThroughTheTapFiresItsCommand() {
        let carbon = FakeBinder()
        let tap = FakeBinder()
        var fired: [Command] = []
        let manager = HotkeyManager(binder: SplitHotkeyBinder(carbon: carbon, function: tap),
                                    sink: EventSink { if case .command(let c) = $0 { fired.append(c) } })
        manager.apply([KeyBinding(KeyChord([.function], .h), .focus(.left)),
                       KeyBinding(KeyChord([.option], .h), .focus(.right))])

        tap.press(KeyChord([.function], .h))
        #expect(fired == [.focus(.left)])
        carbon.press(KeyChord([.option], .h))
        #expect(fired == [.focus(.left), .focus(.right)])
    }

    // Suspend and resume — the settings window handing the keyboard back

    /// A chord fires whatever is focused, so it would rearrange a desktop the settings window hides.
    @Test func suspendReleasesEveryChordAndResumeTakesThemBack() {
        let binder = FakeBinder()
        let (manager, recorder) = Self.manager(binder)
        manager.apply([Self.focusLeft, Self.focusRight])
        #expect(binder.liveChords.count == 2)

        manager.suspend()
        #expect(binder.liveChords.isEmpty)
        binder.press(Self.focusLeft.chord)
        #expect(recorder.commands.isEmpty)

        manager.resume()
        #expect(Set(binder.liveChords) == [Self.focusLeft.chord, Self.focusRight.chord])
        binder.press(Self.focusLeft.chord)
        #expect(recorder.commands == [.focus(.left)])
    }

    @Test func suspendingTwiceIsTheSameAsOnce() {
        let binder = FakeBinder()
        let (manager, _) = Self.manager(binder)
        manager.apply([Self.focusLeft])
        manager.suspend()
        manager.suspend()
        manager.resume()

        // The second suspend must not overwrite what the first put aside with the empty set it sees.
        #expect(binder.liveChords == [Self.focusLeft.chord])
    }

    @Test func resumingWithoutSuspendingChangesNothing() {
        let binder = FakeBinder()
        let (manager, _) = Self.manager(binder)
        manager.apply([Self.focusLeft])
        let before = binder.calls.count

        manager.resume()

        #expect(binder.calls.count == before)
        #expect(binder.liveChords == [Self.focusLeft.chord])
    }

    /// A config saved from the settings window reloads while the window is still up.
    @Test func aReloadWhileSuspendedChangesWhatResumeTakes() {
        let binder = FakeBinder()
        let (manager, _) = Self.manager(binder)
        manager.apply([Self.focusLeft])
        manager.suspend()

        manager.apply([Self.focusRight, Self.cycleWidth])
        #expect(binder.liveChords.isEmpty, "a reload must not re-take chords behind the scrim")

        manager.resume()
        #expect(Set(binder.liveChords) == [Self.focusRight.chord, Self.cycleWidth.chord])
    }

    @Test func stoppingWhileSuspendedLeavesNothingToResume() {
        let binder = FakeBinder()
        let (manager, _) = Self.manager(binder)
        manager.apply([Self.focusLeft])
        manager.suspend()
        manager.stop()

        manager.resume()
        #expect(binder.liveChords.isEmpty)
    }
}
