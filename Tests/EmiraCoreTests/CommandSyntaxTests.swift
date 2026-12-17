import Foundation
import Testing
@testable import EmiraCore

@Suite struct CommandSyntaxTests {

    /// One of every case and argument shape: a new `Command` case goes here too.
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
        .focusMonitor(.nextWrapping), .moveWorkspaceToMonitorAndFocus(.previousWrapping),
        .closeWindow, .centerColumn, .watch(.desktop), .watch(.presentation),
        .toggleDrawer("music"), .openDrawer("notes"), .closeDrawer, .moveIntoDrawer("music"),
        .moveOutOfDrawer, .toggleInDrawer("music"),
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

    /// The compiler checks the `words` switch for exhaustiveness, but not the `verbs` table.
    @Test func verbTableCoversEveryCommand() {
        let spelled = Set(Self.all.compactMap(\.words.first))
        let tabled = Set(Vocabulary.verbs.map(\.name))
        #expect(spelled == tabled,
                "unparseable: \(spelled.subtracting(tabled).sorted()); dead: \(tabled.subtracting(spelled).sorted())")
    }

    // The table as something a control can be built from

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
                #expect(throws: Never.self, "\(verb.name)'s placeholder '\(placeholder)' is refused") {
                    try Command.parse(line: "\(verb.name) \(placeholder)")
                }
            case .name(_, let placeholder, _):
                #expect(throws: Never.self, "\(verb.name)'s placeholder '\(placeholder)' is refused") {
                    try Command.parse([verb.name, placeholder])
                }
                #expect(throws: CommandSyntaxError.self, "\(verb.name) took a second word") {
                    try Command.parse(line: "\(verb.name) \(placeholder) again")
                }
            }
        }
    }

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

    /// Pinned, because the usage output is `emira --help`.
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
            "toggle-drawer": "toggle-drawer <name>",
            "open-drawer": "open-drawer <name>",
            "close-drawer": "close-drawer",
            "move-into-drawer": "move-into-drawer <name>",
            "move-out-of-drawer": "move-out-of-drawer",
            "toggle-in-drawer": "toggle-in-drawer <name>",
            "focus-workspace": "focus-workspace <0-9|a-z|(next|prev)[-non-empty]>",
            "move-to-workspace": "move-to-workspace <0-9|a-z|(next|prev)[-non-empty]>",
            "move-to-workspace-and-focus":
                "move-to-workspace-and-focus <0-9|a-z|(next|prev)[-non-empty]>",
            "focus-monitor": "focus-monitor <N|left|right|up|down|(next|prev)[-wrap]>",
            "move-to-monitor": "move-to-monitor <N|left|right|up|down|(next|prev)[-wrap]>",
            "move-to-monitor-and-focus":
                "move-to-monitor-and-focus <N|left|right|up|down|(next|prev)[-wrap]>",
            "move-workspace-to-monitor":
                "move-workspace-to-monitor <N|left|right|up|down|(next|prev)[-wrap]>",
            "move-workspace-to-monitor-and-focus":
                "move-workspace-to-monitor-and-focus <N|left|right|up|down|(next|prev)[-wrap]>",
            "exec": "exec <shell command>",
            "config": "config override [toggle] <key> <value> | override reset [<key>]",
            "watch": "watch [desktop|presentation]",
        ]
        #expect(Set(expected.keys) == Set(Vocabulary.verbs.map(\.name)))
        for verb in Vocabulary.verbs {
            #expect(verb.signature == expected[verb.name], "signature moved for '\(verb.name)'")
        }
    }

    @Test func onlyTheOpenArgumentsTakeTheRestOfTheLine() {
        for verb in Vocabulary.verbs {
            let isOpen: Bool
            if case .line = verb.argument { isOpen = true } else { isOpen = false }
            #expect(isOpen == ["exec", "config"].contains(verb.name),
                    "'\(verb.name)' disagrees about its raw tail")
        }
    }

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
        #expect(Command.debug(.move(.app("com.apple.Terminal"), to: .workspace(WorkspaceName("3")!))).words
                == ["debug", "move", "com.apple.Terminal", "3"])
        #expect(Command.watch(.desktop).words == ["watch"])
        #expect(Command.watch(.presentation).words == ["watch", "presentation"])
    }

    @Test func aliasesParseToTheSameCommand() throws {
        #expect(try Command.parse(["focus-workspace", "prev"]) == .focusWorkspace(.previous))
        #expect(try Command.parse(["move-to-workspace", "prev"]) == .moveToWorkspace(.previous))
        #expect(try Command.parse(["focus-workspace", "prev-non-empty"])
                == .focusWorkspace(.previousOccupied))
        #expect(try Command.parse(["focus-workspace", "previous-non-empty"])
                == .focusWorkspace(.previousOccupied))
        #expect(try Command.parse(["focus-monitor", "prev-wrap"]) == .focusMonitor(.previousWrapping))
        #expect(try Command.parse(["focus-monitor", "previous-wrap"]) == .focusMonitor(.previousWrapping))
    }

    @Test func togglesDefaultToToggleWhenTheArgumentIsOmitted() throws {
        #expect(try Command.parse(["fullscreen"]) == .fullscreen(.toggle))
        #expect(try Command.parse(["float"]) == .float(.toggle))
        #expect(try Command.parse(["float", "off"]) == .float(.off))
    }

    @Test func aWholeLineParsesLikeArgv() throws {
        #expect(try Command.parse(line: "focus left") == .focus(.left))
        #expect(try Command.parse(line: "  move-to-workspace   2  ")
                == .moveToWorkspace(.name(WorkspaceName("2")!)))
        #expect(try Command.parse(line: "cycle-width") == .cycleWidth)
    }

    // `exec`, whose argument owns its own whitespace

    @Test func execTakesTheRestOfTheLineVerbatim() throws {
        let script = "osascript -e 'tell application \"Ghostty\" to new window'"
        #expect(try Command.parse(line: "exec \(script)") == .exec(script))
        #expect(try Command.parse(line: "exec echo  a   b") == .exec("echo  a   b"))
        #expect(try Command.parse(line: "exec focus left") == .exec("focus left"))
    }

    @Test func execFromArgvRejoinsWhatTheShellSplit() throws {
        #expect(try Command.parse(["exec", "open", "-a", "Ghostty"]) == .exec("open -a Ghostty"))
        #expect(try Command.parse(["exec", "echo hi"]) == .exec("echo hi"))
    }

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
        // No fuzzy matching: a near-miss is an unknown verb.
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

    /// Bars run a bare `watch`, so it stays the desktop.
    @Test func aBareWatchIsTheDesktop() throws {
        #expect(try Command.parse(["watch"]) == .watch(.desktop))
        #expect(try Command.parse(["watch", "presentation"]) == .watch(.presentation))
        #expect(throws: CommandSyntaxError.badArgument(verb: "watch", value: "frames",
                                                       expected: "[desktop|presentation]")) {
            try Command.parse(["watch", "frames"])
        }
    }

    // `grow` / `shrink` arguments

    /// Points, spelled `px` because that's what people type.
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

    /// The verb carries the sign: `grow -10%` isn't a second spelling of `shrink 10%`.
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

    @Test func aWorkspaceIsNamedByItsCharacterAndOneIsTheFirstOne() throws {
        #expect(try Command.parse(["focus-workspace", "1"]) == .focusWorkspace(.name(.first)))
        #expect(try Command.parse(["focus-workspace", "0"])
                == .focusWorkspace(.name(WorkspaceName("0")!)))
        #expect(try Command.parse(["focus-workspace", "9"]) == .focusWorkspace(.name(WorkspaceName("9")!)))
        #expect(try Command.parse(["focus-workspace", "a"]) == .focusWorkspace(.name(WorkspaceName("a")!)))
        #expect(try Command.parse(["focus-workspace", "z"]) == .focusWorkspace(.name(.last)))
        for name in WorkspaceName.all {
            #expect(try Command.parse(["move-to-workspace", name.description])
                    == .moveToWorkspace(.name(name)))
        }
        for bad in ["A", "10", "-1", "1.5", "", "next-workspace", "aa", "!"] {
            #expect(throws: CommandSyntaxError.self, "accepted '\(bad)'") {
                try Command.parse(["focus-workspace", bad])
            }
        }
    }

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
        .move(.id(WindowId(12)), to: .workspace(WorkspaceName("3")!)),
        .move(.app("com.apple.Terminal"), to: .workspace(WorkspaceName("z")!)),
        .move(.app("/opt/tools/bin/rex"), to: .workspace(.first)),
    ]

    @Test func everyDebugCommandRoundTripsThroughItsWords() throws {
        for command in Self.debugs {
            #expect(try DebugCommand.parse(command.words) == command,
                    "round-trip changed \(command) (spelled '\(command.words.joined(separator: " "))')")
        }
    }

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

    @Test func aDebugMoveReadsANumberAsAWindowAndAnythingElseAsAnApp() throws {
        #expect(try DebugCommand.parse(["move", "7", "2"]) == .move(.id(WindowId(7)), to: .workspace(WorkspaceName("2")!)))
        #expect(try DebugCommand.parse(["move", "com.apple.Safari", "a"])
                == .move(.app("com.apple.Safari"), to: .workspace(WorkspaceName("a")!)))
    }

    @Test func aDrawerIsNamedInOneWord() throws {
        #expect(try Command.parse(["toggle-drawer", "music"]) == .toggleDrawer("music"))
        #expect(throws: CommandSyntaxError.badArgument(verb: "toggle-drawer", value: "two words",
                                                       expected: "<name>")) {
            try Command.parse(["toggle-drawer", "two words"])
        }
        #expect(throws: CommandSyntaxError.self) { try Command.parse(["move-into-drawer"]) }
    }

    @Test func aDebugMoveNamesADrawerOnlyWithItsPrefix() throws {
        #expect(try DebugCommand.parse(["move", "com.spotify.client", "drawer:music"])
                == .move(.app("com.spotify.client"), to: .drawer("music")))
        #expect(Command.debug(.move(.id(WindowId(4)), to: .drawer("music"))).words
                == ["debug", "move", "4", "drawer:music"])
        #expect(throws: CommandSyntaxError.self) { try DebugCommand.parse(["move", "4", "drawer:"]) }
    }

    @Test func aDebugMoveSaysWhichWayItWasWrong() throws {
        let grammar = "<window-id|bundle-id> <0-9|a-z|drawer:NAME>"
        #expect(throws: CommandSyntaxError.missingArgument(verb: "debug move", expected: grammar)) {
            try DebugCommand.parse(["move", "7"])
        }
        #expect(throws: CommandSyntaxError.badArgument(verb: "debug move", value: "next",
                                                       expected: "<0-9|a-z|drawer:NAME>")) {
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
