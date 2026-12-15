import Foundation

// A chord names a physical key position, not a character: on any layout, `alt-h` is the key where H
// sits on ANSI.

/// No left/right distinction: the hotkey registry makes none.
public struct KeyModifiers: OptionSet, Sendable, Hashable, Codable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }

    public static let control = KeyModifiers(rawValue: 1 << 0)
    public static let option  = KeyModifiers(rawValue: 1 << 1)
    public static let shift   = KeyModifiers(rawValue: 1 << 2)
    public static let command = KeyModifiers(rawValue: 1 << 3)

    public static let function = KeyModifiers(rawValue: 1 << 4)

    /// macOS's own order, 🌐⌃⌥⇧⌘, which a control laying out modifiers follows too.
    public static let canonical: [(modifier: KeyModifiers, word: String)] = [
        (.function, "fn"),
        (.control, "ctrl"), (.option, "alt"), (.shift, "shift"), (.command, "cmd"),
    ]

    /// Aliases live here and nowhere else: a key name has one spelling.
    private static let words: [(word: String, modifier: KeyModifiers)] = [
        ("ctrl", .control), ("control", .control),
        ("alt", .option), ("opt", .option), ("option", .option),
        ("shift", .shift),
        ("cmd", .command), ("command", .command),
        ("fn", .function), ("globe", .function),
    ]

    static func named(_ word: String) -> KeyModifiers? {
        words.first { $0.word == word }?.modifier
    }
}

/// `backspace` is the key a Mac labels delete, and `delete` is ⌦. Punctuation is named, never typed,
/// since `-` separates the words of a chord.
public enum Key: String, Sendable, Hashable, Codable, CaseIterable {
    case a, b, c, d, e, f, g, h, i, j, k, l, m
    case n, o, p, q, r, s, t, u, v, w, x, y, z

    case digit0 = "0", digit1 = "1", digit2 = "2", digit3 = "3", digit4 = "4"
    case digit5 = "5", digit6 = "6", digit7 = "7", digit8 = "8", digit9 = "9"

    case f1, f2, f3, f4, f5, f6, f7, f8, f9, f10
    case f11, f12, f13, f14, f15, f16, f17, f18, f19, f20

    case left, right, up, down

    case enter, tab, space, escape, backspace, delete
    case home, end, pageup, pagedown

    case minus, equal, leftbracket, rightbracket, backslash
    case semicolon, quote, comma, period, slash, backtick

    public var isFunctionClass: Bool {
        switch self {
        case .left, .right, .up, .down,
             .home, .end, .pageup, .pagedown, .delete,
             .f1, .f2, .f3, .f4, .f5, .f6, .f7, .f8, .f9, .f10,
             .f11, .f12, .f13, .f14, .f15, .f16, .f17, .f18, .f19, .f20:
            return true
        default:
            return false
        }
    }

    public var virtualKeyCode: UInt16 {
        switch self {
        case .a: return 0x00
        case .b: return 0x0B
        case .c: return 0x08
        case .d: return 0x02
        case .e: return 0x0E
        case .f: return 0x03
        case .g: return 0x05
        case .h: return 0x04
        case .i: return 0x22
        case .j: return 0x26
        case .k: return 0x28
        case .l: return 0x25
        case .m: return 0x2E
        case .n: return 0x2D
        case .o: return 0x1F
        case .p: return 0x23
        case .q: return 0x0C
        case .r: return 0x0F
        case .s: return 0x01
        case .t: return 0x11
        case .u: return 0x20
        case .v: return 0x09
        case .w: return 0x0D
        case .x: return 0x07
        case .y: return 0x10
        case .z: return 0x06

        case .digit0: return 0x1D
        case .digit1: return 0x12
        case .digit2: return 0x13
        case .digit3: return 0x14
        case .digit4: return 0x15
        case .digit5: return 0x17
        case .digit6: return 0x16
        case .digit7: return 0x1A
        case .digit8: return 0x1C
        case .digit9: return 0x19

        case .f1:  return 0x7A
        case .f2:  return 0x78
        case .f3:  return 0x63
        case .f4:  return 0x76
        case .f5:  return 0x60
        case .f6:  return 0x61
        case .f7:  return 0x62
        case .f8:  return 0x64
        case .f9:  return 0x65
        case .f10: return 0x6D
        case .f11: return 0x67
        case .f12: return 0x6F
        case .f13: return 0x69
        case .f14: return 0x6B
        case .f15: return 0x71
        case .f16: return 0x6A
        case .f17: return 0x40
        case .f18: return 0x4F
        case .f19: return 0x50
        case .f20: return 0x5A

        case .left:  return 0x7B
        case .right: return 0x7C
        case .up:    return 0x7E
        case .down:  return 0x7D

        case .enter:  return 0x24
        case .tab:    return 0x30
        case .space:  return 0x31
        case .escape: return 0x35
        // `kVK_Delete` is the key a Mac labels delete, which this type calls `backspace`.
        case .backspace: return 0x33
        case .delete:    return 0x75

        case .home:     return 0x73
        case .end:      return 0x77
        case .pageup:   return 0x74
        case .pagedown: return 0x79

        case .minus:        return 0x1B
        case .equal:        return 0x18
        case .leftbracket:  return 0x21
        case .rightbracket: return 0x1E
        case .backslash:    return 0x2A
        case .semicolon:    return 0x29
        case .quote:        return 0x27
        case .comma:        return 0x2B
        case .period:       return 0x2F
        case .slash:        return 0x2C
        case .backtick:     return 0x32
        }
    }

    /// Derived from `virtualKeyCode`, never written twice, so a chord can't register as one key and
    /// display as another.
    public init?(virtualKeyCode code: UInt16) {
        guard let key = Self.named[code] else { return nil }
        self = key
    }

    private static let named: [UInt16: Key] = Dictionary(
        allCases.map { ($0.virtualKeyCode, $0) }, uniquingKeysWith: { first, _ in first })

    /// For the diagnostic only: `parse` never accepts these.
    static func name(forCharacter character: String) -> String? {
        switch character {
        case "=":  return Key.equal.rawValue
        case "[":  return Key.leftbracket.rawValue
        case "]":  return Key.rightbracket.rawValue
        case "\\": return Key.backslash.rawValue
        case ";":  return Key.semicolon.rawValue
        case "'":  return Key.quote.rawValue
        case ",":  return Key.comma.rawValue
        case ".":  return Key.period.rawValue
        case "/":  return Key.slash.rawValue
        case "`":  return Key.backtick.rawValue
        default:   return nil
        }
    }
}

/// `ConfigSyntax` prefixes `description` with `path:line:`.
public enum KeyChordSyntaxError: Error, Equatable, CustomStringConvertible {
    case empty
    case emptyWord
    case unknownWord(String)
    case punctuationNeedsItsName(character: String, name: String)
    case noKey(String)
    case multipleKeys(String, String)
    case repeatedModifier(String)
    case functionCannotQualify(String)

    public var description: String {
        switch self {
        case .empty:
            return "no key combination"
        case .emptyWord:
            return "a '-' with nothing beside it — the minus key is spelled 'minus'"
        case .unknownWord(let word):
            return "unknown key or modifier '\(word)'"
        case .punctuationNeedsItsName(let character, let name):
            return "the '\(character)' key is spelled '\(name)'"
        case .noKey(let text):
            return "'\(text)' names only modifiers — it needs a key too"
        case .multipleKeys(let first, let second):
            return "two keys, '\(first)' and '\(second)' — a binding takes one"
        case .repeatedModifier(let word):
            return "'\(word)' twice"
        case .functionCannotQualify(let key):
            return "'fn' cannot qualify '\(key)': macOS reports the fn flag on that key whether or "
                + "not fn is held, so the binding would take the bare key"
        }
    }
}

public struct KeyChord: Sendable, Hashable, Equatable, Codable, CustomStringConvertible {
    public let modifiers: KeyModifiers
    public let key: Key

    public init(_ modifiers: KeyModifiers, _ key: Key) {
        self.modifiers = modifiers
        self.key = key
    }

    public var description: String {
        let words = KeyModifiers.canonical.filter { modifiers.contains($0.modifier) }.map(\.word)
        return (words + [key.rawValue]).joined(separator: "-")
    }

    public static func parse(_ text: String) throws -> KeyChord {
        guard !text.isEmpty else { throw KeyChordSyntaxError.empty }

        var modifiers: KeyModifiers = []
        var key: Key?
        var keyWord = ""

        for word in text.split(separator: "-", omittingEmptySubsequences: false).map(String.init) {
            guard !word.isEmpty else { throw KeyChordSyntaxError.emptyWord }
            if let modifier = KeyModifiers.named(word) {
                // `h-cmd` is accepted, odd but unambiguous; a repeat is a typo that would otherwise
                // pass.
                guard !modifiers.contains(modifier) else {
                    throw KeyChordSyntaxError.repeatedModifier(word)
                }
                modifiers.insert(modifier)
                continue
            }
            guard let named = Key(rawValue: word) else {
                if let name = Key.name(forCharacter: word) {
                    throw KeyChordSyntaxError.punctuationNeedsItsName(character: word, name: name)
                }
                throw KeyChordSyntaxError.unknownWord(word)
            }
            guard key == nil else { throw KeyChordSyntaxError.multipleKeys(keyWord, word) }
            key = named
            keyWord = word
        }

        guard let key else { throw KeyChordSyntaxError.noKey(text) }
        guard !(modifiers.contains(.function) && key.isFunctionClass) else {
            throw KeyChordSyntaxError.functionCannotQualify(key.rawValue)
        }
        return KeyChord(modifiers, key)
    }

    public init(from decoder: Decoder) throws {
        let text = try decoder.singleValueContainer().decode(String.self)
        do {
            self = try KeyChord.parse(text)
        } catch let error as KeyChordSyntaxError {
            throw DecodingError.dataCorrupted(
                .init(codingPath: decoder.codingPath, debugDescription: error.description))
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(description)
    }
}

/// In an array, not keyed by chord: file order is registration order.
public struct KeyBinding: Sendable, Equatable, Codable {
    public let chord: KeyChord
    public let command: Command

    public init(_ chord: KeyChord, _ command: Command) {
        self.chord = chord
        self.command = command
    }

    /// As the file spells it, for a surface that reads the vocabulary but not `Command`.
    public var spelling: String { command.words.joined(separator: " ") }
}
