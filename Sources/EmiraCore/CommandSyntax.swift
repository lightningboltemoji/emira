import Foundation

/// The config loader prefixes `description` with a file and line.
public enum CommandSyntaxError: Error, Equatable, CustomStringConvertible {
    case noVerb
    case unknownVerb(String)
    /// `expected` is the grammar fragment.
    case missingArgument(verb: String, expected: String)
    case badArgument(verb: String, value: String, expected: String)
    case tooManyArguments(verb: String, extra: [String])
    case debugCommand(String)

    public var description: String {
        switch self {
        case .noVerb:
            return "no command given"
        case .unknownVerb(let word):
            return "unknown command '\(word)'"
        case .missingArgument(let verb, let expected):
            return "'\(verb)' needs an argument: \(expected)"
        case .badArgument(let verb, let value, let expected):
            return "'\(verb)': bad argument '\(value)' — expected \(expected)"
        case .tooManyArguments(let verb, let extra):
            let plural = extra.count == 1 ? "" : "s"
            return "'\(verb)': unexpected argument\(plural) '\(extra.joined(separator: " "))'"
        case .debugCommand(let word):
            return "'\(word)' is a debug command — it runs from the CLI, and cannot be bound"
        }
    }
}

/// Not nested in `Command`: the settings window offers the spellings and never names the reducer's
/// input.
public enum Vocabulary {

    public static func verb(named word: String) -> Verb? {
        verbs.first { $0.name == word }
    }

    public static var usage: String { usage(of: verbs) }

    public static func usage(of verbs: [Verb]) -> String {
        let width = verbs.map(\.signature.count).max() ?? 0
        return verbs.map { verb in
            let padding = String(repeating: " ", count: width - verb.signature.count + 2)
            return "  \(verb.signature)\(padding)\(verb.summary)"
        }.joined(separator: "\n")
    }
}

/// `build` isn't public: the vocabulary is offered outside this module, but only `parse` turns words
/// into the reducer's input.
public struct Verb: Sendable {
    public let name: String
    public let summary: String
    public let argument: Argument

    /// Takes its own verb, so a diagnostic names the spelling and the grammar without restating them.
    let build: @Sendable (Verb, [String]) throws -> Command

    init(_ name: String, argument: Argument = .none, summary: String,
         build: @escaping @Sendable (Verb, [String]) throws -> Command) {
        self.name = name
        self.argument = argument
        self.summary = summary
        self.build = build
    }

    public var signature: String {
        let grammar = argument.signature
        return grammar.isEmpty ? name : "\(name) \(grammar)"
    }

    var takesRawTail: Bool {
        if case .line = argument { return true }
        return false
    }

    /// One case per shape of control, never per verb.
    public enum Argument: Sendable, Equatable {
        case none

        /// `default` is what an omitted word means; `nil` means the verb requires one.
        case words([String], default: String?)

        /// A popup of the relative motions plus a rung that reveals a field for `name`. `grammar` is
        /// spelled rather than derived: listing the accepted set flat, aliases and 36 addresses, would
        /// widen every usage line.
        case address(words: [String], name: Name, grammar: String)

        case magnitude(units: [String])

        /// `placeholder` is an example the field shows, and parses.
        case line(grammar: String, placeholder: String, hint: String)

        /// One word the user invents, as a `[keys]` chord is: no list to offer.
        case name(grammar: String, placeholder: String, hint: String)

        public enum Name: Sendable, Equatable {
            case alphabet([String])
            case number(atLeast: Int)
        }

        public var signature: String {
            switch self {
            case .none:
                return ""
            case .words(let words, let fallback):
                let listed = words.joined(separator: "|")
                return fallback == nil ? "<\(listed)>" : "[\(listed)]"
            case .address(_, _, let grammar):
                return "<\(grammar)>"
            case .magnitude(let units):
                return "<" + units.map { "N\($0)" }.joined(separator: "|") + ">"
            case .line(let grammar, _, _), .name(let grammar, _, _):
                return grammar
            }
        }
    }
}

extension Command {

    /// The canonical spelling, which `parse` reads back. Exhaustive, so a new case can't compile
    /// without one.
    public var words: [String] {
        switch self {
        case .focus(let direction):           return ["focus", direction.rawValue]
        case .moveWindow(let direction):      return ["move-window", direction.rawValue]
        case .moveToWorkspace(let ref):       return ["move-to-workspace", ref.word]
        case .moveToWorkspaceAndFocus(let r): return ["move-to-workspace-and-focus", r.word]
        case .cycleWidth:                     return ["cycle-width"]
        case .grow(let delta):                return ["grow", delta.word]
        case .shrink(let delta):              return ["shrink", delta.word]
        case .cycleHeight:                    return ["cycle-height"]
        case .consumeOrExpel(let direction):  return ["consume-or-expel", direction.rawValue]
        case .setLayout(let kind):            return ["layout", kind.rawValue]
        case .fullscreen(let toggle):         return ["fullscreen", toggle.rawValue]
        case .float(let toggle):              return ["float", toggle.rawValue]
        case .pin(let intent):                return ["pin", intent.rawValue]
        case .focusPinned:                    return ["focus-pinned"]
        case .focusWorkspace(let ref):        return ["focus-workspace", ref.word]
        case .focusMonitor(let ref):          return ["focus-monitor", ref.word]
        case .moveToMonitor(let ref):         return ["move-to-monitor", ref.word]
        case .moveToMonitorAndFocus(let r):   return ["move-to-monitor-and-focus", r.word]
        case .moveWorkspaceToMonitor(let r):  return ["move-workspace-to-monitor", r.word]
        case .moveWorkspaceToMonitorAndFocus(let r):
            return ["move-workspace-to-monitor-and-focus", r.word]
        case .closeWindow:                    return ["close-window"]
        case .centerColumn:                   return ["center-column"]
        case .toggleDrawer(let name):         return ["toggle-drawer", name]
        case .openDrawer(let name):           return ["open-drawer", name]
        case .closeDrawer:                    return ["close-drawer"]
        case .moveIntoDrawer(let name):       return ["move-into-drawer", name]
        case .moveOutOfDrawer:                return ["move-out-of-drawer"]
        case .toggleInDrawer(let name):       return ["toggle-in-drawer", name]
        case .exec(let line):                 return ["exec", line]
        case .override(let intent):           return ["config", OverrideIntent.word] + intent.words
        case .debug(let command):             return [DebugCommand.name] + command.words
        case .watch(.desktop):                return ["watch"]
        case .watch(let stream):              return ["watch", stream.rawValue]
        }
    }

    public static func parse(_ words: [String]) throws -> Command {
        guard let word = words.first, !word.isEmpty else { throw CommandSyntaxError.noVerb }
        guard !DebugCommand.opens(word) else { throw CommandSyntaxError.debugCommand(word) }
        guard let verb = Vocabulary.verb(named: word) else {
            throw CommandSyntaxError.unknownVerb(word)
        }
        return try verb.build(verb, Array(words.dropFirst()))
    }

    /// No quoting: no argument holds a space but a raw tail's, which is never split.
    public static func parse(line: String) throws -> Command {
        let text = line.drop(while: \.isWhitespace)
        let head = text.prefix(while: { !$0.isWhitespace })
        if let verb = Vocabulary.verb(named: String(head)), verb.takesRawTail {
            let tail = text.dropFirst(head.count).trimmed
            return try verb.build(verb, tail.isEmpty ? [] : [String(tail)])
        }
        return try parse(text.split(whereSeparator: \.isWhitespace).map(String.init))
    }
}

extension Vocabulary {

    /// In `usage` order. A test, not the compiler, checks it against `Command`'s cases.
    public static let verbs: [Verb] = [
        Verb("focus", argument: .direction,
             summary: "Focus the neighbouring column or window.",
             build: { verb, args in .focus(try direction(args, verb: verb)) }),

        Verb("move-window", argument: .direction,
             summary: "Move the focused window one slot.",
             build: { verb, args in .moveWindow(try direction(args, verb: verb)) }),

        Verb("consume-or-expel", argument: .direction,
             summary: "Pull a window into or out of the column.",
             build: { verb, args in .consumeOrExpel(try direction(args, verb: verb)) }),

        Verb("layout", argument: .layoutKind,
             summary: "Put the focused workspace into a layout.",
             build: { verb, args in .setLayout(try layoutKind(args, verb: verb)) }),

        Verb("center-column", summary: "Centre the focused column in the viewport.",
             build: bare(.centerColumn)),

        Verb("cycle-width", summary: "Cycle the column through the width presets.",
             build: bare(.cycleWidth)),

        Verb("grow", argument: .delta,
             summary: "Widen the focused column.",
             build: { verb, args in .grow(try sizeDelta(args, verb: verb)) }),

        Verb("shrink", argument: .delta,
             summary: "Narrow the focused column.",
             build: { verb, args in .shrink(try sizeDelta(args, verb: verb)) }),

        Verb("cycle-height", summary: "Cycle the window through the height presets.",
             build: bare(.cycleHeight)),

        Verb("fullscreen", argument: .toggle,
             summary: "Toggle the focused window to the strip's full width, and back.",
             build: { verb, args in .fullscreen(try toggle(args, verb: verb)) }),

        Verb("float", argument: .toggle,
             summary: "Toggle floating for the focused window.",
             build: { verb, args in .float(try toggle(args, verb: verb)) }),

        Verb("pin", argument: .pin,
             summary: "Hold the focused window at an edge of the display, or let it go.",
             build: { verb, args in .pin(try pinIntent(args, verb: verb)) }),

        Verb("focus-pinned", summary: "Move focus between the pinned windows and the strip.",
             build: bare(.focusPinned)),

        Verb("close-window", summary: "Close the focused window.", build: bare(.closeWindow)),

        Verb("toggle-drawer", argument: .drawer,
             summary: "Open a drawer over the strip, or close it.",
             build: { verb, args in .toggleDrawer(try drawerName(args, verb: verb)) }),

        Verb("open-drawer", argument: .drawer,
             summary: "Open a drawer over the strip, or bring it to this display.",
             build: { verb, args in .openDrawer(try drawerName(args, verb: verb)) }),

        Verb("close-drawer", summary: "Close the drawer open on this display.",
             build: bare(.closeDrawer)),

        Verb("move-into-drawer", argument: .drawer,
             summary: "Put the focused window in a drawer, evicting what was there.",
             build: { verb, args in .moveIntoDrawer(try drawerName(args, verb: verb)) }),

        Verb("move-out-of-drawer", summary: "Take the focused window out of its drawer.",
             build: bare(.moveOutOfDrawer)),

        Verb("toggle-in-drawer", argument: .drawer,
             summary: "Put the focused window in a drawer, or take it out if it's there.",
             build: { verb, args in .toggleInDrawer(try drawerName(args, verb: verb)) }),

        Verb("focus-workspace", argument: .workspace,
             summary: "Switch to a workspace, wherever it lives.",
             build: { verb, args in .focusWorkspace(try workspaceRef(args, verb: verb)) }),

        Verb("move-to-workspace", argument: .workspace,
             summary: "Move the focused window to a workspace.",
             build: { verb, args in .moveToWorkspace(try workspaceRef(args, verb: verb)) }),

        Verb("move-to-workspace-and-focus", argument: .workspace,
             summary: "Move the focused window to a workspace and follow it.",
             build: { verb, args in .moveToWorkspaceAndFocus(try workspaceRef(args, verb: verb)) }),

        Verb("focus-monitor", argument: .monitor,
             summary: "Move to another display, whatever it is showing.",
             build: { verb, args in .focusMonitor(try monitorRef(args, verb: verb)) }),

        Verb("move-to-monitor", argument: .monitor,
             summary: "Move the focused window to what another display is showing.",
             build: { verb, args in .moveToMonitor(try monitorRef(args, verb: verb)) }),

        Verb("move-to-monitor-and-focus", argument: .monitor,
             summary: "Move the focused window to another display and follow it.",
             build: { verb, args in .moveToMonitorAndFocus(try monitorRef(args, verb: verb)) }),

        Verb("move-workspace-to-monitor", argument: .monitor,
             summary: "Hand this workspace to another display.",
             build: { verb, args in .moveWorkspaceToMonitor(try monitorRef(args, verb: verb)) }),

        Verb("move-workspace-to-monitor-and-focus", argument: .monitor,
             summary: "Hand this workspace to another display and follow it.",
             build: { verb, args in .moveWorkspaceToMonitorAndFocus(try monitorRef(args, verb: verb)) }),

        Verb("exec", argument: .shellLine,
             summary: "Run a shell command line, without waiting for it.",
             build: { verb, args in .exec(try commandLine(args, verb: verb)) }),

        Verb("config", argument: .configOverride,
             summary: "Change a setting in memory, until reset — the file is left alone.",
             build: { verb, args in .override(try overrideIntent(args, verb: verb)) }),

        Verb("watch", argument: .watchStream,
             summary: "Print the desktop, or where windows are drawn, as JSON whenever it changes.",
             build: { verb, args in .watch(try watchStream(args, verb: verb)) }),
    ]

    private static func bare(_ command: Command) -> @Sendable (Verb, [String]) throws -> Command {
        { verb, args in
            try noMore(args[...], verb: verb.name)
            return command
        }
    }

    private static func only(_ args: [String], verb: Verb) throws -> String {
        guard let first = args.first else {
            throw CommandSyntaxError.missingArgument(verb: verb.name,
                                                     expected: verb.argument.signature)
        }
        try noMore(args.dropFirst(), verb: verb.name)
        return first
    }

    private static func noMore(_ extra: ArraySlice<String>, verb: String) throws {
        guard extra.isEmpty else {
            throw CommandSyntaxError.tooManyArguments(verb: verb, extra: Array(extra))
        }
    }

    private static func badArgument(_ word: String, verb: Verb) -> CommandSyntaxError {
        .badArgument(verb: verb.name, value: word, expected: verb.argument.signature)
    }

    private static func direction(_ args: [String], verb: Verb) throws -> Direction {
        let word = try only(args, verb: verb)
        guard let direction = Direction(rawValue: word) else { throw badArgument(word, verb: verb) }
        return direction
    }

    /// One word, as the file spells it: a quoted argument reaches here whole, spaces and all.
    private static func drawerName(_ args: [String], verb: Verb) throws -> String {
        let word = try only(args, verb: verb)
        guard !word.contains(where: \.isWhitespace) else { throw badArgument(word, verb: verb) }
        return word
    }

    private static func toggle(_ args: [String], verb: Verb) throws -> Toggle {
        guard let word = args.first else { return .toggle }
        try noMore(args.dropFirst(), verb: verb.name)
        guard let toggle = Toggle(rawValue: word) else { throw badArgument(word, verb: verb) }
        return toggle
    }

    private static func watchStream(_ args: [String], verb: Verb) throws -> WatchStream {
        guard let word = args.first else { return .desktop }
        try noMore(args.dropFirst(), verb: verb.name)
        guard let stream = WatchStream(rawValue: word) else { throw badArgument(word, verb: verb) }
        return stream
    }

    private static func layoutKind(_ args: [String], verb: Verb) throws -> Layout.Kind {
        let word = try only(args, verb: verb)
        guard let kind = Layout.Kind(rawValue: word) else { throw badArgument(word, verb: verb) }
        return kind
    }

    private static func pinIntent(_ args: [String], verb: Verb) throws -> PinIntent {
        let word = try only(args, verb: verb)
        guard let intent = PinIntent(rawValue: word) else { throw badArgument(word, verb: verb) }
        return intent
    }

    /// `pt` and a bare number are aliases of `px`, so `.magnitude` lists only what may be offered.
    private static func sizeDelta(_ args: [String], verb: Verb) throws -> SizeDelta {
        let word = try only(args, verb: verb)
        var digits = Substring(word)
        var isPercent = false
        if digits.hasSuffix("%") {
            digits = digits.dropLast()
            isPercent = true
        } else if digits.hasSuffix("px") || digits.hasSuffix("pt") {
            digits = digits.dropLast(2)
        }
        guard let value = Double(digits), value.isFinite, value > 0 else {
            throw badArgument(word, verb: verb)
        }
        return isPercent ? .percent(value) : .points(value)
    }

    /// From argv, the words the user's own shell left are rejoined, so both spellings of one line agree.
    private static func commandLine(_ args: [String], verb: Verb) throws -> String {
        let line = args.joined(separator: " ").trimmed
        guard !line.isEmpty else {
            throw CommandSyntaxError.missingArgument(verb: verb.name,
                                                     expected: verb.argument.signature)
        }
        return String(line)
    }

    /// The value is everything after the key, since a list (`[0.5, 1]`) owns its spaces.
    private static func overrideIntent(_ args: [String], verb: Verb) throws -> OverrideIntent {
        var rest = args.joined(separator: " ").trimmed
        let missing = CommandSyntaxError.missingArgument(verb: verb.name, expected: verb.argument.signature)
        guard let subcommand = popWord(&rest) else { throw missing }
        guard subcommand == OverrideIntent.word else { throw badArgument(subcommand, verb: verb) }
        guard let first = popWord(&rest) else { throw missing }
        switch first {
        case "reset":
            guard let key = popWord(&rest) else { return .reset(key: nil) }
            try noMore(rest.split(whereSeparator: \.isWhitespace).map(String.init)[...], verb: verb.name)
            return .reset(key: key)
        case "toggle":
            guard let key = popWord(&rest), !rest.isEmpty else { throw missing }
            return .toggle(key: key, value: String(rest))
        default:
            guard !rest.isEmpty else { throw missing }
            return .set(key: first, value: String(rest))
        }
    }

    private static func popWord(_ text: inout Substring) -> String? {
        let word = text.prefix(while: { !$0.isWhitespace })
        guard !word.isEmpty else { return nil }
        text = text.dropFirst(word.count).trimmed
        return String(word)
    }

    private static func workspaceRef(_ args: [String], verb: Verb) throws -> WorkspaceRef {
        let word = try only(args, verb: verb)
        switch word {
        case "next": return .next
        case "previous", "prev": return .previous
        case "next-non-empty": return .nextOccupied
        case "previous-non-empty", "prev-non-empty": return .previousOccupied
        default:
            guard let name = WorkspaceName(word) else { throw badArgument(word, verb: verb) }
            return .name(name)
        }
    }

    /// An index below 1 is refused, not clamped: `focus-monitor 0` is a typo, and the resolution's
    /// clamp would hide it.
    private static func monitorRef(_ args: [String], verb: Verb) throws -> MonitorRef {
        let word = try only(args, verb: verb)
        switch word {
        case "next": return .next
        case "previous", "prev": return .previous
        case "next-wrap": return .nextWrapping
        case "previous-wrap", "prev-wrap": return .previousWrapping
        default:
            if let direction = Direction(rawValue: word) { return .direction(direction) }
            guard let index = Int(word), index >= 1 else { throw badArgument(word, verb: verb) }
            return .index(index)
        }
    }

}

// Each grammar is read off the type that parses it back, so `usage` and the parser can't drift.

extension Verb.Argument {

    static let direction = Verb.Argument.words(Direction.allCases.map(\.rawValue), default: nil)

    static let toggle = Verb.Argument.words(Toggle.allCases.map(\.rawValue),
                                            default: Toggle.toggle.rawValue)

    static let delta = Verb.Argument.magnitude(units: ["px", "%"])

    /// No default: a side isn't something to guess.
    static let pin = Verb.Argument.words(PinIntent.allCases.map(\.rawValue), default: nil)

    static let watchStream = Verb.Argument.words(WatchStream.allCases.map(\.rawValue),
                                                 default: WatchStream.desktop.rawValue)

    /// `<strip|stack>`. No default, for `pin`'s reason.
    static let layoutKind = Verb.Argument.words(Layout.Kind.allCases.map(\.rawValue), default: nil)

    static let drawer = Verb.Argument.name(grammar: "<name>", placeholder: "music",
                                           hint: "Any name: a drawer is made by putting a window in it.")

    static let shellLine = Verb.Argument.line(grammar: "<shell command>", placeholder: "shell command",
                                              hint: "Run through /bin/sh, without waiting for it.")

    static let configOverride = Verb.Argument.line(
        grammar: "override [toggle] <key> <value> | override reset [<key>]",
        placeholder: "override toggle focus.unfocused-opacity 1",
        hint: "A setting as `emira config set` takes it, held in memory until reset. The file is left alone.")

    static let workspace = Verb.Argument.address(
        words: [WorkspaceRef.next, .previous, .nextOccupied, .previousOccupied].map(\.word),
        name: .alphabet(WorkspaceName.all.map(\.description)),
        grammar: "0-9|a-z|(next|prev)[-non-empty]")

    static let monitor = Verb.Argument.address(
        words: Direction.allCases.map { MonitorRef.direction($0).word }
            + [MonitorRef.next, .previous, .nextWrapping, .previousWrapping].map(\.word),
        name: .number(atLeast: 1),
        grammar: "N|left|right|up|down|(next|prev)[-wrap]")
}

extension StringProtocol {
    var trimmed: SubSequence {
        guard let first = firstIndex(where: { !$0.isWhitespace }),
              let last = lastIndex(where: { !$0.isWhitespace }) else { return self[endIndex...] }
        return self[first...last]
    }
}

extension SizeDelta {
    var word: String {
        switch self {
        case .points(let points): return Self.number(points) + "px"
        case .percent(let percent): return Self.number(percent) + "%"
        }
    }

    private static func number(_ value: Double) -> String {
        guard value == value.rounded(), abs(value) < 1e15 else { return String(value) }
        return String(Int64(value))
    }
}

extension OverrideIntent {
    public static let word = "override"

    var words: [String] {
        switch self {
        case .set(let key, let value):    return [key, value]
        case .toggle(let key, let value): return ["toggle", key, value]
        case .reset(let key):             return ["reset"] + (key.map { [$0] } ?? [])
        }
    }
}

extension WorkspaceRef {
    var word: String {
        switch self {
        case .name(let name): return name.description
        case .next: return "next"
        case .previous: return "previous"
        case .nextOccupied: return "next-non-empty"
        case .previousOccupied: return "previous-non-empty"
        }
    }
}

extension MonitorRef {
    var word: String {
        switch self {
        case .index(let n): return String(n)
        case .direction(let direction): return direction.rawValue
        case .next: return "next"
        case .previous: return "previous"
        case .nextWrapping: return "next-wrap"
        case .previousWrapping: return "previous-wrap"
        }
    }
}

// The debug commands
//
// Spelled here so they test without the CLI, and parsed only by the CLI.

extension DebugCommand {
    public static let name = "debug"

    public static func opens(_ word: String) -> Bool { word == name || word == "dump-state" }

    public var words: [String] {
        switch self {
        case .state: return []
        case .move(let selector, let destination): return ["move", selector.word, destination.word]
        }
    }

    public static var usage: String {
        let lines = [
            (name, "Print the daemon's live state as JSON."),
            ("\(name) move <window-id|bundle-id> <0-9|a-z|drawer:NAME>",
             "Put a window, or every window of an app, on a workspace or in a drawer at once."),
        ]
        let width = lines.map(\.0.count).max() ?? 0
        return lines.map { signature, summary in
            "  \(signature)\(String(repeating: " ", count: width - signature.count + 2))\(summary)"
        }.joined(separator: "\n")
    }

    public static func parse(_ words: [String]) throws -> DebugCommand {
        guard let sub = words.first else { return .state }
        let verb = "\(name) move"
        let grammar = "<window-id|bundle-id> <0-9|a-z|drawer:NAME>"
        guard sub == "move" else {
            throw CommandSyntaxError.badArgument(verb: name, value: sub, expected: "nothing, or 'move'")
        }
        let args = words.dropFirst()
        guard args.count >= 2, let window = args.first, let address = args.dropFirst().first else {
            throw CommandSyntaxError.missingArgument(verb: verb, expected: grammar)
        }
        guard args.count == 2 else {
            throw CommandSyntaxError.tooManyArguments(verb: verb, extra: Array(args.dropFirst(2)))
        }
        guard let destination = DebugDestination(address) else {
            throw CommandSyntaxError.badArgument(verb: verb, value: address,
                                                 expected: "<0-9|a-z|drawer:NAME>")
        }
        return .move(UInt64(window).map { .id(WindowId($0)) } ?? .app(window), to: destination)
    }
}

extension DebugDestination {
    /// Prefixed, since any word names a drawer and a mistyped address mustn't quietly become one.
    static let drawerPrefix = "drawer:"

    init?(_ word: String) {
        if let name = WorkspaceName(word) {
            self = .workspace(name)
        } else if word.hasPrefix(Self.drawerPrefix), word.count > Self.drawerPrefix.count {
            self = .drawer(String(word.dropFirst(Self.drawerPrefix.count)))
        } else {
            return nil
        }
    }

    var word: String {
        switch self {
        case .workspace(let name): return name.description
        case .drawer(let name): return Self.drawerPrefix + name
        }
    }
}

extension WindowSelector {
    var word: String {
        switch self {
        case .id(let id): return String(id.raw)
        case .app(let bundle): return bundle
        }
    }
}
