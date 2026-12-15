import AppKit
import Testing
import EmiraCore
@testable import EmiraSettings

// What a suite can't reach: whether the monitor is installed at the right moments, and whether a
// recorded chord fires after a save. Both want the daemon running.

@MainActor
@Suite struct RecorderTests {

    static func read(_ key: Key, _ flags: NSEvent.ModifierFlags) -> ChordRecorder.Reading {
        ChordRecorder.read(keyCode: key.virtualKeyCode, flags: flags)
    }

    static func chord(_ key: Key, _ flags: NSEvent.ModifierFlags) throws -> KeyChord {
        guard case .chord(let chord) = read(key, flags) else {
            throw ReadingIsNotAChord(reading: read(key, flags))
        }
        return chord
    }

    struct ReadingIsNotAChord: Error { let reading: ChordRecorder.Reading }

    // The ordinary press

    @Test func aModifiedLetterIsTheChordItLooksLike() throws {
        #expect(try Self.chord(.h, [.option]) == KeyChord([.option], .h))
        #expect(try Self.chord(.h, [.command, .option]) == KeyChord([.command, .option], .h))
        // Spelled the canonical way whichever order the flags arrived in.
        #expect(try Self.chord(.h, [.option, .command]).description == "alt-cmd-h")
    }

    @Test func anUnmodifiedKeyIsStillAChord() throws {
        #expect(try Self.chord(.f13, []) == KeyChord([], .f13))
    }

    @Test func flagsABindingCannotSayAreDropped() throws {
        #expect(try Self.chord(.h, [.option, .capsLock, .numericPad]) == KeyChord([.option], .h))
    }

    // The fn strip

    /// macOS sets the fn flag on the arrows, the F-keys and home/end/page-up/page-down whether or not
    /// fn is held, and `KeyChord.parse` refuses `fn` on them, so a recorder that kept it would hand the
    /// file a chord it will not read back.
    @Test func theFunctionFlagIsStrippedFromEveryFunctionClassKey() throws {
        for key in Key.allCases where key.isFunctionClass {
            let chord = try Self.chord(key, [.function])
            #expect(chord == KeyChord([], key), "\(key.rawValue) kept its fn flag")
            #expect(try KeyChord.parse(chord.description) == chord)
        }
    }

    @Test func strippingFnKeepsTheModifiersHeldWithIt() throws {
        #expect(try Self.chord(.left, [.function, .option, .shift])
                == KeyChord([.option, .shift], .left))
    }

    /// `fn-h` is a legal binding, and the reason `SplitHotkeyBinder` exists.
    @Test func fnSurvivesOnAKeyThatIsNotFunctionClass() throws {
        #expect(try Self.chord(.h, [.function]) == KeyChord([.function], .h))
        #expect(try Self.chord(.space, [.function]) == KeyChord([.function], .space))
    }

    // The two refusals

    /// The user pressed something, and a recorder that sat there would look broken.
    @Test func aKeyWithNoNameIsRefusedRatherThanIgnored() {
        // The keypad, a media key, and the fn key itself — none of which `Key` enumerates.
        for code: UInt16 in [0x52, 0x48, 0x3F, 0x39] {
            let reading = ChordRecorder.read(keyCode: code, flags: [])
            #expect(reading == .unnameable(keyCode: code), "\(code) read as \(reading)")
            #expect(reading.refusal != nil)
        }
    }

    @Test func everyNamedKeycodeReadsBackAsItsKey() throws {
        for key in Key.allCases {
            #expect(try Self.chord(key, [.option]) == KeyChord([.option], key))
        }
    }

    // The tell for a chord that will never fire

    /// `⌘Space`, `⌃↑`, `⌘⇥` and `⌘⇧4` never reach a local monitor — the window server takes them first.
    /// What *does* reach it is their shape: modifiers down, modifiers up, no key in between.
    @Test func modifiersHeldAndReleasedWithNoKeyAreTheSystemsOwn() {
        let recorder = ChordRecorder()
        #expect(recorder.flagsChanged([.command]) == nil)
        let reading = recorder.flagsChanged([])

        #expect(reading == .systemHeld([.command]))
        // The same two events are also what a hand that let go without pressing anything looks like,
        // so the sentence offers a possibility rather than asserting a fact.
        #expect(reading?.refusal == "Nothing arrived — macOS may already own that combination.")
    }

    /// Deciding what to bind means resting a hand on the keyboard, and every combination the window
    /// server keeps carries `⌘` or `⌃`.
    @Test func aLoneOptionOrShiftIsAHesitationRatherThanATell() {
        let recorder = ChordRecorder()
        #expect(recorder.flagsChanged([.option]) == nil)
        #expect(recorder.flagsChanged([]) == nil, "an option tap was read as a chord macOS ate")

        #expect(recorder.flagsChanged([.shift]) == nil)
        #expect(recorder.flagsChanged([]) == nil, "a shift tap was read as a chord macOS ate")

        // The reserved pair still tells, held with anything else or alone.
        #expect(recorder.flagsChanged([.option, .command]) == nil)
        #expect(recorder.flagsChanged([]) == .systemHeld([.option, .command]))
    }

    @Test func aKeyBetweenTheModifiersIsAnOrdinaryChord() {
        let recorder = ChordRecorder()
        #expect(recorder.flagsChanged([.option]) == nil)
        #expect(recorder.keyDown(keyCode: Key.h.virtualKeyCode, flags: [.option])
                == .chord(KeyChord([.option], .h)))
        #expect(recorder.flagsChanged([]) == nil)
    }

    @Test func theTellNamesEveryModifierThatWasHeld() {
        let recorder = ChordRecorder()
        #expect(recorder.flagsChanged([.command]) == nil)
        #expect(recorder.flagsChanged([.command, .shift]) == nil)
        #expect(recorder.flagsChanged([.command]) == nil)
        #expect(recorder.flagsChanged([]) == .systemHeld([.command, .shift]))
    }

    @Test func theTellFiresOncePerCombination() {
        let recorder = ChordRecorder()
        _ = recorder.flagsChanged([.command])
        #expect(recorder.flagsChanged([]) == .systemHeld([.command]))
        #expect(recorder.flagsChanged([]) == nil)
    }

    // The monitor's lifetime

    @Test func startAndStopAreIdempotent() {
        let recorder = ChordRecorder()
        #expect(!recorder.isListening)
        recorder.start { _ in }
        recorder.start { _ in }
        #expect(recorder.isListening)
        recorder.stop()
        recorder.stop()
        #expect(!recorder.isListening)
    }
}
