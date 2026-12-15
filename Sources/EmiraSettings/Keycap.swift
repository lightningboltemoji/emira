import AppKit
import EmiraCore

// How a key is drawn, as opposed to `KeyChord.description`, the file's spelling and the only one read
// back.

@MainActor
enum Keycap {

    enum Group: String, CaseIterable {
        case letters = "Letters"
        case digits = "Digits"
        case function = "Function"
        case arrows = "Arrows"
        case editing = "Editing"
        case punctuation = "Punctuation"
    }

    /// Exhaustive with no `default`, so a new key is a compile error here rather than missing from the
    /// list.
    static func group(of key: Key) -> Group {
        switch key {
        case .a, .b, .c, .d, .e, .f, .g, .h, .i, .j, .k, .l, .m,
             .n, .o, .p, .q, .r, .s, .t, .u, .v, .w, .x, .y, .z:
            return .letters
        case .digit0, .digit1, .digit2, .digit3, .digit4,
             .digit5, .digit6, .digit7, .digit8, .digit9:
            return .digits
        case .f1, .f2, .f3, .f4, .f5, .f6, .f7, .f8, .f9, .f10,
             .f11, .f12, .f13, .f14, .f15, .f16, .f17, .f18, .f19, .f20:
            return .function
        case .left, .right, .up, .down:
            return .arrows
        case .enter, .tab, .space, .escape, .backspace, .delete, .home, .end, .pageup, .pagedown:
            return .editing
        case .minus, .equal, .leftbracket, .rightbracket, .backslash,
             .semicolon, .quote, .comma, .period, .slash, .backtick:
            return .punctuation
        }
    }

    static let groups: [(group: Group, keys: [Key])] = Group.allCases.map { name in
        (name, Key.allCases.filter { Keycap.group(of: $0) == name })
    }

    /// What the key wears. A glyph gets its name beside it, since nobody tells ⌦ from ⌫ at a glance.
    static func label(for key: Key) -> String {
        switch key {
        case .enter:     return "⏎  Return"
        case .tab:       return "⇥  Tab"
        case .space:     return "␣  Space"
        case .escape:    return "⎋  Escape"
        case .backspace: return "⌫  Delete"
        case .delete:    return "⌦  Forward delete"
        case .home:      return "↖  Home"
        case .end:       return "↘  End"
        case .pageup:    return "⇞  Page up"
        case .pagedown:  return "⇟  Page down"
        case .left:      return "←  Left"
        case .right:     return "→  Right"
        case .up:        return "↑  Up"
        case .down:      return "↓  Down"

        case .minus:        return "-"
        case .equal:        return "="
        case .leftbracket:  return "["
        case .rightbracket: return "]"
        case .backslash:    return "\\"
        case .semicolon:    return ";"
        case .quote:        return "'"
        case .comma:        return ","
        case .period:       return "."
        case .slash:        return "/"
        case .backtick:     return "`"

        default:
            return key.rawValue.uppercased()
        }
    }

    static func glyph(for key: Key) -> String {
        String(label(for: key).prefix(while: { !$0.isWhitespace }))
    }

    /// fn is spelled, not drawn: its 🌐 is a colour emoji that ignores the tint the other four take, and
    /// an SF Symbol would need `contentTintColor`, which reaches an image but never a title.
    static func glyph(for modifier: KeyModifiers) -> String {
        switch modifier {
        case .function: return "fn"
        case .control:  return "⌃"
        case .option:   return "⌥"
        case .shift:    return "⇧"
        case .command:  return "⌘"
        default:        return "?"
        }
    }
}
