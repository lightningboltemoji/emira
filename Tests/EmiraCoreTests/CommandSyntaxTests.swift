import Foundation
import Testing
@testable import EmiraCore

/// The surface syntax of the vocabulary — the spelling shared by the CLI and the config file's
/// keybindings. Two properties carry the file: every command round-trips through its canonical words,
/// and the verb table covers every case (the one thing the compiler can't check here). The rest is
/// diagnostics: each way of getting it wrong is a distinct, printable error rather than a shrug.
@Suite struct CommandSyntaxTests {

    /// One of every case, including each supporting-enum shape. Kept in the same spirit as
    /// `CommandTests.everyCommandRoundTrips` — a new `Command` case is meant to be added here too,
    /// and `verbTableCoversEveryCommand` fails if the table and this list disagree.
    static let all: [Command] = [
        .focus(.left), .focus(.right), .focus(.up), .focus(.down),
        .moveWindow(.left), .moveWindow(.down),
        .moveToWorkspace(.name(WorkspaceName("3")!)), .moveToWorkspace(.next),
        .moveToWorkspace(.previous), .moveToWorkspace(.nextOccupied),
        .moveToWorkspace(.previousOccupied),
        .moveToWorkspaceAndFocus(.name(WorkspaceName("a")!)), .moveToWorkspaceAndFocus(.next),
        .cycleWidth, .cycleHeight,
        .grow(.points(100)), .grow(.percent(10)),
        .shrink(.points(12.5)), .shrink(.percent(5)),
        .consumeOrExpel(.left), .consumeOrExpel(.right),
        .setLayout(.strip), .setLayout(.stack),
        .fullscreen(.on), .fullscreen(.off), .fullscreen(.toggle),
        .float(.on), .float(.off), .float(.toggle),
        .pin(.left), .pin(.toggleLeft), .pin(.right), .pin(.toggleRight), .pin(.off),
        .focusPinned,
        .focusWorkspace(.name(.first)), .focusWorkspace(.name(.last)),
        .focusWorkspace(.next), .focusWorkspace(.previous),
        .focusWorkspace(.nextOccupied), .focusWorkspace(.previousOccupied),
        .focusMonitor(.index(1)), .focusMonitor(.index(12)), .focusMonitor(.direction(.left)),
        .focusMonitor(.direction(.down)), .focusMonitor(.next), .focusMonitor(.previous),
        .moveToMonitor(.index(2)), .moveToMonitor(.direction(.right)),
        .moveToMonitorAndFocus(.next), .moveToMonitorAndFocus(.direction(.up)),
        .moveWorkspaceToMonitor(.previous), .moveWorkspaceToMonitor(.index(3)),
        .moveWorkspaceToMonitorAndFocus(.next), .moveWorkspaceToMonitorAndFocus(.direction(.left)),
        .closeWindow, .centerColumn, .watch(.desktop), .watch(.presentation),
        .exec("ghostty"), .exec("osascript -e 'tell application \"Ghostty\" to new window'"),
        .override(.set(key: "layout.width-presets", value: "[0.5, 1]")),
        .override(.toggle(key: "focus.unfocused-opacity", value: "1")),
        .override(.reset(key: "focus.unfocused-blur")), .override(.reset(key: nil)),
    ]

    // The two load-bearing properties

    @Test func everyCommandRoundTripsThroughItsWords() throws {
        for command in Self.all {
            let words = command.words
            #expect(try Command.parse(words) == command,
                    "round-trip changed \(command) (spelled '\(words.joined(separator: " "))')")
        }
    }

    /// The `verbs` table can't be exhaustiveness-checked by the compiler, so check it against the one
    /// thing that *is* exhaustive: the `words` switch. A new case with no table entry (unparseable) or
    /// a table entry no command produces (dead verb) both fail here.
    @Test func verbTableCoversEveryCommand() {
        let spelled = Set(Self.all.compactMap(\.words.first))
        let tabled = Set(Vocabulary.verbs.map(\.name))
        #expect(spelled == tabled,
                "unparseable: \(spelled.subtracting(tabled).sorted()); dead: \(tabled.subtracting(spelled).sorted())")
    }

    // The table as something a control can be built from
    //
    // The vocabulary is offerable — a keybinding editor reads `Verb.argument` to decide whether to put a
    // popup, a number field or a text field beside the verb. What makes that safe is that everything the
    // table offers is something `parse` takes back, which is what these three check.

    /// **Every word the table offers parses.** A popup rung that produced a syntax error would be the
    /// editor teaching the user a spelling the file refuses.
    @Test func everyOfferedWordParsesBackToACommand() throws {
        for verb in Vocabulary.verbs {
            switch verb.argument {
            case .none:
                #expect(throws: Never.self, "\(verb.name) takes nothing but refused it") {
                    try Command.parse([verb.name])
                }
            case .words(let words, let fallback):
                for word in words {
                    #expect(throws: Never.self, "\(verb.name) offers '\(word)' and refused it") {
                        try Command.parse([verb.name, word])
                    }
                }
                // A default is a promise that the bare verb is a command.
                if fallback != nil {
                    #expect(throws: Never.self, "\(verb.name) has a default and refused a bare verb") {
                        try Command.parse([verb.name])
                    }
                } else {
                    #expect(throws: CommandSyntaxError.self, "\(verb.name) needs an argument") {
                        try Command.parse([verb.name])
                    }
                }
            case .address(let words, let name, _):
                for word in words {
                    #expect(throws: Never.self, "\(verb.name) offers '\(word)' and refused it") {
                        try Command.parse([verb.name, word])
                    }
                }
                switch name {
                case .alphabet(let addresses):
                    #expect(addresses.count == 36)
                    for address in addresses {
                        #expect(throws: Never.self, "\(verb.name) refused address '\(address)'") {
                            try Command.parse([verb.name, address])
                        }
                    }
                case .number(let floor):
                    #expect(throws: Never.self) { try Command.parse([verb.name, String(floor)]) }
                    // …and the rung below the floor is the one the field must not offer.
                    #expect(throws: CommandSyntaxError.self) {
                        try Command.parse([verb.name, String(floor - 1)])
                    }
                }
            case .magnitude(let units):
                for unit in units {
                    #expect(throws: Never.self, "\(verb.name) offers '\(unit)' and refused it") {
                        try Command.parse([verb.name, "50\(unit)"])
                    }
                }
            case .line(_, let placeholder, _):
                // A placeholder is an example, so it has to be one the verb takes.
                #expect(throws: Never.self, "\(verb.name)'s placeholder '\(placeholder)' is refused") {
                    try Command.parse(line: "\(verb.name) \(placeholder)")
                }
            }
        }
    }

    /// The other direction: a magnitude the editor composed comes back out spelled the same way, so a
    /// number field and a unit toggle are a complete control for `grow`.
    @Test func everyMagnitudeUnitRoundTripsThroughItsWord() throws {
        let deltas: [String: SizeDelta] = ["px": .points(50), "%": .percent(50)]
        for verb in Vocabulary.verbs {
            guard case .magnitude(let units) = verb.argument else { continue }
            for unit in units {
                let delta = try #require(deltas[unit], "no round-trip written for unit '\(unit)'")
                #expect(delta.word == "50\(unit)")
                let command = try Command.parse([verb.name, delta.word])
                #expect(command.words == [verb.name, delta.word])
            }
        }
    }

    /// **Pinned, because the usage output is `emira --help`.** The signatures are now derived from the
    /// arguments rather than spelled beside them, and this is what says the derivation lands on the same
    /// bytes it replaced.
    @Test func everySignatureIsSpelledExactlyAsItWas() {
        let expected: [String: String] = [
            "focus": "focus <left|right|up|down>",
            "move-window": "move-window <left|right|up|down>",
            "consume-or-expel": "consume-or-expel <left|right|up|down>",
            "layout": "layout <strip|stack>",
            "center-column": "center-column",
            "cycle-width": "cycle-width",
            "grow": "grow <Npx|N%>",
            "shrink": "shrink <Npx|N%>",
            "cycle-height": "cycle-height",
            "fullscreen": "fullscreen [on|off|toggle]",
            "float": "float [on|off|toggle]",
            "pin": "pin <left|toggle-left|right|toggle-right|off>",
            "focus-pinned": "focus-pinned",
            "close-window": "close-window",
            "focus-workspace": "focus-workspace <0-9|a-z|(next|prev)[-non-empty]>",
            "move-to-workspace": "move-to-workspace <0-9|a-z|(next|prev)[-non-empty]>",
            "move-to-workspace-and-focus":
                "move-to-workspace-and-focus <0-9|a-z|(next|prev)[-non-empty]>",
            "focus-monitor": "focus-monitor <N|left|right|up|down|next|prev>",
            "move-to-monitor": "move-to-monitor <N|left|right|up|down|next|prev>",
            "move-to-monitor-and-focus": "move-to-monitor-and-focus <N|left|right|up|down|next|prev>",
            "move-workspace-to-monitor": "move-workspace-to-monitor <N|left|right|up|down|next|prev>",
            "move-workspace-to-monitor-and-focus":
                "move-workspace-to-monitor-and-focus <N|left|right|up|down|next|prev>",
            "exec": "exec <shell command>",
            "config": "config override [toggle] <key> <value> | override reset [<key>]",
            "watch": "watch [desktop|presentation]",
        ]
        #expect(Set(expected.keys) == Set(Vocabulary.verbs.map(\.name)))
        for verb in Vocabulary.verbs {
            #expect(verb.signature == expected[verb.name], "signature moved for '\(verb.name)'")
        }
    }

    /// Only `exec` and `config` take the rest of the line, and it is `.line` that says so — the flag
    /// is not a third thing to remember to set.
    @Test func onlyTheOpenArgumentsTakeTheRestOfTheLine() {
        for verb in Vocabulary.verbs {
            let isOpen: Bool
            if case .line = verb.argument { isOpen = true } else { isOpen = false }
            #expect(isOpen == ["exec", "config"].contains(verb.name),
                    "'\(verb.name)' disagrees about its raw tail")
        }
    }

    /// **`config` is a verb for `override` alone.** The CLI keeps the file's subcommands and sends only
    /// `config override`, so the verb refuses every other one — a binding naming `config set` would
    /// otherwise reach a daemon that has no file to write.
    @Test func theConfigVerbTakesOnlyOverride() throws {
        #expect(Command.override(.reset(key: nil)).words.prefix(2) == ["config", OverrideIntent.word])
        for subcommand in ["check", "explain", "get", "set"] {
            let error = try #require(throws: CommandSyntaxError.self) {
                try Command.parse(line: "config \(subcommand) focus.unfocused-opacity 1")
            }
            #expect(error == .badArgument(verb: "config", value: subcommand,
                                          expected: "override [toggle] <key> <value> | override reset [<key>]"))
        }
    }

    // Canonical spellings (pinned — they're a user-facing contract)

    @Test func canonicalSpellingsAreStable() {
        #expect(Command.focus(.left).words == ["focus", "left"])
        #expect(Command.moveWindow(.down).words == ["move-window", "down"])
        #expect(Command.moveToWorkspace(.name(WorkspaceName("3")!)).words == ["move-to-workspace", "3"])
        #expect(Command.moveToWorkspace(.previous).words == ["move-to-workspace", "previous"])
        #expect(Command.moveToWorkspaceAndFocus(.name(WorkspaceName("a")!)).words
                == ["move-to-workspace-and-focus", "a"])
        #expect(Command.focusWorkspace(.nextOccupied).words == ["focus-workspace", "next-non-empty"])
        #expect(Command.focusWorkspace(.previousOccupied).words
                == ["focus-workspace", "previous-non-empty"])
        #expect(Command.consumeOrExpel(.left).words == ["consume-or-expel", "left"])
        #expect(Command.fullscreen(.toggle).words == ["fullscreen", "toggle"])
        #expect(Command.cycleWidth.words == ["cycle-width"])
        #expect(Command.closeWindow.words == ["close-window"])
        #expect(Command.debug(.state).words == ["debug"])
        #expect(Command.debug(.move(.app("com.apple.Terminal"), to: WorkspaceName("3")!)).words
                == ["debug", "move", "com.apple.Terminal", "3"])
        #expect(Command.watch(.desktop).words == ["watch"])
        #expect(Command.watch(.presentation).words == ["watch", "presentation"])
    }

    @Test func aliasesParseToTheSameCommand() throws {
        #expect(try Command.parse(["focus-workspace", "prev"]) == .focusWorkspace(.previous))
        #expect(try Command.parse(["move-to-workspace", "prev"]) == .moveToWorkspace(.previous))
        // `prev-non-empty` is the short spelling; `previous-non-empty` is what `words` emits.
        #expect(try Command.parse(["focus-workspace", "prev-non-empty"])
                == .focusWorkspace(.previousOccupied))
        #expect(try Command.parse(["focus-workspace", "previous-non-empty"])
                == .focusWorkspace(.previousOccupied))
    }

    /// The spelling a keybind actually wants: bare `fullscreen` means "flip it".
    @Test func togglesDefaultToToggleWhenTheArgumentIsOmitted() throws {
        #expect(try Command.parse(["fullscreen"]) == .fullscreen(.toggle))
        #expect(try Command.parse(["float"]) == .float(.toggle))
        #expect(try Command.parse(["float", "off"]) == .float(.off))
    }

    /// The form a config binding's right-hand side arrives in (`alt-h = "focus left"`).
    @Test func aWholeLineParsesLikeArgv() throws {
        #expect(try Command.parse(line: "focus left") == .focus(.left))
        #expect(try Command.parse(line: "  move-to-workspace   2  ")
                == .moveToWorkspace(.name(WorkspaceName("2")!)))
        #expect(try Command.parse(line: "cycle-width") == .cycleWidth)
    }

    // `exec`, whose argument owns its own whitespace

    /// The motivating binding: a shell line whose interior quoting and spacing must survive intact.
    /// Every other verb's argument is a word, so `parse(line:)` splits — for this one it must not.
    @Test func execTakesTheRestOfTheLineVerbatim() throws {
        let script = "osascript -e 'tell application \"Ghostty\" to new window'"
        #expect(try Command.parse(line: "exec \(script)") == .exec(script))
        // Interior runs of whitespace are the user's, not separators.
        #expect(try Command.parse(line: "exec echo  a   b") == .exec("echo  a   b"))
        // Words that would otherwise be verbs or arguments are just text here.
        #expect(try Command.parse(line: "exec focus left") == .exec("focus left"))
    }

    /// From argv the user's own shell has already done the splitting, so the tail is rejoined — which
    /// is what makes `emira exec …` and the config's `exec …` land on the same string.
    @Test func execFromArgvRejoinsWhatTheShellSplit() throws {
        #expect(try Command.parse(["exec", "open", "-a", "Ghostty"]) == .exec("open -a Ghostty"))
        // The single-argument spelling (the user quoted it) is the one `words` round-trips through.
        #expect(try Command.parse(["exec", "echo hi"]) == .exec("echo hi"))
    }

    /// Only the raw tail is trimmed at its ends; nothing inside it is touched.
    @Test func execTrimsItsEndsAndRefusesAnEmptyLine() throws {
        #expect(try Command.parse(line: "exec   ghostty  ") == .exec("ghostty"))
        for empty in ["exec", "exec   "] {
            let error = try #require(throws: CommandSyntaxError.self) { try Command.parse(line: empty) }
            #expect(error == .missingArgument(verb: "exec", expected: "<shell command>"))
        }
        #expect(throws: CommandSyntaxError.missingArgument(verb: "exec", expected: "<shell command>")) {
            try Command.parse(["exec"])
        }
    }

    // `config override`, whose value is the rest of the line too

    /// The three forms. The key is one word; the value is everything after it, because a list owns its
    /// spaces — and neither is checked here, since the schema that could is not the core's.
    @Test func overrideReadsItsThreeForms() throws {
        #expect(try Command.parse(line: "config override focus.unfocused-opacity 0.8")
                == .override(.set(key: "focus.unfocused-opacity", value: "0.8")))
        #expect(try Command.parse(line: "config override toggle focus.unfocused-opacity 1")
                == .override(.toggle(key: "focus.unfocused-opacity", value: "1")))
        #expect(try Command.parse(line: "config override reset focus.unfocused-opacity")
                == .override(.reset(key: "focus.unfocused-opacity")))
        #expect(try Command.parse(line: "config override reset") == .override(.reset(key: nil)))
        #expect(try Command.parse(line: "config  override  layout.width-presets   [0.5,  1]  ")
                == .override(.set(key: "layout.width-presets", value: "[0.5,  1]")))
    }

    /// From argv, a list the shell split comes back as one value — `emira config override k 0.5 1` and
    /// the binding `config override k 0.5 1` land on the same intent.
    @Test func overrideFromArgvRejoinsTheValue() throws {
        #expect(try Command.parse(["config", "override", "layout.width-presets", "0.5", "1"])
                == .override(.set(key: "layout.width-presets", value: "0.5 1")))
        #expect(try Command.parse(["config", "override", "toggle", "layout.width-presets", "[0.5, 1]"])
                == .override(.toggle(key: "layout.width-presets", value: "[0.5, 1]")))
    }

    @Test func overrideRefusesWhatIsMissingAndWhatIsExtra() throws {
        let grammar = "override [toggle] <key> <value> | override reset [<key>]"
        for line in ["config", "config override", "config override focus.unfocused-opacity",
                     "config override toggle", "config override toggle focus.unfocused-opacity"] {
            let error = try #require(throws: CommandSyntaxError.self) { try Command.parse(line: line) }
            #expect(error == .missingArgument(verb: "config", expected: grammar), "\(line)")
        }
        #expect(throws: CommandSyntaxError.tooManyArguments(verb: "config", extra: ["b", "c"])) {
            try Command.parse(line: "config override reset a b c")
        }
    }

    @Test func anEmptyInvocationIsNoVerb() {
        #expect(throws: CommandSyntaxError.noVerb) { try Command.parse([]) }
        #expect(throws: CommandSyntaxError.noVerb) { try Command.parse([""]) }
        #expect(throws: CommandSyntaxError.noVerb) { try Command.parse(line: "   ") }
    }

    @Test func anUnknownVerbNamesTheWordTyped() {
        #expect(throws: CommandSyntaxError.unknownVerb("frobnicate")) {
            try Command.parse(["frobnicate", "left"])
        }
        // Near-misses are unknown verbs, not helpful guesses — no fuzzy matching by design.
        #expect(throws: CommandSyntaxError.unknownVerb("move")) { try Command.parse(["move", "left"]) }
    }

    @Test func aMissingArgumentNamesTheGrammar() throws {
        let error = try #require(throws: CommandSyntaxError.self) { try Command.parse(["focus"]) }
        #expect(error == .missingArgument(verb: "focus", expected: "<left|right|up|down>"))
        #expect("\(error)" == "'focus' needs an argument: <left|right|up|down>")
    }

    @Test func aBadArgumentNamesTheValueAndTheGrammar() throws {
        let error = try #require(throws: CommandSyntaxError.self) {
            try Command.parse(["focus", "sideways"])
        }
        #expect(error == .badArgument(verb: "focus", value: "sideways",
                                      expected: "<left|right|up|down>"))
        #expect("\(error)".contains("sideways"))

        #expect(throws: CommandSyntaxError.badArgument(verb: "fullscreen", value: "yes",
                                                       expected: "[on|off|toggle]")) {
            try Command.parse(["fullscreen", "yes"])
        }
    }

    /// A bare `watch` has always been the desktop, and a bar that runs it keeps working.
    @Test func aBareWatchIsTheDesktop() throws {
        #expect(try Command.parse(["watch"]) == .watch(.desktop))
        #expect(try Command.parse(["watch", "presentation"]) == .watch(.presentation))
        #expect(throws: CommandSyntaxError.badArgument(verb: "watch", value: "frames",
                                                       expected: "[desktop|presentation]")) {
            try Command.parse(["watch", "frames"])
        }
    }

    // `grow` / `shrink` arguments

    /// The unit is points throughout the core, but `px` is what people type — so `100px`, `100pt` and a
    /// bare `100` are one value, and `100px` is the spelling it comes back out as.
    @Test func aSizeDeltaAcceptsPointsSpelledThreeWaysAndPercent() throws {
        for spelling in ["100", "100px", "100pt"] {
            #expect(try Command.parse(["grow", spelling]) == .grow(.points(100)))
        }
        #expect(try Command.parse(["shrink", "10%"]) == .shrink(.percent(10)))
        #expect(try Command.parse(["grow", "12.5%"]) == .grow(.percent(12.5)))
        #expect(Command.grow(.points(100)).words == ["grow", "100px"])
        #expect(Command.shrink(.percent(10)).words == ["shrink", "10%"])
        #expect(Command.grow(.points(12.5)).words == ["grow", "12.5px"])
    }

    /// The verb carries the sign, so a delta is a magnitude: `grow -10%` is refused rather than being a
    /// second spelling of `shrink 10%`, and `0` is a typo. The same guard catches everything else
    /// `Double.init` is happy to read.
    @Test func aSizeDeltaMustBeAPositiveFiniteMagnitude() throws {
        for bad in ["-10%", "-100px", "0", "0%", "nan", "inf", "1e400", "px", "%", "", "10 %", "wide"] {
            #expect(throws: CommandSyntaxError.self, "accepted '\(bad)'") {
                try Command.parse(["grow", bad])
            }
            #expect(throws: CommandSyntaxError.self, "accepted '\(bad)'") {
                try Command.parse(["shrink", bad])
            }
        }
        let error = try #require(throws: CommandSyntaxError.self) { try Command.parse(["grow"]) }
        #expect(error == .missingArgument(verb: "grow", expected: "<Npx|N%>"))
    }

    /// Workspaces are a fixed 36-address domain in *key* order — `1` first, `0` tenth — and every address
    /// is one character. There is no index to be off by one, so a two-character or out-of-domain word is
    /// the only way to get it wrong.
    @Test func aWorkspaceIsNamedByItsCharacterAndOneIsTheFirstOne() throws {
        #expect(try Command.parse(["focus-workspace", "1"]) == .focusWorkspace(.name(.first)))
        #expect(try Command.parse(["focus-workspace", "0"])
                == .focusWorkspace(.name(WorkspaceName("0")!)))          // accepted, and it is the tenth
        #expect(try Command.parse(["focus-workspace", "9"]) == .focusWorkspace(.name(WorkspaceName("9")!)))
        #expect(try Command.parse(["focus-workspace", "a"]) == .focusWorkspace(.name(WorkspaceName("a")!)))
        #expect(try Command.parse(["focus-workspace", "z"]) == .focusWorkspace(.name(.last)))
        // Every one of the 36 round-trips through the CLI spelling.
        for name in WorkspaceName.all {
            #expect(try Command.parse(["move-to-workspace", name.description])
                    == .moveToWorkspace(.name(name)))
        }
        // Case-sensitive like the type it parses into, and nothing outside the domain.
        for bad in ["A", "10", "-1", "1.5", "", "next-workspace", "aa", "!"] {
            #expect(throws: CommandSyntaxError.self, "accepted '\(bad)'") {
                try Command.parse(["focus-workspace", bad])
            }
        }
    }

    /// Trailing junk is a typo (`emira focus left right`), and swallowing it would silently do
    /// something the user didn't ask for.
    @Test func trailingWordsAreRefused() throws {
        let error = try #require(throws: CommandSyntaxError.self) {
            try Command.parse(["focus", "left", "right"])
        }
        #expect(error == .tooManyArguments(verb: "focus", extra: ["right"]))

        #expect(throws: CommandSyntaxError.tooManyArguments(verb: "cycle-width", extra: ["2"])) {
            try Command.parse(["cycle-width", "2"])
        }
        #expect(throws: CommandSyntaxError.tooManyArguments(verb: "fullscreen", extra: ["please"])) {
            try Command.parse(["fullscreen", "on", "please"])
        }
    }

    // The debug commands — spelled beside the vocabulary, and refused by it

    static let debugs: [DebugCommand] = [
        .state,
        .move(.id(WindowId(12)), to: WorkspaceName("3")!),
        .move(.app("com.apple.Terminal"), to: WorkspaceName("z")!),
        .move(.app("/opt/tools/bin/rex"), to: .first),
    ]

    @Test func everyDebugCommandRoundTripsThroughItsWords() throws {
        for command in Self.debugs {
            #expect(try DebugCommand.parse(command.words) == command,
                    "round-trip changed \(command) (spelled '\(command.words.joined(separator: " "))')")
        }
    }

    /// **Not the vocabulary.** Every surface but the CLI parses through `Command.parse`, so a `[keys]`
    /// binding naming one is refused by name rather than reaching the daemon from a keystroke.
    @Test func theVocabularyRefusesEveryDebugCommand() throws {
        for command in Self.debugs {
            #expect(throws: CommandSyntaxError.debugCommand("debug")) {
                try Command.parse(Command.debug(command).words)
            }
        }
        #expect(throws: CommandSyntaxError.debugCommand("dump-state")) {
            try Command.parse(line: "dump-state")
        }
        #expect(Vocabulary.verb(named: "debug") == nil)
    }

    @Test func debugOpensUnderBothItsNames() {
        #expect(DebugCommand.opens("debug"))
        #expect(DebugCommand.opens("dump-state"))
        #expect(!DebugCommand.opens("watch"))
    }

    /// A number is a window; anything else is an app — so an id is never read as a bundle.
    @Test func aDebugMoveReadsANumberAsAWindowAndAnythingElseAsAnApp() throws {
        #expect(try DebugCommand.parse(["move", "7", "2"]) == .move(.id(WindowId(7)), to: WorkspaceName("2")!))
        #expect(try DebugCommand.parse(["move", "com.apple.Safari", "a"])
                == .move(.app("com.apple.Safari"), to: WorkspaceName("a")!))
    }

    @Test func aDebugMoveSaysWhichWayItWasWrong() throws {
        let grammar = "<window-id|bundle-id> <0-9|a-z>"
        #expect(throws: CommandSyntaxError.missingArgument(verb: "debug move", expected: grammar)) {
            try DebugCommand.parse(["move", "7"])
        }
        #expect(throws: CommandSyntaxError.badArgument(verb: "debug move", value: "next",
                                                       expected: "<0-9|a-z>")) {
            try DebugCommand.parse(["move", "7", "next"])
        }
        #expect(throws: CommandSyntaxError.tooManyArguments(verb: "debug move", extra: ["now"])) {
            try DebugCommand.parse(["move", "7", "2", "now"])
        }
        #expect(throws: CommandSyntaxError.badArgument(verb: "debug", value: "frob",
                                                       expected: "nothing, or 'move'")) {
            try DebugCommand.parse(["frob"])
        }
    }

    @Test func usageListsEveryVerbWithItsGrammarInAlignedColumns() {
        let lines = Vocabulary.usage.split(separator: "\n").map(String.init)
        #expect(lines.count == Vocabulary.verbs.count)

        var summaryColumns: Set<Int> = []
        for (line, verb) in zip(lines, Vocabulary.verbs) {
            #expect(line.hasPrefix("  " + verb.signature), "usage line for '\(verb.name)': \(line)")
            #expect(line.hasSuffix(verb.summary), "usage line for '\(verb.name)': \(line)")
            summaryColumns.insert(line.count - verb.summary.count)
        }
        #expect(summaryColumns.count == 1, "summaries are not aligned: \(summaryColumns.sorted())")
    }
}
