import EmiraCore
import EmiraMotion

// Presentation metadata (a section, an order, advanced or not) belongs on the entry. Anything a frame
// needs (colours, widths, view types) stays out, and nothing here imports a framework.

public struct Setting: Sendable {

    public let key: String
    public let label: String
    /// One sentence, since `explain`, the settings window and the generated document all print it.
    public let help: String
    public let kind: Kind
    public let section: Section
    /// A dial rather than a preference: behind a disclosure, not on the main surface.
    public let isAdvanced: Bool
    /// Whether the setting means anything under the rest of `config`, as a pinch's depth does only while
    /// its style pinches. Shown or hidden, never removed: the file may hold it either way.
    private let shownWhen: @Sendable (Config) -> Bool

    /// Closures, since one array holds settings of every type. `read` takes the key a complaint names.
    private let read: @Sendable (TOMLValue, String, inout Config) throws -> Void
    private let render: @Sendable (Config) -> TOMLValue

    func apply(_ value: TOMLValue, _ config: inout Config) throws { try read(value, key, &config) }

    /// For a `[[display]]` block, which spells `layout.column-gap` as `column-gap`.
    func apply(_ value: TOMLValue, spelled name: String, _ config: inout Config) throws {
        try read(value, name, &config)
    }

    public func value(in config: Config) -> TOMLValue { render(config) }

    public func isShown(in config: Config) -> Bool { shownWhen(config) }

    public var defaultValue: TOMLValue { render(Config()) }

    public func isDefault(in config: Config) -> Bool { isDefault(render(config)) }

    public func isDefault(_ value: TOMLValue) -> Bool {
        value.spelled == defaultValue.spelled
    }

    init<Value>(_ key: String, _ field: WritableKeyPath<Config, Value> & Sendable, _ codec: Codec<Value>,
                label: String, help: String, section: Section, advanced: Bool = false,
                shownWhen: @escaping @Sendable (Config) -> Bool = { _ in true }) {
        self.init(key, codec, label: label, help: help, section: section, advanced: advanced,
                  shownWhen: shownWhen,
                  get: { $0[keyPath: field] },
                  set: { $0[keyPath: field] = $1 })
    }

    /// For a key that is one coordinate of a field, as a spring's stiffness is.
    init<Value>(_ key: String, _ codec: Codec<Value>, label: String, help: String, section: Section,
                advanced: Bool = false,
                shownWhen: @escaping @Sendable (Config) -> Bool = { _ in true },
                get: @escaping @Sendable (Config) -> Value,
                set: @escaping @Sendable (inout Config, Value) -> Void) {
        self.key = key
        self.label = label
        self.help = help
        self.kind = codec.kind
        self.section = section
        self.isAdvanced = advanced
        self.shownWhen = shownWhen
        self.read = { value, key, config in set(&config, try codec.read(value, key)) }
        self.render = { codec.write(get($0)) }
    }
}

extension Setting {

    public enum Kind: Equatable, Sendable {
        case toggle
        case number(Bound, unit: Unit)
        case choice([String])
        case sizeList

        public var legend: String? {
            switch self {
            case .toggle:
                return nil
            case .number(let bound, let unit):
                return [unit.clause, bound.requirement].compactMap { $0 }
                    .joined(separator: ", ").asSentence
            case .choice(let words):
                return ("one of " + words.map { "\"\($0)\"" }.joined(separator: ", ")).asSentence
            case .sizeList:
                return ("a list of sizes — 1 or less is a fraction of the extent it is resolved "
                      + "against, anything larger is a point count").asSentence
            }
        }
    }

    /// Two cases, not one range: a gap of zero is a gap, but a spring of zero isn't a spring.
    public enum Bound: Equatable, Sendable {
        case atLeast(Double)
        case greaterThan(Double)

        func admits(_ number: Double) -> Bool {
            switch self {
            case .atLeast(let minimum):     return number >= minimum
            case .greaterThan(let exclusive): return number > exclusive
            }
        }

        public var requirement: String {
            switch self {
            case .atLeast(let minimum):
                return "must be at least \(TOMLValue.spell(minimum))"
            case .greaterThan(let exclusive):
                return "must be greater than \(TOMLValue.spell(exclusive))"
            }
        }
    }

    public enum Unit: Equatable, Sendable {
        case points
        case seconds
        case bare
        /// The size grammar `width-presets` uses, for a single length along one axis.
        case size

        var clause: String? {
            switch self {
            case .points:  return "in points"
            case .seconds: return "in seconds"
            case .bare:    return nil
            case .size:    return "1 or less is a fraction of that side's axis, anything larger is points"
            }
        }
    }

    /// `keys` and `windowRules` hold no settings, only bespoke surfaces, so a window's sections are one
    /// list. No springs section: one whose every entry is advanced would open on a bare disclosure.
    /// `pointer` holds `[trackpad]` too. Not `mouse`, which beside `[trackpad]` reads as not for trackpad
    /// users.
    public enum Section: String, CaseIterable, Sendable {
        case layout, focus, pointer, animation, guide, drawers, keys, windowRules

        public var title: String {
            switch self {
            case .layout:      return "Layout"
            case .focus:       return "Focus"
            case .pointer:     return "Pointer"
            case .animation:   return "Animation"
            case .guide:       return "Guide"
            case .drawers:     return "Drawers"
            case .keys:        return "Keys"
            case .windowRules: return "Window rules"
            }
        }
    }

    public var table: String {
        let segments = key.split(separator: ".")
        return segments.dropLast().joined(separator: ".")
    }

    var name: String { String(key.split(separator: ".").last ?? "") }
}

public struct Bespoke: Sendable {

    public let key: String
    public let label: String
    public let help: String
    public let section: Setting.Section
    /// The key it's written directly after, or `nil` to follow every setting in its table. One field, so
    /// the document and the settings window can't place it differently.
    public let after: String?
    public let reason: String

    /// Hand-written, and parsed by the test that pins the document, so a spelling that stopped being
    /// legal fails the suite.
    let documentation: String
    /// Sets the surface to something other than its default, for the test that every field of `Config`
    /// is reachable from the file.
    let sample: String

    var table: String? {
        let segments = key.split(separator: ".")
        return segments.count > 1 ? segments.dropLast().joined(separator: ".") : nil
    }
}

struct Codec<Value: Sendable>: Sendable {
    let kind: Setting.Kind
    /// The `String` is the key a complaint names.
    let read: @Sendable (TOMLValue, String) throws -> Value
    let write: @Sendable (Value) -> TOMLValue
}

extension Codec where Value == Bool {
    static var toggle: Codec {
        Codec(kind: .toggle, read: { try TOMLTable.bool($0, key: $1) }, write: { .bool($0) })
    }
}

extension Codec where Value == Double {
    static func number(atLeast minimum: Double, unit: Setting.Unit) -> Codec {
        number(.atLeast(minimum), unit)
    }

    static func number(greaterThan exclusive: Double, unit: Setting.Unit) -> Codec {
        number(.greaterThan(exclusive), unit)
    }

    private static func number(_ bound: Setting.Bound, _ unit: Setting.Unit) -> Codec {
        Codec(kind: .number(bound, unit: unit),
              read: { value, key in
                  let number = try TOMLTable.number(value, key: key)
                  guard bound.admits(number) else {
                      throw ConfigSyntaxError.badValue(line: value.line, key: key,
                                                       message: bound.requirement)
                  }
                  return number
              },
              write: { .number($0) })
    }
}

extension Codec where Value == Int {
    static func count(atLeast minimum: Int) -> Codec {
        let bound = Setting.Bound.atLeast(Double(minimum))
        return Codec(kind: .number(bound, unit: .bare),
                     read: { value, key in
                         let number = try TOMLTable.number(value, key: key)
                         guard bound.admits(number) else {
                             throw ConfigSyntaxError.badValue(line: value.line, key: key,
                                                              message: bound.requirement)
                         }
                         return Int(number.rounded())
                     },
                     write: { .number(Double($0)) })
    }
}

extension Codec where Value: RawRepresentable & CaseIterable, Value.RawValue == String {
    static var word: Codec {
        Codec(kind: .choice(Value.allCases.map(\.rawValue)),
              read: { try TOMLTable.word($0, key: $1) },
              write: { .string($0.rawValue) })
    }
}

extension Codec where Value == PresetCycle {
    static var sizeList: Codec {
        Codec(kind: .sizeList,
              read: { try TOMLTable.presetCycle($0, key: $1) },
              write: { cycle in .array(cycle.presets.map { .number($0.written) }) })
    }
}

extension Codec where Value == PresetSize {
    /// One length in the size grammar; zero is a size here, as a margin of nothing is.
    static var size: Codec {
        let bound = Setting.Bound.atLeast(0)
        return Codec(kind: .number(bound, unit: .size),
                     read: { value, key in
                         let number = try TOMLTable.number(value, key: key)
                         guard bound.admits(number) else {
                             throw ConfigSyntaxError.badValue(line: value.line, key: key,
                                                              message: bound.requirement)
                         }
                         return TOMLTable.presetSize(number)
                     },
                     write: { .number($0.written) })
    }
}

extension PresetSize {
    /// A `.fixed` under one point is the one size that can't survive the round trip, since anything
    /// ≤ 1 reads back as a proportion. No file produces one.
    fileprivate var written: Double {
        switch self {
        case .proportion(let fraction): return fraction
        case .fixed(let points):        return points
        }
    }
}

// A value from a word

extension Setting {

    /// A value as an argument writes it (`8`, `true`, `0.5 1`), checked by this setting's own codec. A
    /// word that isn't this kind is passed on as a string, since "must be a number, not a string" is
    /// already the right complaint.
    public func value(from text: String) throws -> TOMLValue {
        let value = kind.value(from: text)
        var scratch = Config()
        try apply(value, &scratch)
        return value
    }
}

extension Setting.Kind {

    func value(from text: String) -> TOMLValue {
        let text = Self.unquoted(text)
        switch self {
        case .toggle:
            return text == "true" || text == "false" ? .bool(text == "true") : .string(text)
        case .number:
            return Self.scalar(text)
        case .choice:
            return .string(text)
        case .sizeList:
            // `[0.5, 1]` is how the file writes a list and `0.5 1` is how a shell hands one over, so
            // the brackets are optional and either separator will do.
            var body = Substring(text)
            if body.first == "[", body.last == "]" { body = body.dropFirst().dropLast() }
            let elements = body.split(whereSeparator: { $0 == "," || $0.isWhitespace })
            return .array(elements.map { Self.scalar(String($0)) })
        }
    }

    private static func scalar(_ text: String) -> TOMLValue {
        Double(text).map(TOMLValue.number) ?? .string(text)
    }

    /// A shell eats the quotes the file wants, so a word arrives both ways.
    private static func unquoted(_ text: String) -> String {
        guard let first = text.first, let last = text.last, text.count >= 2, first == last,
              first == "\"" || first == "'"
        else { return text }
        return String(text.dropFirst().dropLast())
    }
}

/// `settings` runs in the order the document writes them and a window shows them.
public enum ConfigSchema {

    public static let settings: [Setting] =
        layout + focus + pointer + animation + guide + drawers

    /// `nil` for the bespoke surfaces too, which are edited as blocks rather than one value at a time.
    public static func setting(for key: String) -> Setting? {
        settings.first { $0.key == key }
    }

    static let tables: Set<String> = Set(settings.map(\.table))

    /// In the order the document writes them.
    public static let bespoke: [Bespoke] = [
        Bespoke(key: "layout.outer-gap",
                label: "Outer gaps",
                help: "Points held clear at the top, left, bottom and right of the working area.",
                section: .layout,
                after: "layout.window-gap",
                reason: "One value with five spellings: `outer-gap` sets all four edges and each "
                      + "`outer-gap-<side>` replaces one, so no single entry can carry it and no "
                      + "single default can describe it.",
                documentation: outerGapBlock,
                sample: "outer-gap = 7"),

        Bespoke(key: "keys",
                label: "Keys",
                help: "Chords bound to commands, spelled exactly as the CLI spells them.",
                section: .keys,
                after: nil,
                reason: "An open table: its key names are chords the file's author invents, so there "
                      + "is no fixed set of keys to enumerate.",
                documentation: keysBlock,
                sample: """
                [keys]
                alt-h = "focus left"
                """),

        Bespoke(key: "window-rules",
                label: "Window rules",
                help: "What happens to a window the first time emira meets it.",
                section: .windowRules,
                after: nil,
                reason: "Repeating, ordered and cross-validated: file order is precedence, and a rule "
                      + "is refused unless it both matches something and does something.",
                documentation: windowRulesBlock,
                sample: """
                [[window-rules]]
                app-id = "com.example.app"
                float = true
                """),

        Bespoke(key: "display",
                label: "Displays",
                help: "Gaps for one display that differ from the rest.",
                section: .layout,
                after: nil,
                reason: "Repeating and ordered, like the window rules, and each block a partial "
                      + "`[layout]` rather than a value: it matches a display by name and overrides "
                      + "only the keys it writes.",
                documentation: displayBlock,
                sample: """
                [[display]]
                name = "Built-in Retina Display"
                column-gap = 4
                """),

        Bespoke(key: "drawer",
                label: "Drawers by name",
                help: "Padding and backdrop for one drawer that differ from the rest.",
                section: .drawers,
                after: nil,
                reason: "Repeating, like the display blocks, and each a partial `[drawers]` rather "
                      + "than a value: it names a drawer and overrides only the keys it writes.",
                documentation: drawerBlock,
                sample: """
                [[drawer]]
                name = "music"
                padding-left = 0.55
                """),
    ]

    // Each surface's prose for the generated document, kept with its entry as a `Setting`'s sentence is.

    private static let outerGapBlock = """
    # Points of margin held clear at the edges of the working area. Not a strut: a strut is forbidden
    # ground, an outer gap is empty at rest and crossed in motion.
    # In points, must be at least 0.
    outer-gap = 0

    # …and outer-gap-left, outer-gap-bottom, outer-gap-right — each replacing one side of it. A side on
    # its own means that side, so outer-gap-left alone leaves the other three where they were.
    # In points, must be at least 0.
    outer-gap-top = 0
    """

    private static let keysBlock = """
    # The one open table: its names are chords you invent, and its values are commands spelled exactly
    # as the CLI spells them. Nothing is bound by default — registering a hotkey takes that chord from
    # every other app on the machine, which is also why `exec` is in the vocabulary: emira has to be
    # able to give one back. Punctuation in a chord is named rather than typed.
    #
    # `fn` (spell it `fn` or `globe`) works on letters, digits, punctuation and space. It does not work
    # on the arrows, the F-keys or home/end/page-up/page-down: macOS marks those with the fn flag even
    # when fn is not held, so `fn-left` would take the bare left arrow, and it is refused by name.
    [keys]

    alt-h = "focus left"
    alt-shift-h = "move-window left"
    cmd-alt-period = "center-column"
    alt-space = "exec ghostty"
    # A setting changed in memory rather than here, until it is reset or emira restarts; `toggle` lifts
    # it again on the next press. Any key `emira config set` takes, spelled the way it takes it.
    alt-o = "config override toggle focus.unfocused-opacity 1"
    fn-h = "focus left"
    """

    private static let windowRulesBlock = """
    # A list, so the header repeats, and the only place order in the file means anything: every matching
    # rule applies, top to bottom, later ones overriding earlier ones field by field. A rule has to both
    # match something and do something. Regular expressions are compiled when the file is read, so a
    # broken one is a line number rather than a rule that quietly never fires.
    [[window-rules]]

    # …or app-id-regex / title / title-regex, all of which must match. An app with no bundle is matched
    # by its executable's path.
    app-id = "com.tinyspeck.slackmacgap"
    # Where a matching window starts…
    workspace = "3"
    # …and how wide it starts, on width-presets' scale.
    width = 0.5

    # Write a regex in a 'literal string': a "…" string would need every backslash doubled, and \\d is
    # not an escape this grammar admits at all.
    [[window-rules]]

    title-regex = 'Inspector'
    # Off the strip entirely, overriding whatever emira made of the window's role.
    float = true

    # A rule can also match on the shape of an arriving window rather than on anything it is called.
    # Here: a window both small relative to the focused one and opened by the same app.
    [[window-rules]]

    # Both dimensions must be smaller than this fraction of the focused window — if the focused window
    # is 2000x1000, an arriving window needs a width under 400 and a height under 200 to match.
    smaller-than-focused = 0.2
    # …and opened by the app that already had focus, so background apps don't count.
    from-focused-app = true
    float = true

    # Or put a window in a drawer: off every workspace, until a key opens it over the strip. Only an empty
    # drawer takes it, so a second window of the app arrives as it would without this line; drawer and
    # float may both be set, and float then decides what that second window is.
    [[window-rules]]

    app-id = "com.spotify.client"
    drawer = "music"

    # Or on what macOS says a window is: standard, dialog, sheet, panel, popover or other. Floating a kind
    # the taxonomy already floats is choosing it, and a float you chose is drawn back over your work when
    # something buries it — a background app's dialog included.
    [[window-rules]]

    role = "dialog"
    float = true
    """

    private static let drawerBlock = """
    # A drawer shaped differently from the rest. A drawer is a name and at most one window, held off
    # every workspace until it's opened over the strip; any name works, and a window rule or
    # `move-into-drawer` fills it. One block per drawer that disagrees with [drawers], setting only what
    # it disagrees about, spelled as [drawers] spells it. Where two blocks name the same drawer, the
    # later one wins key by key.
    [[drawer]]

    name = "music"
    # A panel down the right-hand side, 45% of the working area wide.
    padding-left = 0.55
    padding-top = 0.05
    padding-bottom = 0.05
    padding-right = 0.02
    """

    private static let displayBlock = """
    # A display laid out differently from the rest. One block per display, each setting only what it
    # disagrees with [layout] about — column-gap, window-gap and outer-gap, spelled as [layout] spells
    # them. Where two blocks name the same display, the later one wins key by key.
    [[display]]

    # What macOS calls the display, exactly as `emira watch` prints it…
    name = "Built-in Retina Display"
    column-gap = 8
    window-gap = 8
    outer-gap = 8

    [[display]]

    # …or a regular expression over that name, in a 'literal string' as a window rule's is.
    name-regex = '^DELL '
    outer-gap-top = 0
    """

    private static let layout: [Setting] = [
        Setting("layout.default", \.defaultLayout, .word,
                label: "Default layout",
                help: "The layout a workspace starts in.",
                section: .layout),

        Setting("layout.column-gap", \.columnGap, .number(atLeast: 0, unit: .points),
                label: "Column gap", help: "Points between adjacent columns on the strip.",
                section: .layout),

        Setting("layout.window-gap", \.windowGap, .number(atLeast: 0, unit: .points),
                label: "Window gap", help: "Points between windows stacked in one column.",
                section: .layout),

        Setting("layout.center-focused-column", \.centerFocusedColumn, .toggle,
                label: "Center the focused column",
                help: "Center a focused column rather than scrolling the least that reveals it.",
                section: .layout),

        Setting("layout.fullscreen-when-alone", \.fullscreenWhenAlone, .toggle,
                label: "Fullscreen when alone",
                help: "Give a workspace's only window the whole strip, until a second one opens.",
                section: .layout),

        Setting("layout.resize-detent", \.resizeDetent, .toggle,
                label: "Resize detent",
                help: "Stop a grow or shrink where it meets the working area boundary; again to pass it.",
                section: .layout),

        Setting("layout.interactive-resize", \.interactiveResize, .toggle,
                label: "Interactive resize",
                help: "Keep the size a window is left at when resized by its own handle.",
                section: .layout),

        Setting("layout.width-presets", \.widthPresets, .sizeList,
                label: "Column widths", help: "The widths cycle-width steps through.",
                section: .layout),

        Setting("layout.height-presets", \.heightPresets, .sizeList,
                label: "Window heights",
                help: "The heights cycle-height steps through.",
                section: .layout),
    ]

    private static let focus: [Setting] = [
        Setting("focus.system-events", \.systemFocusEvents, .word,
                label: "System focus events",
                help: "Which focus changes emira did not cause it honours.", section: .focus),

        // In `[focus]` rather than `[pointer]`: it's another source of focus changes.
        Setting("focus.follows-pointer", \.focusFollowsPointer, .toggle,
                label: "Focus follows the pointer",
                help: "Focus a window when the pointer crosses into it.",
                section: .focus),

        // In `[focus]`: it's one of the ways emira shows where focus is.
        Setting("focus.unfocused-opacity", \.unfocusedOpacity, .number(atLeast: 0, unit: .bare),
                label: "Unfocused opacity",
                help: "How opaque an unfocused window looks; 1 is off, and below it the desktop shows "
                    + "through.",
                section: .focus),

        Setting("focus.unfocused-blur", \.unfocusedBlur, .number(atLeast: 0, unit: .points),
                label: "Unfocused blur",
                help: "How blurred the desktop behind an unfocused window is; 0 is off, opacity 1 "
                    + "shows none of it.",
                section: .focus),
    ]

    private static let drawers: [Setting] = [
        Setting("drawers.padding-top", \.drawers.padding.top, .size,
                label: "Top padding",
                help: "How far an open drawer stands from the top of the working area.",
                section: .drawers),

        Setting("drawers.padding-left", \.drawers.padding.left, .size,
                label: "Left padding",
                help: "How far an open drawer stands from the left of the working area.",
                section: .drawers),

        Setting("drawers.padding-bottom", \.drawers.padding.bottom, .size,
                label: "Bottom padding",
                help: "How far an open drawer stands from the bottom of the working area.",
                section: .drawers),

        Setting("drawers.padding-right", \.drawers.padding.right, .size,
                label: "Right padding",
                help: "How far an open drawer stands from the right of the working area.",
                section: .drawers),

        Setting("drawers.backdrop-opacity", \.drawers.backdropOpacity, .number(atLeast: 0, unit: .bare),
                label: "Backdrop opacity",
                help: "How opaque the windows under an open drawer look; 1 adds nothing to their "
                    + "unfocused veil, and below it the stronger of the two applies.",
                section: .drawers),
    ]

    private static let pointer: [Setting] = [
        Setting("pointer.hide", \.hidesPointer, .toggle,
                label: "Hide the pointer",
                help: "Hide the pointer on events such as focus change.",
                section: .pointer),

        Setting("pointer.follows-focus", \.pointerFollowsFocus, .word,
                label: "Pointer follows focus",
                help: "Send the pointer after focus; except-hover skips a hover, lazy skips already "
                    + "inside.",
                section: .pointer),

        Setting("trackpad.scroll", \.trackpadScroll, .word,
                label: "Scroll",
                help: "Scroll the strip with a three-finger swipe; magnet settles on a column edge.",
                section: .pointer),

        Setting("trackpad.scroll-direction", \.trackpadScrollDirection, .word,
                label: "Scroll direction",
                help: "Which way a swipe carries the strip; natural moves the columns with your fingers.",
                section: .pointer),
    ] + spring("trackpad.glide", \.glideSpring, drives: "a trackpad scroll after the lift", section: .pointer)

    /// `[animation]`'s own keys first and together, since the document opens a header per run of a
    /// table. Labels below it are short because the group a row sits under names its motion.
    private static let animation: [Setting] = [
        Setting("animation.snap-all", \.snapAll, .toggle,
                label: "Snap everything",
                help: "Land every motion at once whatever its style says, keeping the cover up.",
                section: .animation),

        Setting("animation.cover", \.coverMode, .word,
                label: "Cover",
                help: "off animates nothing; exact waits for new screenshots; immediate reuses old ones; "
                    + "immediate-fresh retakes them in the background.",
                section: .animation),

        Setting("animation.hold-timeout", \.holdTimeout, .number(greaterThan: 0, unit: .seconds),
                label: "Hold timeout",
                help: "Maximum seconds a cover can stay up waiting for windows to adjust.",
                section: .animation, advanced: true),

        Setting("animation.fill", \.fill, .word,
                label: "Fill",
                help: "How a window's still is painted into a rect it no longer fits.",
                section: .animation),

        Setting("animation.motion-blur", \.motionBlur.shutter, .number(atLeast: 0, unit: .bare),
                label: "Motion blur",
                help: "The share of each frame's motion that is smeared — 0.5 is a 180° film shutter, 0 is off.",
                section: .animation),

        Setting("animation.motion-blur-attack", \.motionBlur.attack, .number(atLeast: 0, unit: .seconds),
                label: "Motion blur attack",
                help: "Seconds the blur takes to build as a window speeds up; it clears at once as it settles.",
                section: .animation, advanced: true),
    ]
        + spring("animation.spring", \.spring, drives: "every motion", section: .animation)
        + [
            Setting("animation.window.style", \.windowStyle, .word,
                    label: "Style",
                    help: "How the strip moves as it scrolls, rearranges and resizes; slide-pinch also "
                        + "pulls it back while it scrolls.",
                    section: .animation),

            pinchDepth(of: "window", \.windowPinch, when: { $0.windowStyle == .slidePinch },
                       help: "Under slide-pinch, points each side edge travels in on a scroll of a "
                           + "screen's width, less on a shorter one; a rearrange that doesn't scroll "
                           + "stays flat."),
            pinchDampingRatio(of: "window", \.windowPinch, when: { $0.windowStyle == .slidePinch }),

            Setting("animation.workspace.style", \.workspaceStyle, .word,
                    label: "Style",
                    help: "How a workspace switch moves: slide stacks workspaces a screen apart; pinch "
                        + "dissolves between them.",
                    section: .animation),

            pinchDepth(of: "workspace", \.workspacePinch, when: { $0.workspaceStyle == .pinch },
                       help: "Under pinch, points each side edge travels in at the bottom of a switch; "
                           + "0 dissolves in place."),
            pinchDampingRatio(of: "workspace", \.workspacePinch, when: { $0.workspaceStyle == .pinch }),

            Setting("animation.workspace.pinch.duration", \.workspacePinch.duration,
                    .number(greaterThan: 0, unit: .seconds),
                    label: "Duration",
                    help: "Seconds a switch's pinch is stretched to; hold-timeout bounds it, so raise both "
                        + "together.",
                    section: .animation, shownWhen: { $0.workspaceStyle == .pinch }),

            Setting("animation.workspace.pinch.overlap", \.workspacePinch.overlap,
                    .number(atLeast: 0, unit: .bare),
                    label: "Overlap",
                    help: "0 fades the old workspace out before the new one in; 1 fades it after, under the "
                        + "new one.",
                    section: .animation, shownWhen: { $0.workspaceStyle == .pinch }),

            Setting("animation.drawer.style", \.drawerStyle, .word,
                    label: "Style",
                    help: "How a window moves across a drawer's edge: opening, closing, and going into or "
                        + "out of one.",
                    section: .animation),
        ]

    /// Labels are short because the group a row sits under names its guide.
    private static let guide: [Setting] = [
        Setting("guide.preview.enabled", \.guide.preview.enabled, .toggle,
                label: "Enabled", help: "Show a minimap of the strip when the desktop changes.",
                section: .guide),

        Setting("guide.preview.content", \.guide.preview.content, .word,
                label: "Content", help: "What each tile draws: window stills, or app icons.",
                section: .guide),

        guide(.position, of: "preview", \.guide.preview),
        guide(.width, of: "preview", \.guide.preview),

        Setting("guide.preview.span", \.guide.preview.span, .number(greaterThan: 0, unit: .bare),
                label: "Span",
                help: "The most screens of strip it shows at once; a shorter strip shrinks it.",
                section: .guide),

        guide(.gap, of: "preview", \.guide.preview),
        guide(.duration, of: "preview", \.guide.preview),

        Setting("guide.names.enabled", \.guide.names.enabled, .toggle,
                label: "Enabled", help: "Name the strip's columns when the desktop changes.",
                section: .guide),

        guide(.position, of: "names", \.guide.names),
        guide(.width, of: "names", \.guide.names),
        guide(.gap, of: "names", \.guide.names),
        guide(.duration, of: "names", \.guide.names),

        Setting("guide.names.font-size", \.guide.names.fontSize,
                .number(greaterThan: 0, unit: .points),
                label: "Font size",
                help: "The type size the names are set at, which is the guide's only length.",
                section: .guide),

        Setting("guide.names.lowercase", \.guide.names.lowercase, .toggle,
                label: "Lowercase", help: "Lowercase each app's name.", section: .guide),

        Setting("guide.names.max-columns", \.guide.names.maxColumns, .count(atLeast: 0),
                label: "Max columns",
                help: "The most columns named at once, the ends beyond them elided; 0 is the whole strip.",
                section: .guide),
    ]

    /// The keys every guide answers with the same sentence. Not `enabled`, whose sentence names its
    /// guide.
    private enum GuideKey: String {
        case position, width, gap, duration
    }

    /// By key rather than by table, since the two guides share only `GuideTable`.
    private static func guide<Table: GuideTable>(
        _ key: GuideKey, of name: String,
        _ table: WritableKeyPath<Config, Table> & Sendable
    ) -> Setting {
        let dotted = "guide.\(name).\(key.rawValue)"
        switch key {
        case .position:
            return Setting(dotted, .word, label: "Position",
                           help: "Which corner or edge of the working area the guide sits at.",
                           section: .guide,
                           get: { $0[keyPath: table].position },
                           set: { $0[keyPath: table].position = $1 })
        case .width:
            return Setting(dotted, .number(greaterThan: 0, unit: .bare), label: "Width",
                           help: "The most of the working width the guide may take, as a fraction.",
                           section: .guide,
                           get: { $0[keyPath: table].width },
                           set: { $0[keyPath: table].width = $1 })
        case .gap:
            return Setting(dotted, .number(atLeast: 0, unit: .points), label: "Gap",
                           help: "Points held clear between the guide and the working area's edge.",
                           section: .guide,
                           get: { $0[keyPath: table].gap },
                           set: { $0[keyPath: table].gap = $1 })
        case .duration:
            return Setting(dotted, .number(atLeast: 0, unit: .seconds), label: "Duration",
                           help: "Seconds the guide stays up after the last thing that moved.",
                           section: .guide,
                           get: { $0[keyPath: table].duration },
                           set: { $0[keyPath: table].duration = $1 })
        }
    }

    /// Both pinch tables have a depth, but not one meaning: a window pinch's scales with its travel.
    private static func pinchDepth<Table: PinchTable>(
        of motion: String, _ table: WritableKeyPath<Config, Table> & Sendable,
        when shown: @escaping @Sendable (Config) -> Bool, help: String
    ) -> Setting {
        Setting("animation.\(motion).pinch.depth", .number(atLeast: 0, unit: .points), label: "Depth",
                help: help, section: .animation, shownWhen: shown,
                get: { $0[keyPath: table].depth },
                set: { $0[keyPath: table].depth = $1 })
    }

    /// The key both pinch tables answer with one sentence.
    private static func pinchDampingRatio<Table: PinchTable>(
        of motion: String, _ table: WritableKeyPath<Config, Table> & Sendable,
        when shown: @escaping @Sendable (Config) -> Bool
    ) -> Setting {
        Setting("animation.\(motion).pinch.damping-ratio", .number(atLeast: 0, unit: .bare),
                label: "Damping ratio",
                help: "ζ for the pop back to full size — 1 settles without overshoot, less overshoots.",
                section: .animation, shownWhen: shown,
                get: { $0[keyPath: table].dampingRatio },
                set: { $0[keyPath: table].dampingRatio = $1 })
    }

    /// Advanced: a spring is a dial. Each key holds the other coordinate when it's written, so a file
    /// that stiffens a spring and says nothing of damping keeps its `ζ`, not its `c`.
    private static func spring(_ table: String, _ field: WritableKeyPath<Config, SpringParams> & Sendable,
                               drives: String, section: Setting.Section) -> [Setting] {
        [
            Setting("\(table).stiffness", .number(greaterThan: 0, unit: .bare),
                    label: "Stiffness",
                    help: "Spring constant k for \(drives) — larger is stiffer, and faster.",
                    section: section, advanced: true,
                    get: { $0[keyPath: field].stiffness },
                    set: { config, stiffness in
                        let spring = config[keyPath: field]
                        config[keyPath: field] = SpringParams(stiffness: stiffness,
                                                              dampingRatio: spring.dampingRatio)
                    }),

            Setting("\(table).damping-ratio", .number(atLeast: 0, unit: .bare),
                    label: "Damping ratio",
                    help: "ζ for \(drives) — 1 settles without overshoot, less overshoots.",
                    section: section, advanced: true,
                    get: { $0[keyPath: field].dampingRatio },
                    set: { config, ratio in
                        let spring = config[keyPath: field]
                        config[keyPath: field] = SpringParams(stiffness: spring.stiffness,
                                                              dampingRatio: ratio)
                    }),
        ]
    }
}

extension String {
    /// A clause as a sentence: capitalized, and ended. The schema's legends are written as fragments so
    /// they compose, and read as sentences wherever one is shown.
    fileprivate var asSentence: String { prefix(1).uppercased() + dropFirst() + "." }
}
