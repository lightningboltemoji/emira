import Foundation
import Testing
import EmiraCore
@testable import EmiraConfig

// Two properties carry this file: a document read and written back is the same bytes, and a document
// read for its values and for its spans is the same reading. The corpus is chosen for the ways a file
// can be shaped rather than for the settings it sets.

@Suite struct ConfigDocumentTests {

    /// One fixture, named so a failure says which shape broke.
    struct File: Sendable, CustomStringConvertible {
        let name: String
        let text: String
        var description: String { name }
    }

    /// A real config file, verbatim: a base gap with one per-side override, a `[keys]` table with
    /// blank lines grouping it, and an `exec` line whose quoting is its own hazard.
    static let real = #"""
    [layout]
    column-gap = 20
    window-gap = 20
    outer-gap = 20
    outer-gap-top = 8

    [focus]
    system-events = "on-screen"

    [animation]
    window = "crop"
    cover = "immediate"

    [keys]
    alt-1 = "focus-workspace 1"
    alt-2 = "focus-workspace 2"
    alt-3 = "focus-workspace 3"
    alt-4 = "focus-workspace 4"
    alt-5 = "focus-workspace 5"
    alt-q = "focus-workspace q"
    alt-w = "focus-workspace w"
    alt-e = "focus-workspace e"
    alt-r = "focus-workspace r"
    alt-t = "focus-workspace t"

    alt-shift-1 = "move-to-workspace-and-focus 1"
    alt-shift-2 = "move-to-workspace-and-focus 2"
    alt-shift-3 = "move-to-workspace-and-focus 3"
    alt-shift-4 = "move-to-workspace-and-focus 4"
    alt-shift-5 = "move-to-workspace-and-focus 5"
    alt-shift-q = "move-to-workspace-and-focus q"
    alt-shift-w = "move-to-workspace-and-focus w"
    alt-shift-e = "move-to-workspace-and-focus e"
    alt-shift-r = "move-to-workspace-and-focus r"
    alt-shift-t = "move-to-workspace-and-focus t"

    alt-h = "focus left"
    alt-j = "focus down"
    alt-k = "focus up"
    alt-l = "focus right"
    alt-f = "fullscreen"
    alt-shift-f = "float toggle"

    alt-shift-h = "move-window left"
    alt-shift-j = "move-window down"
    alt-shift-k = "move-window up"
    alt-shift-l = "move-window right"

    alt-shift-leftbracket = "consume-or-expel left"
    alt-shift-rightbracket = "consume-or-expel right"
    alt-equal = "grow 10%"
    alt-minus = "shrink 10%"

    alt-space = "exec osascript -e 'tell application \"Ghostty\" to new window'"

    """#

    /// CRLF, which Swift reads as one grapheme per break — so a writer spelling `\n` would leave the
    /// file with two kinds of line ending.
    static let crlf = "[layout]\r\ncolumn-gap = 8\r\nwindow-gap = 4\r\n\r\n[focus]\r\n"
                    + "system-events = \"ignore\"\r\n"

    /// No terminator on the last line: its span ends where the text does, with nothing to take out.
    static let noTrailingNewline = "[layout]\ncolumn-gap = 8\nwindow-gap = 4"

    /// Comments after values. Each describes the line it sits on, which decides what `remove` does
    /// with it, and none of them is at a column the writer is allowed to have an opinion about.
    static let trailingComments = """
    # how wide the strip breathes
    [layout]      # points throughout
    column-gap = 8    # between columns
    window-gap = 4    # within one
    center-focused-column = true
    """

    /// `[[window-rules]]` — the repeating table, whose elements flatten under a positional index.
    static let windowRules = #"""
    [[window-rules]]
    app-id = "com.tinyspeck.slackmacgap"
    workspace = "3"

    [[window-rules]]
    app-id-regex = '^com\.apple\.'
    float = true
    """#

    /// `'literal strings'`, the notation a regex is written in.
    static let literalStrings = #"""
    [[window-rules]]
    title-regex = 'Huddle \d+'
    workspace = "z"
    """#

    /// `[[display]]` — `[layout]`'s own keys again, under a repeating table of their own.
    static let displays = #"""
    [layout]
    column-gap = 20
    outer-gap = 20

    [[display]]
    name = "Built-in Retina Display"
    column-gap = 8
    outer-gap = 8
    """#

    /// A sub-table written as dotted keys under its parent's header, which no `[header]` may then name.
    static let dotted = """
    [animation]
    cover = "immediate"
    scroll.stiffness = 400
    """

    /// A sub-table written inline, which opens and closes on its one line.
    static let inline = """
    [animation]
    scroll = { stiffness = 400 }
    """

    static let corpus: [File] = [
        File(name: "Tanner's own file", text: real),
        File(name: "CRLF", text: crlf),
        File(name: "no trailing newline", text: noTrailingNewline),
        File(name: "trailing comments", text: trailingComments),
        File(name: "window rules", text: windowRules),
        File(name: "displays", text: displays),
        File(name: "literal strings", text: literalStrings),
        File(name: "dotted keys", text: dotted),
        File(name: "inline table", text: inline),
        File(name: "empty", text: ""),
        File(name: "nothing but a comment", text: "# not a setting in sight\n"),
    ]

    static func changedLines(_ before: String, _ after: String) -> [String] {
        let old = before.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
        let new = after.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
        guard old.count == new.count else {
            return ["\(old.count) lines became \(new.count)"]
        }
        return zip(old, new).filter { $0 != $1 }.map { String($1) }
    }

    @Test(arguments: corpus)
    func aDocumentRendersBackByteForByte(_ file: File) throws {
        #expect(try ConfigDocument(file.text).rendered == file.text)
    }

    @Test(arguments: corpus)
    func aDocumentReadsWhatConfigParseReads(_ file: File) throws {
        #expect(try ConfigDocument(file.text).config == Config.parse(file.text))
    }

    @Test(arguments: corpus)
    func aDocumentThrowsWhatConfigParseThrows(_ file: File) throws {
        let broken = file.text + "\n[layuot]\ncolumn-gap = 8\n"
        let fromParse = #expect(throws: ConfigSyntaxError.self) { _ = try Config.parse(broken) }
        let fromDocument = #expect(throws: ConfigSyntaxError.self) { _ = try ConfigDocument(broken) }
        #expect(fromDocument?.description == fromParse?.description)
    }

    @Test func settingAValueTheFileAlreadyHasMovesExactlyOneLine() throws {
        var document = try ConfigDocument(Self.real)
        try document.set("layout.column-gap", to: .number(12))
        #expect(Self.changedLines(Self.real, document.rendered) == ["column-gap = 12"])
        #expect(document.config.columnGap == 12)
    }

    @Test func aBaseGapAndItsPerSideOverrideAreEditedIndependently() throws {
        var document = try ConfigDocument(Self.real)
        try document.set("layout.outer-gap", to: .number(30))
        #expect(Self.changedLines(Self.real, document.rendered) == ["outer-gap = 30"])
        #expect(document.config.outerGaps == EdgeInsets(top: 8, left: 30, bottom: 30, right: 30))

        try document.set("layout.outer-gap-top", to: .number(4))
        #expect(document.config.outerGaps == EdgeInsets(top: 4, left: 30, bottom: 30, right: 30))
    }

    @Test func aNewKeyJoinsTheEndOfItsTablesRunOfKeys() throws {
        var document = try ConfigDocument(Self.real)
        try document.set("layout.center-focused-column", to: .bool(true))
        #expect(document.rendered.contains("outer-gap-top = 8\ncenter-focused-column = true\n\n[focus]"))
        #expect(document.config.centerFocusedColumn)
    }

    @Test func aNewKeyGoesBeforeTheCommentThatIntroducesTheNextTable() throws {
        var document = try ConfigDocument("""
        [layout]
        column-gap = 8

        # what the strip does when focus moves
        [focus]
        system-events = "ignore"
        """)
        try document.set("layout.window-gap", to: .number(4))
        #expect(document.rendered == """
        [layout]
        column-gap = 8
        window-gap = 4

        # what the strip does when focus moves
        [focus]
        system-events = "ignore"
        """)
    }

    @Test func aKeyWhoseTableHasNoHeaderGetsOne() throws {
        var document = try ConfigDocument("[layout]\ncolumn-gap = 8\n")
        try document.set("animation.scroll.stiffness", to: .number(400))
        #expect(document.rendered == "[layout]\ncolumn-gap = 8\n\n[animation.scroll]\nstiffness = 400\n")
        #expect(document.config.scrollSpring.stiffness == 400)
    }

    @Test func aKeyInAnEmptyTableGoesRightUnderItsHeader() throws {
        var document = try ConfigDocument("[animation]\n\n[layout]\ncolumn-gap = 8\n")
        try document.set("animation.cover", to: .string("immediate"))
        #expect(document.rendered == "[animation]\ncover = \"immediate\"\n\n[layout]\ncolumn-gap = 8\n")
        #expect(document.config.coverMode == .immediate)
    }

    @Test func aKeyInATableMadeByDottedKeysIsWrittenDottedUnderTheHeader() throws {
        var document = try ConfigDocument(Self.dotted + "\n")
        try document.set("animation.scroll.damping-ratio", to: .number(0.9))
        #expect(document.rendered == """
        [animation]
        cover = "immediate"
        scroll.stiffness = 400
        scroll.damping-ratio = 0.9

        """)
        #expect(document.config.scrollSpring.stiffness == 400)
        #expect(document.config.scrollSpring.dampingRatio == 0.9)
    }

    @Test func aKeyInATopLevelDottedTableJoinsTheTopLevelKeys() throws {
        var document = try ConfigDocument("animation.scroll.stiffness = 400\n\n[layout]\ncolumn-gap = 8\n")
        try document.set("animation.scroll.damping-ratio", to: .number(0.9))
        #expect(document.rendered == """
        animation.scroll.stiffness = 400
        animation.scroll.damping-ratio = 0.9

        [layout]
        column-gap = 8

        """)
        #expect(document.config.scrollSpring.stiffness == 400)
        #expect(document.config.scrollSpring.dampingRatio == 0.9)
    }

    @Test func aNewSubtableIsHeadedBesideItsParent() throws {
        var document = try ConfigDocument("[animation]\ncover = \"immediate\"\n\n[layout]\ncolumn-gap = 8\n")
        try document.set("animation.scroll.stiffness", to: .number(400))
        #expect(document.rendered == """
        [animation]
        cover = "immediate"

        [animation.scroll]
        stiffness = 400

        [layout]
        column-gap = 8

        """)
    }

    @Test func aNewSubtableFollowsItsParentsOtherSubtables() throws {
        var document = try ConfigDocument("""
        [animation]
        cover = "immediate"

        [animation.scroll]
        stiffness = 400

        [layout]
        column-gap = 8

        """)
        try document.set("animation.resize.stiffness", to: .number(300))
        #expect(document.rendered == """
        [animation]
        cover = "immediate"

        [animation.scroll]
        stiffness = 400

        [animation.resize]
        stiffness = 300

        [layout]
        column-gap = 8

        """)
    }

    @Test func aValueInAnInlineTableIsReplacedInPlace() throws {
        var document = try ConfigDocument(Self.inline)
        try document.set("animation.scroll.stiffness", to: .number(500))
        #expect(document.rendered == "[animation]\nscroll = { stiffness = 500 }")
        #expect(document.config.scrollSpring.stiffness == 500)
    }

    @Test func anInlineTableRefusesAKeyAddedOrRemoved() throws {
        var document = try ConfigDocument(Self.inline)
        let added = #expect(throws: ConfigSyntaxError.self) {
            try document.set("animation.scroll.damping-ratio", to: .number(0.9))
        }
        #expect(added?.description == "line 2: 'animation.scroll.damping-ratio' is in an inline table, "
                + "which can't be edited here — write that table under a [header] of its own first")
        #expect(throws: ConfigSyntaxError.self) { try document.remove("animation.scroll.stiffness") }
        #expect(document.rendered == Self.inline)
    }

    @Test func aFileWithNoTableAtAllGetsOneAppended() throws {
        var document = try ConfigDocument("# my window manager\n")
        try document.set("layout.column-gap", to: .number(8))
        #expect(document.rendered == "# my window manager\n\n[layout]\ncolumn-gap = 8\n")
    }

    @Test func anEmptyFileBecomesJustTheTableAndTheKey() throws {
        var document = try ConfigDocument("")
        try document.set("layout.column-gap", to: .number(8))
        #expect(document.rendered == "[layout]\ncolumn-gap = 8\n")
    }

    @Test func aCRLFFileKeepsItsLineEndingsThroughAnEdit() throws {
        var document = try ConfigDocument(Self.crlf)
        try document.set("layout.column-gap", to: .number(12))
        try document.set("layout.center-focused-column", to: .bool(true))
        #expect(document.rendered == "[layout]\r\ncolumn-gap = 12\r\nwindow-gap = 4\r\n"
                                   + "center-focused-column = true\r\n\r\n[focus]\r\n"
                                   + "system-events = \"ignore\"\r\n")
        #expect(!document.rendered.contains("\n\n"))
    }

    @Test func theSameChangeWrittenTwiceWritesTheSameFile() throws {
        var once = try ConfigDocument(Self.real)
        try once.set("layout.center-focused-column", to: .bool(true))

        var twice = try ConfigDocument(Self.real)
        try twice.set("layout.center-focused-column", to: .bool(true))
        #expect(once.rendered == twice.rendered)

        var again = try ConfigDocument(once.rendered)
        try again.set("layout.center-focused-column", to: .bool(true))
        #expect(again.rendered == once.rendered)
    }

    @Test func aFileOfRulesIsUntouchedByAnEditElsewhereInIt() throws {
        var document = try ConfigDocument(Self.windowRules)
        try document.set("layout.column-gap", to: .number(6))
        #expect(document.rendered == Self.windowRules + "\n\n[layout]\ncolumn-gap = 6\n")
        #expect(document.config.windowRules.count == 2)
    }

    @Test func aLayoutKeyIsEditedWhereLayoutWritesItNotWhereADisplayDoes() throws {
        var document = try ConfigDocument(Self.displays)
        try document.set("layout.column-gap", to: .number(12))
        #expect(Self.changedLines(Self.displays, document.rendered) == ["column-gap = 12"])
        #expect(document.config.columnGap == 12)
        #expect(document.config.displays.first?.columnGap == 8)
    }

    @Test func anEditTheSchemaRefusesDoesNotLand() throws {
        var document = try ConfigDocument(Self.real)

        let outOfRange = #expect(throws: ConfigSyntaxError.self) {
            try document.set("layout.column-gap", to: .number(-1))
        }
        #expect(outOfRange?.description == "line 2: 'layout.column-gap' must be at least 0")

        let misspelled = #expect(throws: ConfigSyntaxError.self) {
            try document.set("layout.colum-gap", to: .number(8))
        }
        #expect(misspelled?.description == "line 6: unknown setting 'layout.colum-gap'")

        #expect(document.rendered == Self.real)
        #expect(document.config.columnGap == 20)
    }

    @Test func removingAKeyTheFileDoesNotSetIsANoOp() throws {
        var document = try ConfigDocument(Self.real)
        try document.remove("layout.center-focused-column")
        #expect(document.rendered == Self.real)
    }

    @Test func removingAKeyLeavesNoBlankLineWhereItWas() throws {
        var document = try ConfigDocument(Self.real)
        try document.remove("layout.window-gap")
        #expect(document.rendered.contains("column-gap = 20\nouter-gap = 20\n"))
        #expect(!document.rendered.contains("\n\n\n"))
        #expect(document.config.windowGap == Config().windowGap)
    }

    /// A comment on a value line describes that value, so it goes when the value goes — the
    /// alternative is a sentence left explaining a setting the file no longer has.
    @Test func removingAKeyTakesItsTrailingCommentWithIt() throws {
        var document = try ConfigDocument(Self.trailingComments)
        try document.remove("layout.window-gap")
        #expect(document.rendered == """
        # how wide the strip breathes
        [layout]      # points throughout
        column-gap = 8    # between columns
        center-focused-column = true
        """)
    }

    /// The last line of a file that doesn't end in a terminator has none of its own to take, so it
    /// takes the one in front of it instead.
    @Test func removingTheLastLineOfAFileThatDoesNotEndInATerminator() throws {
        var document = try ConfigDocument(Self.noTrailingNewline)
        try document.remove("layout.window-gap")
        #expect(document.rendered == "[layout]\ncolumn-gap = 8")
    }

    @Test func valuesAreSpelledTheWayTheFileWritesThem() {
        #expect(TOMLValue.bool(false).spelled == "false")
        #expect(TOMLValue.number(8).spelled == "8")            // never `8.0`
        #expect(TOMLValue.number(-3).spelled == "-3")
        #expect(TOMLValue.number(0.5).spelled == "0.5")
        #expect(TOMLValue.string("focus left").spelled == #""focus left""#)
        #expect(TOMLValue.string("a\"b\\c\td").spelled == #""a\"b\\c\td""#)
        #expect(TOMLValue.literalString(#"^com\.apple\."#).spelled == #"'^com\.apple\.'"#)
        #expect(TOMLValue.array([.number(1), .number(0.5)]).spelled == "[1, 0.5]")
        #expect(TOMLValue.array([]).spelled == "[]")
    }

    /// A literal string has no escape for its own quote, so text carrying one is written the other way
    /// rather than written unreadably.
    @Test func aLiteralStringThatCannotHoldItsTextIsWrittenAsABasicOne() {
        #expect(TOMLValue.literalString("it's").spelled == #""it's""#)
        #expect(TOMLValue.literalString("two\nlines").spelled == #""two\nlines""#)
    }

    @Test func everySpellingReadsBackAsTheValueItSpelled() throws {
        let values: [TOMLValue] = [
            .bool(true), .bool(false),
            .number(8), .number(-3), .number(0.5), .number(1e9),
            .string("focus left"), .string("a\"b\\c\td"), .string("a\r\nb"), .string(""),
            .string("exec osascript -e 'tell application \"Ghostty\" to new window'"),
            .literalString(#"^com\.apple\."#), .literalString("it's"),
            .array([.number(1), .string("x")]), .array([]),
        ]
        for value in values {
            let table = try TOMLTable.parse("key = " + value.spelled + "\n")
            let read = table.value(at: "key")
            #expect(read?.spelled == value.spelled, "\(value.spelled)")
        }
    }

    /// Every chord `KeyChord` accepts is bare, so this is the grammar covering itself rather than a
    /// case `[keys]` can reach.
    @Test func aKeyIsSpelledBareOrQuotedAsTheCharsetDemands() {
        #expect(TOMLTable.spell(key: "column-gap") == "column-gap")
        #expect(TOMLTable.spell(key: "alt_1") == "alt_1")
        #expect(TOMLTable.spell(key: "#") == "\"#\"")
        #expect(TOMLTable.spell(key: "a b") == "\"a b\"")
        #expect(TOMLTable.spell(key: "") == "\"\"")
    }

    @Test func aNewBindingJoinsTheKeysTable() throws {
        var document = try ConfigDocument(Self.real)
        let bound = try Config.parse(Self.real).keys.count
        try document.set("keys.alt-p", to: .string("exec osascript -e 'say \"hi\"'"))
        #expect(document.rendered == Self.real + #"alt-p = "exec osascript -e 'say \"hi\"'""# + "\n")
        #expect(document.config.keys.count == bound + 1)
    }

    // Renaming, which `remove` + `set` gets wrong twice over: a refused second half deletes the binding,
    // and the insert moves the line to the end of the table.

    @Test func aRenameHoldsItsPlaceInTheTable() throws {
        var document = try ConfigDocument(Self.real)
        let before = document.rendered.split(separator: "\n", omittingEmptySubsequences: false)
        let line = try #require(before.firstIndex { $0.hasPrefix("alt-3 = ") })

        try document.rename("keys.alt-3", to: "keys.cmd-alt-3")

        let after = document.rendered.split(separator: "\n", omittingEmptySubsequences: false)
        #expect(after.count == before.count, "a rename changed the file's line count")
        #expect(after[line] == "cmd-alt-3 = \"focus-workspace 3\"")
        for (index, pair) in zip(before, after).enumerated() where index != line {
            #expect(pair.0 == pair.1, "line \(index + 1) moved")
        }
    }

    @Test func aRenameKeepsTheValueSpacingAndTrailingComment() throws {
        var document = try ConfigDocument("""
        [keys]
        alt-h   =   "focus left"   # the one I actually use
        alt-l = "focus right"
        """)
        try document.rename("keys.alt-h", to: "keys.ctrl-alt-h")
        #expect(document.rendered == """
        [keys]
        ctrl-alt-h   =   "focus left"   # the one I actually use
        alt-l = "focus right"
        """)
        #expect(document.config.keys.first?.chord.description == "ctrl-alt-h")
    }

    @Test func aRenameOntoAnExistingKeyIsRefusedAndChangesNothing() throws {
        var document = try ConfigDocument("""
        [keys]
        alt-h = "focus left"
        alt-l = "focus right"
        """)
        let before = document.rendered
        #expect(throws: ConfigSyntaxError.self) { try document.rename("keys.alt-h", to: "keys.alt-l") }
        #expect(document.rendered == before, "a refused rename landed")
        #expect(document.config.keys.count == 2)
    }

    @Test func aRenameToAnIllegalChordIsRefused() throws {
        var document = try ConfigDocument("[keys]\nalt-h = \"focus left\"\n")
        let before = document.rendered
        #expect(throws: ConfigSyntaxError.self) { try document.rename("keys.alt-h", to: "keys.fn-left") }
        #expect(document.rendered == before)
    }

    /// Moving a line to another table is a different edit, with a different answer about the comment
    /// above it.
    @Test func aRenameIntoAnotherTableIsRefused() throws {
        var document = try ConfigDocument("[keys]\nalt-h = \"focus left\"\n")
        let before = document.rendered
        let error = try #require(throws: ConfigSyntaxError.self) {
            try document.rename("keys.alt-h", to: "layout.column-gap")
        }
        #expect(error.message.contains("another table"))
        #expect(document.rendered == before)
    }

    @Test func renamingAKeyTheFileDoesNotSetIsANoOp() throws {
        var document = try ConfigDocument(Self.real)
        let before = document.rendered
        try document.rename("keys.cmd-f19", to: "keys.cmd-f20")
        #expect(document.rendered == before)
    }

    @Test func aRenameAndItsInverseIsTheFileItStartedAs() throws {
        for file in Self.corpus {
            var document = try ConfigDocument(file.text)
            guard document.config.keys.count > 0 else { continue }
            let chord = try #require(document.config.keys.first?.chord.description)
            try document.rename("keys.\(chord)", to: "keys.ctrl-shift-f19")
            #expect(document.rendered != file.text, "\(file): the rename did nothing")
            try document.rename("keys.ctrl-shift-f19", to: "keys.\(chord)")
            #expect(document.rendered == file.text, "\(file): a rename round trip lost bytes")
        }
    }

    /// The splice covers the quoting, so the new name is spelled as the charset demands.
    @Test func aQuotedKeyIsRenamedWithItsQuoting() throws {
        var document = try ConfigDocument("[keys]\n\"alt-h\" = \"focus left\"\n")
        try document.rename("keys.alt-h", to: "keys.alt-j")
        #expect(document.rendered == "[keys]\nalt-j = \"focus left\"\n")
    }
}
