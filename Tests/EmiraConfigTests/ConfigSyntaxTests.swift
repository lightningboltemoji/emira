import Foundation
import Testing
import EmiraMotion
import EmiraCore
@testable import EmiraConfig

// Two layers, tested separately because they fail differently: `TOMLTable` (the grammar: is this a
// line?) and `Config.parse` (the schema: is this a setting, and is that a legal value for it?).

@Suite struct ConfigSyntaxTests {

    static func parse(_ text: String, sourceLocation: SourceLocation = #_sourceLocation) throws -> Config {
        do {
            return try Config.parse(text)
        } catch let error as ConfigSyntaxError {
            Issue.record("unexpected diagnostic: \(error)", sourceLocation: sourceLocation)
            throw error
        }
    }

    static func diagnostic(_ text: String) -> ConfigSyntaxError? {
        do {
            _ = try Config.parse(text)
            return nil
        } catch let error as ConfigSyntaxError {
            return error
        } catch {
            return nil
        }
    }

    @Test func anEmptyFileIsTheDefaultConfig() throws {
        #expect(try Self.parse("") == Config())
    }

    @Test func aFileOfNothingButCommentsAndBlankLinesIsAlsoTheDefault() throws {
        let text = """
        # emira config

           # indented comment

        """
        #expect(try Self.parse(text) == Config())
    }

    @Test func anAbsentKeyKeepsItsDefault() throws {
        let config = try Self.parse("[layout]\ncolumn-gap = 12\n")
        #expect(config.columnGap == 12)
        #expect(config.windowGap == Config().windowGap)
        #expect(config.widthPresets == Config().widthPresets)
        #expect(config.spring == Config().spring)
    }

    // Every key in the schema

    @Test func theWholeSchemaReadsBack() throws {
        let text = """
        [layout]
        column-gap = 8
        window-gap = 4
        outer-gap = 16
        outer-gap-left = 24
        width-presets = [0.25, 0.5, 900]
        center-focused-column = true

        [animation]
        cover = "off"
        hold-timeout = 2.5

        [animation.spring]
        stiffness = 400
        damping-ratio = 0.8
        """
        let config = try Self.parse(text)
        #expect(config.columnGap == 8)
        #expect(config.windowGap == 4)
        #expect(config.outerGaps == EdgeInsets(top: 16, left: 24, bottom: 16, right: 16))
        #expect(config.centerFocusedColumn)
        #expect(config.coverMode == .off)
        #expect(config.holdTimeout == 2.5)
        #expect(config.spring.stiffness == 400)
        #expect(abs(config.spring.dampingRatio - 0.8) < 1e-9)
    }

    @Test func aWidthOfOneOrLessIsAProportionAndAnythingLargerIsPoints() throws {
        let config = try Self.parse("[layout]\nwidth-presets = [0.25, 1.0, 900]\n")
        #expect(config.widthPresets.presets == [.proportion(0.25), .proportion(1.0), .fixed(900)])
    }

    @Test func heightPresetsParseLikeWidthsAndAreIndependentOfThem() throws {
        let config = try Self.parse("[layout]\nheight-presets = [0.25, 400]\n")
        #expect(config.heightPresets.presets == [.proportion(0.25), .fixed(400)])
        #expect(config.widthPresets == Config().widthPresets)
        #expect(Config().heightPresets == .defaultHeights)
    }

    @Test func everyMotionTravelsOnTheOneSpring() throws {
        #expect(Config().spring == .smooth)
        let stiffened = try Self.parse("[animation.spring]\nstiffness = 1500\ndamping-ratio = 0.9\n")
        #expect(stiffened.spring.stiffness == 1500)
        #expect(abs(stiffened.spring.dampingRatio - 0.9) < 1e-9)
        #expect(stiffened.glideSpring == Config().glideSpring)
    }

    @Test func eachMotionHasAStyleOfItsOwn() throws {
        #expect(Config().windowStyle == .slide)
        #expect(Config().workspaceStyle == .slide)
        #expect(Config().drawerStyle == .slide)

        let config = try Self.parse("""
        [animation.window]
        style = "slide-pinch"

        [animation.workspace]
        style = "snap"

        [animation.drawer]
        style = "snap"
        """)
        #expect(config.windowStyle == .slidePinch)
        #expect(config.workspaceStyle == .snap)
        #expect(config.drawerStyle == .snap)

        // A style is a whole look, so a pinch is a style of the motions that can pinch and no other.
        #expect(Self.diagnostic("[animation.drawer]\nstyle = \"pinch\"\n")
                == .badValue(line: 2, key: "animation.drawer.style",
                             message: "must be \"slide\" or \"snap\", not \"pinch\""))
        #expect(Self.diagnostic("[animation.window]\nstyle = \"pinch\"\n")
                == .badValue(line: 2, key: "animation.window.style",
                             message: "must be \"slide\" or \"slide-pinch\" or \"snap\", not \"pinch\""))
    }

    @Test func eachPinchReadsItsOwnTable() throws {
        #expect(Config().windowPinch == WindowPinch(depth: 80, dampingRatio: 0.62))
        #expect(Config().workspacePinch == WorkspacePinch(depth: 80, dampingRatio: 0.62, duration: 0.55,
                                                          overlap: 1))
        let config = try Self.parse("""
        [animation.window.pinch]
        depth = 40
        damping-ratio = 0.9

        [animation.workspace.pinch]
        depth = 120
        damping-ratio = 0.5
        duration = 0.8
        overlap = 0.5
        """)
        #expect(config.windowPinch == WindowPinch(depth: 40, dampingRatio: 0.9))
        #expect(config.workspacePinch == WorkspacePinch(depth: 120, dampingRatio: 0.5, duration: 0.8,
                                                        overlap: 0.5))
        // Only the workspace's pinch is timed by a duration: the window's follows the spring.
        #expect(Self.diagnostic("[animation.window.pinch]\nduration = 0.5\n")
                == .unknownKey(line: 2, key: "animation.window.pinch.duration"))
    }

    /// A pinch table under a style that doesn't pinch is kept, as a guide's settings are while it's off.
    @Test func aPinchTableUnderAStyleThatDoesNotPinchIsRead() throws {
        let config = try Self.parse("""
        [animation.window]
        style = "slide"

        [animation.window.pinch]
        depth = 40
        """)
        #expect(config.windowPinch.depth == 40)
        #expect(!config.pinches(.window))
    }

    @Test func snapAllAndNoCoverAreDifferentThings() throws {
        let snapped = try Self.parse("[animation]\nsnap-all = true\n")
        #expect(snapped.snapAll)
        #expect(snapped.coverMode.covers)
        #expect(Trip.allCases.allSatisfy { !snapped.animates($0) && !snapped.pinches($0) })

        let uncovered = try Self.parse("[animation]\ncover = \"off\"\n")
        #expect(!uncovered.snapAll)
        #expect(!uncovered.coverMode.covers)
        #expect(!uncovered.coverMode.standsIn)
        // The resolver is the styles' alone: the focus ring travels without a cover.
        #expect(uncovered.animates(.window))
    }

    @Test func theResolverAsksEachTripItsOwnStyle() {
        let config = Config(windowStyle: .slidePinch, workspaceStyle: .snap, drawerStyle: .slide)
        #expect(config.animates(.window) && config.pinches(.window))
        #expect(!config.animates(.workspace) && !config.pinches(.workspace))
        #expect(config.animates(.drawer) && !config.pinches(.drawer))
        #expect(Config(workspaceStyle: .pinch).pinches(.workspace))
        #expect(!Config(windowStyle: .slide).pinches(.window))
    }

    @Test func theTrackpadKeysReadBackWhatTheyPrint() throws {
        #expect(Config().trackpadScroll == .off)
        for word in TrackpadScrollMode.allCases {
            let config = try Self.parse("[trackpad]\nscroll = \"\(word.rawValue)\"\n")
            #expect(config.trackpadScroll == word)
        }
        #expect(Self.diagnostic("[trackpad]\nscroll = \"sideways\"\n")
                == .badValue(line: 2, key: "trackpad.scroll",
                             message: "must be \"off\" or \"magnet\" or \"free\", not \"sideways\""))

        #expect(Config().trackpadScrollDirection == .standard)
        for word in TrackpadScrollDirection.allCases {
            let config = try Self.parse("[trackpad]\nscroll-direction = \"\(word.rawValue)\"\n")
            #expect(config.trackpadScrollDirection == word)
            #expect(config.trackpadScroll == .off)
        }
    }

    @Test func thePointerKeysReadBack() throws {
        let config = try Self.parse("""
        [pointer]
        hide = true
        follows-focus = "force"

        [focus]
        follows-pointer = true
        """)
        #expect(config.hidesPointer)
        #expect(config.pointerFollowsFocus == .force)
        #expect(config.focusFollowsPointer)
    }

    @Test func theGlideSpringIsAnOrdinarySpringTableAtASolvedDefault() throws {
        #expect(Config().glideSpring.stiffness == 100)
        #expect(abs(Config().glideSpring.naturalFrequency - 10) < 1e-9)
        #expect(abs(Config().glideSpring.dampingRatio - 1) < 1e-9)

        let glided = try Self.parse("[trackpad.glide]\nstiffness = 225\ndamping-ratio = 1.0\n")
        #expect(glided.glideSpring.stiffness == 225)
        #expect(glided.spring == Config().spring)
    }

    @Test func theMotionBlurIsAShutterAndAnAttack() throws {
        #expect(Config().motionBlur == MotionBlur(shutter: 0.5, attack: 0.05))

        let smeared = try Self.parse("[animation]\nmotion-blur = 1\nmotion-blur-attack = 0.1\n")
        #expect(smeared.motionBlur == MotionBlur(shutter: 1, attack: 0.1))
        #expect(smeared.spring == Config().spring)

        let off = try Self.parse("[animation]\nmotion-blur = 0\n")
        #expect(off.motionBlur == MotionBlur(shutter: 0, attack: 0.05))

        #expect(Self.diagnostic("[animation]\nmotion-blur = -0.5\n")
                == .badValue(line: 2, key: "animation.motion-blur", message: "must be at least 0"))
        #expect(Self.diagnostic("[animation]\nmotion-blur-attack = -1\n")
                == .badValue(line: 2, key: "animation.motion-blur-attack", message: "must be at least 0"))
    }

    @Test func aMisspelledAnimationTableIsRefused() {
        #expect(Self.diagnostic("[animation.sprung]\nstiffness = 1500\n")
                == .unknownKey(line: 1, key: "animation.sprung"))
    }

    /// A file that stiffens the spring must not fall off to `ζ = 0`, an undamped spring that never
    /// settles.
    @Test func aPartialSpringKeepsTheOtherConstant() throws {
        let config = try Self.parse("[animation.spring]\nstiffness = 200\n")
        #expect(config.spring.stiffness == 200)
        #expect(abs(config.spring.dampingRatio - Config().spring.dampingRatio) < 1e-9)
    }

    /// The reason the file spells a spring as `stiffness` + `damping-ratio` rather than as a response
    /// time: published constants in those terms are copyable verbatim.
    @Test func documentedConstantsProduceTheDefaultSpring() throws {
        let config = try Self.parse("[animation.spring]\nstiffness = 800\ndamping-ratio = 1.0\n")
        #expect(abs(config.spring.stiffness - SpringParams.smooth.stiffness) < 1e-9)
        #expect(abs(config.spring.damping - SpringParams.smooth.damping) < 1e-9)
    }

    // Typos are refused, and the diagnostic names the line

    @Test func anUnknownKeyIsRefusedWithItsLine() {
        let text = """
        [layout]
        column-gap = 8
        colum-gap = 4
        """
        #expect(Self.diagnostic(text) == .unknownKey(line: 3, key: "layout.colum-gap"))
    }

    /// The case leftover-key detection alone would miss: a misspelled table with nothing under it
    /// contributes no keys, so the header itself has to be accounted for.
    @Test func anUnknownTableIsRefusedEvenWhenItIsEmpty() {
        #expect(Self.diagnostic("[layuot]\n") == .unknownKey(line: 1, key: "layuot"))
    }

    @Test func aKeyInTheWrongTableIsUnknown() {
        #expect(Self.diagnostic("[animation]\ncolumn-gap = 8\n")
                == .unknownKey(line: 2, key: "animation.column-gap"))
    }

    @Test func theFirstMistakeIsTheOneReported() {
        let text = """
        [layout]
        wrong-one = 1
        wrong-two = 2
        """
        #expect(Self.diagnostic(text)?.line == 2)
    }

    @Test func aDuplicateKeyIsRefusedRatherThanLastWins() {
        let text = """
        [layout]
        column-gap = 8
        column-gap = 12
        """
        #expect(Self.diagnostic(text) == .duplicateKey(line: 3, key: "layout.column-gap"))
    }

    // Values are validated, not merely read

    @Test func aValueOfTheWrongKindIsRefused() {
        #expect(Self.diagnostic("[layout]\ncolumn-gap = \"8\"\n")
                == .badValue(line: 2, key: "layout.column-gap",
                             message: "must be a number, not a string"))
        #expect(Self.diagnostic("[layout]\ncenter-focused-column = 1\n")
                == .badValue(line: 2, key: "layout.center-focused-column",
                             message: "must be true or false, not a number"))
    }

    @Test func aNegativeGapIsRefused() {
        #expect(Self.diagnostic("[layout]\ncolumn-gap = -4\n")
                == .badValue(line: 2, key: "layout.column-gap", message: "must be at least 0"))
    }

    @Test func aZeroStiffnessSpringIsRefused() {
        // ζ = 0 is legal (an undamped spring is a choice); k = 0 is not a spring at all.
        #expect(Self.diagnostic("[animation.spring]\nstiffness = 0\n")
                == .badValue(line: 2, key: "animation.spring.stiffness",
                             message: "must be greater than 0"))
        #expect(Self.diagnostic("[animation.spring]\ndamping-ratio = 0\n") == nil)
    }

    @Test func aZeroHoldTimeoutIsRefused() {
        #expect(Self.diagnostic("[animation]\nhold-timeout = 0\n")
                == .badValue(line: 2, key: "animation.hold-timeout",
                             message: "must be greater than 0"))
    }

    @Test func anEmptyWidthCycleIsRefused() {
        // `PresetCycle` answers full-width for an empty cycle, but that is a safety net, not a spec.
        #expect(Self.diagnostic("[layout]\nwidth-presets = []\n")
                == .badValue(line: 2, key: "layout.width-presets",
                             message: "must list at least one width"))
    }

    @Test func aNonPositiveWidthIsRefused() {
        #expect(Self.diagnostic("[layout]\nwidth-presets = [0.5, 0]\n")
                == .badValue(line: 2, key: "layout.width-presets",
                             message: "must be greater than 0"))
    }

    @Test func aWidthCycleOfTheWrongKindIsRefused() {
        #expect(Self.diagnostic("[layout]\nwidth-presets = 0.5\n")
                == .badValue(line: 2, key: "layout.width-presets",
                             message: "must be an array, not a number"))
    }

    // The grammar (TOMLTable)

    @Test func commentsAndBlanksAndTrailingCommentsAreIgnored() throws {
        let config = try Self.parse("""
        # heading comment
        [layout]   # after a header

        column-gap = 8   # points

        """)
        #expect(config.columnGap == 8)
    }

    @Test func aHashInsideAStringIsNotAComment() throws {
        let table = try TOMLTable.parse("key = \"a # b\"\n")
        #expect(table.value(at: "key")?.payload == .string("a # b"))
    }

    @Test func quotedAndDottedKeysAreRead() throws {
        let table = try TOMLTable.parse("""
        [keys]
        "cmd-alt-h" = "focus left"
        bare.dotted = 1
        """)
        #expect(table.value(at: "keys.cmd-alt-h")?.payload == .string("focus left"))
        #expect(table.value(at: "keys.bare.dotted")?.payload == .integer(1))
    }

    @Test func windowsLineEndingsAreNotASyntaxError() throws {
        let config = try Self.parse("[layout]\r\ncolumn-gap = 8\r\n")
        #expect(config.columnGap == 8)
    }

    @Test func escapesInStringsAreRead() throws {
        let table = try TOMLTable.parse(#"key = "a\"b\\c\td""#)
        #expect(table.value(at: "key")?.payload == .string("a\"b\\c\td"))
    }

    @Test func aTrailingCommaInAnArrayIsTolerated() throws {
        let config = try Self.parse("[layout]\nwidth-presets = [0.5, 0.75,]\n")
        #expect(config.widthPresets.presets == [.proportion(0.5), .proportion(0.75)])
    }

    @Test func anArrayMaySpanLinesAndCarryCommentsInside() throws {
        let config = try Self.parse("""
        [layout]
        width-presets = [
            0.5,     # half
            0.75,
        ]
        """)
        #expect(config.widthPresets.presets == [.proportion(0.5), .proportion(0.75)])
    }

    @Test func arraysNest() throws {
        let table = try TOMLTable.parse("key = [[1, 2], [3]]\n")
        // By shape rather than by value: a parsed element carries the span it was read from, which no
        // expectation can spell.
        guard case .array(let outer)? = table.value(at: "key")?.payload else {
            Issue.record("not an array"); return
        }
        let numbers = outer.map { element -> [Double] in
            guard case .array(let inner) = element.payload else { return [] }
            return inner.compactMap(\.asDouble)
        }
        #expect(numbers == [[1, 2], [3]])
    }

    /// A newline straight after the opening delimiter is dropped, and a `\` that ends a line eats that
    /// line ending and the indentation after it.
    @Test func multilineStringsAreRead() throws {
        let basic = try TOMLTable.parse("key = \"\"\"\nroses\nviolets\"\"\"\n")
        #expect(basic.value(at: "key")?.payload == .string("roses\nviolets"))

        let folded = try TOMLTable.parse("key = \"\"\"\\\n    one \\\n    two\\\n    \"\"\"\n")
        #expect(folded.value(at: "key")?.payload == .string("one two"))

        let literal = try TOMLTable.parse("key = '''\na\\d\nb'''\n")
        #expect(literal.value(at: "key")?.payload == .string("a\\d\nb"))

        // Up to two of the delimiter's own quote may end the body: `""""` is one quote and a close.
        let quoted = try TOMLTable.parse("key = \"\"\"a\"\"\"\"\n")
        #expect(quoted.value(at: "key")?.payload == .string("a\""))
    }

    @Test func unsettingAMultilineValueTakesEveryLineOfIt() throws {
        var document = try ConfigDocument("""
        [layout]
        column-gap = 4
        width-presets = [
            0.5,
        ]
        window-gap = 2

        """)
        try document.remove("layout.width-presets")
        #expect(document.rendered == "[layout]\ncolumn-gap = 4\nwindow-gap = 2\n")
    }

    /// A reserved escape stays a syntax error rather than the bare letter.
    @Test func everyEscapeTheSpecDefinesIsRead() throws {
        let table = try TOMLTable.parse(#"key = "\b\fé\U0001F600""#)
        #expect(table.value(at: "key")?.payload == .string("\u{08}\u{0C}é\u{1F600}"))

        #expect(Self.diagnostic(#"[layout]"# + "\n" + #"x = "\e""# + "\n")?.description
                == #"line 2: unknown escape '\e'"#)
        #expect(Self.diagnostic(#"[layout]"# + "\n" + #"x = "\u00g0""# + "\n")?.description
                == "line 2: an escape needs 4 hexadecimal digits")
        // A surrogate half is four hexadecimal digits that no character corresponds to.
        #expect(Self.diagnostic(#"[layout]"# + "\n" + #"x = "\ud800""# + "\n")?.description
                == #"line 2: '\ud800' is not a Unicode character"#)
    }

    /// `ws` is space and tab, `newline` is LF or CRLF, and a bare key is ASCII. Swift's `isWhitespace`,
    /// `isNewline`, `isLetter` and `isNumber` each answer a Unicode-wide question instead, and every one
    /// of them is the wrong question here.
    @Test func theCharacterClassesAreTheSpecsAndNotSwifts() throws {
        // U+2028 is `basic-unescaped`, so it is content — not a line ending that cuts the string in two.
        let separator = try TOMLTable.parse("key = \"a\u{2028}b\"\n")
        #expect(separator.value(at: "key")?.payload == .string("a\u{2028}b"))

        // A bare key is ASCII, and the scalar that ends one early is what the diagnostic names — a
        // non-breaking space or hyphen pasted from a web page is otherwise invisible in an editor.
        #expect(Self.diagnostic("[layout]\ncafé = 8\n")?.description == "line 2: invalid key 'café'")
        #expect(Self.diagnostic("[layout]\ncolumn\u{2011}gap = 8\n")?.description
                == "line 2: invalid key 'column\u{2011}gap'")
        #expect(Self.diagnostic("[layout]\ncolumn-gap\u{00A0}=\u{00A0}8\n")?.description
                == "line 2: invalid key 'column-gap\u{00A0}'")
    }

    @Test func controlCharactersAreRefusedAndAByteOrderMarkIsNot() throws {
        #expect(Self.diagnostic("[layout]\nx = \"a\u{07}b\"\n")?.description
                == "line 2: a string cannot contain the control character U+0007")
        #expect(Self.diagnostic("[layout]\ncolumn-gap = 8 # \u{7F}\n")?.description
                == "line 2: a comment cannot contain the control character U+007F")

        let marked = try Self.parse("\u{FEFF}[layout]\ncolumn-gap = 8\n")
        #expect(marked.columnGap == 8)
    }

    @Test func aLiteralStringIsAKeyToo() throws {
        let table = try TOMLTable.parse("[keys]\n'cmd-alt-h' = \"focus left\"\n")
        #expect(table.value(at: "keys.cmd-alt-h")?.payload == .string("focus left"))
    }

    /// The cases that matter are the ones the grammar refuses raw: a control character has to leave as
    /// an escape, or `emira config set` writes a file emira cannot open.
    @Test func everythingTheWriterSpellsTheReaderReadsBack() throws {
        let values: [TOMLValue] = [
            .string("plain"), .string("a \"b\" \\c"), .string("a\nb"), .string("a\tb"),
            .string("bell\u{07}here"), .string("del\u{7F}here"), .string("a\u{08}b"),
            .string("a\u{0C}b"), .string("\u{1F600}"), .literalString(#"^com\.apple\."#),
            .literalString("it's"), .literalString("ctrl\u{01}x"),
        ]
        for value in values {
            let table = try TOMLTable.parse("k = " + value.spelled + "\n")
            #expect(table.value(at: "k")?.payload == value.payload, "\(value.spelled) did not round-trip")
        }
        for key in ["column-gap", "café", "π", "a b", "", "a.b", "a\u{07}b"] {
            let table = try TOMLTable.parse(TOMLTable.spell(key: key) + " = 1\n")
            #expect(table.entries[key] != nil, "\(TOMLTable.spell(key: key)) did not round-trip")
        }
    }

    /// The numeric grammar, which `Double(_:)` is far looser than: digits are required on both sides of
    /// a decimal point, a leading zero is not an integer, and `_` may only sit between digits.
    @Test func theNumericGrammarIsTheSpecsAndNotSwifts() throws {
        let table = try TOMLTable.parse("a = 1_000\nb = 9_224.1\nc = 5e+22\n")
        #expect(table.value(at: "a")?.payload == .integer(1000))
        #expect(table.value(at: "b")?.payload == .float(9224.1))
        #expect(table.value(at: "c")?.payload == .float(5e22))

        for bad in [".5", "5.", "007", "1__0", "1_", "+.5", "1.e5"] {
            #expect(Self.diagnostic("[layout]\ncolumn-gap = \(bad)\n")?.description
                    == "line 2: cannot read '\(bad)' as a value", "\(bad) should not parse")
        }
    }

    @Test func anInlineTableIsATable() throws {
        let config = try Self.parse("layout = { column-gap = 8, window-gap = 4 }\n")
        #expect(config.columnGap == 8)
        #expect(config.windowGap == 4)

        #expect(Self.diagnostic("layout = { colum-gap = 8 }\n")?.description
                == "line 1: unknown setting 'layout.colum-gap'")
    }

    @Test func inlineTablesNestAndCarryDottedKeys() throws {
        let table = try TOMLTable.parse("a = { b.c = 1, b.d = 2, e = { f = 3 } }\n")
        #expect(table.value(at: "a.b.c")?.payload == .integer(1))
        #expect(table.value(at: "a.b.d")?.payload == .integer(2))
        #expect(table.value(at: "a.e.f")?.payload == .integer(3))

        let inArray = try TOMLTable.parse("a = [{ b = 1 }, { b = 2 }]\n")
        guard case .array(let elements)? = inArray.value(at: "a")?.payload else {
            Issue.record("not an array"); return
        }
        #expect(elements.count == 2)
        #expect(elements[0].spelled == "{ b = 1 }")
    }

    @Test func anInlineTableIsClosed() {
        #expect(Self.diagnostic("[layout]\nx = { a = 1,\n b = 2 }\n")?.description
                == "line 2: unterminated inline table — it must open and close on one line")
        #expect(Self.diagnostic("[layout]\nx = { a = 1, }\n")?.line == 2)
        #expect(Self.diagnostic("a = { b = 1 }\n[a]\nc = 2\n")?.description
                == "line 2: 'a' is set twice")
        #expect(Self.diagnostic("a = { b = 1 }\na.c = 2\n")?.description == "line 2: 'a.c' is set twice")
        #expect(Self.diagnostic("a = { b = 1, b = 2 }\n")?.description == "line 1: 'b' is set twice")
    }

    @Test func radixIntegersAreRead() throws {
        let table = try TOMLTable.parse("a = 0xDEADBEEF\nb = 0o755\nc = 0b1010\nd = 0xdead_beef\n")
        #expect(table.value(at: "a")?.payload == .integer(0xDEADBEEF))
        #expect(table.value(at: "b")?.payload == .integer(0o755))
        #expect(table.value(at: "c")?.payload == .integer(0b1010))
        #expect(table.value(at: "d")?.payload == .integer(0xDEADBEEF))

        for bad in ["0x", "0xg", "0o8", "0b2", "-0x1", "0x1.5"] {
            #expect(Self.diagnostic("[layout]\ncolumn-gap = \(bad)\n")?.line == 2, "\(bad) should not parse")
        }
    }

    @Test func integersKeepEveryBitOfTheirRange() throws {
        let table = try TOMLTable.parse("a = 9223372036854775807\nb = -9223372036854775808\n")
        #expect(table.value(at: "a")?.payload == .integer(.max))
        #expect(table.value(at: "b")?.payload == .integer(.min))
        #expect(table.value(at: "a")?.spelled == "9223372036854775807")

        #expect(Self.diagnostic("[layout]\ncolumn-gap = 9223372036854775808\n")?.description
                == "line 2: '9223372036854775808' is too large for a 64-bit integer")
    }

    /// The file's choice survives a rewrite: `1.0` re-spelled as `1` would be a different type on the
    /// same line.
    @Test func anIntegerAndAFloatAreNotTheSameValue() throws {
        let table = try TOMLTable.parse("a = 1\nb = 1.0\n")
        #expect(table.value(at: "a")?.payload == .integer(1))
        #expect(table.value(at: "b")?.payload == .float(1))
        #expect(table.value(at: "a")?.spelled == "1")
        #expect(table.value(at: "b")?.spelled == "1.0")
        #expect(table.value(at: "a")?.asDouble == 1)
        #expect(table.value(at: "b")?.asDouble == 1)
    }

    @Test func dateTimesAreReadAndKeptAsWritten() throws {
        let written = ["1979-05-27T07:32:00Z", "1979-05-27T00:32:00-07:00", "1979-05-27 07:32:00",
                       "1979-05-27T07:32:00.999999", "1979-05-27", "07:32:00", "00:32:00.999999",
                       "2024-02-29"]
        for text in written {
            let table = try TOMLTable.parse("a = \(text)\n")
            #expect(table.value(at: "a")?.payload == .dateTime(text), "\(text) should parse")
            #expect(table.value(at: "a")?.spelled == text)
        }
        for bad in ["1979-02-30", "1979-13-01", "2023-02-29", "1979-05-27T25:00:00Z", "07:60:00"] {
            #expect(Self.diagnostic("[layout]\nx = \(bad)\n")?.description
                    == "line 2: '\(bad)' is not a valid date or time", "\(bad) should not parse")
        }
    }

    @Test func arraysOfTablesAndLiteralStringsAreRead() throws {
        var table = try TOMLTable.parse("[[workspace]]\nx = 1\n[[workspace]]\nx = 2\n")
        let taken = table.takeArray(of: "workspace")
        let elements = try #require(taken)
        #expect(elements.map(\.line) == [1, 3])
        #expect(elements.map { $0.table.value(at: "x")?.payload } == [.integer(1), .integer(2)])
        // An element has no address of its own, so the unknown table is the array.
        #expect(Self.diagnostic("[[workspace]]\n")?.description
                == "line 1: unknown setting 'workspace'")

        let literal = try TOMLTable.parse(#"key = 'a\d"b'"#)
        #expect(literal.value(at: "key")?.payload == .string(#"a\d"b"#))
    }

    @Test func aSubtableAfterAnArrayOfTablesBelongsToItsLastElement() throws {
        var table = try TOMLTable.parse("""
        [[server]]
        ip = "1"
        [server.opts]
        fast = true
        [[server]]
        ip = "2"
        [server.opts]
        fast = false
        """)
        let taken = table.takeArray(of: "server")
        let elements = try #require(taken)
        #expect(elements.count == 2)
        #expect(elements[0].table.value(at: "opts.fast")?.payload == .bool(true))
        #expect(elements[1].table.value(at: "opts.fast")?.payload == .bool(false))
        #expect(elements[0].table.value(at: "ip")?.payload == .string("1"))
    }

    @Test func anAllDigitKeyIsNotAnArrayIndex() throws {
        var table = try TOMLTable.parse("[[rules]]\nname = \"first\"\n[other]\n0 = 99\n")
        #expect(table.value(at: "other.0")?.payload == .integer(99))
        let taken = table.takeArray(of: "rules")
        let elements = try #require(taken)
        #expect(elements.count == 1)
        #expect(elements[0].table.value(at: "name")?.payload == .string("first"))
    }

    @Test func redefiningATableIsRefused() {
        #expect(Self.diagnostic("[layout]\ncolumn-gap = 1\n[layout]\nwindow-gap = 2\n")?.description
                == "line 3: 'layout' is set twice")
        #expect(Self.diagnostic("[layout]\n[layout]\n")?.description == "line 2: 'layout' is set twice")
        #expect(Self.diagnostic("layout = 1\n[layout]\n")?.description
                == "line 2: 'layout' is set twice")
        #expect(Self.diagnostic("[[layout]]\n[layout]\n")?.description
                == "line 2: 'layout' is set twice")
        #expect(Self.diagnostic("[a]\nb.c = 1\n[a.b]\nd = 2\n")?.description
                == "line 3: 'a.b' is set twice")

        // `[a.b.c]` before `[a]` is the one redefinition TOML allows: the first only said `a` exists.
        #expect(Self.diagnostic("[animation.spring]\nstiffness = 1\n[animation]\nfill = \"crop\"\n")
                == nil)
    }

    /// A header may *pass through* a table a dotted key made, and only may not be one: after
    /// `apple.color = "red"`, `[fruit.apple.texture]` adds a sub-table and `[fruit.apple]` redefines.
    @Test func aHeaderMayAddASubtableToADottedKeysTable() throws {
        let table = try TOMLTable.parse("""
        [fruit]
        apple.color = "red"

        [fruit.apple.texture]
        smooth = true
        """)
        #expect(table.value(at: "fruit.apple.color")?.payload == .string("red"))
        #expect(table.value(at: "fruit.apple.texture.smooth")?.payload == .bool(true))

        #expect(Self.diagnostic("[fruit]\napple.color = \"red\"\n[fruit.apple]\n")?.description
                == "line 3: 'fruit.apple' is set twice")
    }

    /// Quotes at the end of a multi-line string belong to the body before they belong to the
    /// delimiter: `""""` is one quote and a close, and `"""""` is two.
    @Test func aMultilineStringMayEndInItsOwnQuotes() throws {
        let table = try TOMLTable.parse("""
        one = \"\"\"\"one quote\"\"\"\"
        two = \"\"\"\"\"two quotes\"\"\"\"\"
        lit = ''''one quote''''
        five = \"\"\"
        text
        \"\"\"\"\"
        """)
        #expect(table.value(at: "one")?.payload == .string("\"one quote\""))
        #expect(table.value(at: "two")?.payload == .string("\"\"two quotes\"\""))
        #expect(table.value(at: "lit")?.payload == .string("'one quote'"))
        #expect(table.value(at: "five")?.payload == .string("text\n\"\""))
    }

    @Test func aRadixIntegerTakesNoSign() {
        for bad in ["+0x1", "+0o1", "+0b1", "-0x1"] {
            #expect(Self.diagnostic("[layout]\ncolumn-gap = \(bad)\n")?.line == 2, "\(bad) should not parse")
        }
    }

    @Test func literalStringsAreQuotesForEveryScannerThatCares() throws {
        let commented = try TOMLTable.parse("key = 'a # b'   # the real comment\n")
        #expect(commented.value(at: "key")?.payload == .string("a # b"))

        let apostrophe = try TOMLTable.parse(#"key = "it's fine""#)
        #expect(apostrophe.value(at: "key")?.payload == .string("it's fine"))

        #expect(Self.diagnostic("[layout]\nx = 'unterminated\n")?.description
                == "line 2: unterminated string")
    }

    // [[window-rules]]

    @Test func rulesAreReadInFileOrderWithEveryMatcher() throws {
        let config = try Self.parse("""
        [[window-rules]]
        app-id = "com.tinyspeck.slackmacgap"
        workspace = "3"

        [[window-rules]]
        app-id-regex = '^com\\.apple\\.'
        title-regex  = 'Huddle'
        workspace    = "z"
        """)

        #expect(config.windowRules.count == 2)
        #expect(config.windowRules[0]
                == WindowRule(appId: "com.tinyspeck.slackmacgap", workspace: WorkspaceName("3")!))
        #expect(config.windowRules[1]
                == WindowRule(appIdRegex: #"^com\.apple\."#, titleRegex: "Huddle",
                              workspace: WorkspaceName("z")!))
    }

    @Test func aFileWithNoRulesLeavesTheListEmpty() throws {
        #expect(try Self.parse("[layout]\ncolumn-gap = 4\n").windowRules.isEmpty)
    }

    /// A rule matching nothing would apply to every window on the desktop and a rule doing nothing
    /// would apply to none — neither is ever what someone meant, so neither parses.
    @Test func aRuleMustBothMatchSomethingAndDoSomething() {
        #expect(Self.diagnostic("[[window-rules]]\nworkspace = \"3\"\n")?.description
                == "line 1: 'window-rules' must match something — "
                 + "set app-id, app-id-regex, title, title-regex, role, smaller-than-focused "
                 + "or from-focused-app")
        #expect(Self.diagnostic("[[window-rules]]\napp-id = \"com.apple.Safari\"\n")?.description
                == "line 1: 'window-rules' must do something — set workspace, float, width or drawer")
    }

    @Test func theOtherTwoActionsParse() throws {
        let config = try Self.parse("""
        [[window-rules]]
        title-regex = 'Inspector'
        float = true

        [[window-rules]]
        app-id = "com.apple.Safari"
        width = 0.5

        [[window-rules]]
        app-id = "com.apple.Terminal"
        float = false
        width = 700
        """)
        #expect(config.windowRules[0] == WindowRule(titleRegex: "Inspector", float: true))
        #expect(config.windowRules[1] == WindowRule(appId: "com.apple.Safari",
                                                    width: .proportion(0.5)))
        // Over 1 is points, as in `width-presets`.
        #expect(config.windowRules[2] == WindowRule(appId: "com.apple.Terminal", float: false,
                                                    width: .fixed(700)))
    }

    /// Checked per rule: two rules that each make sense and merge into this are not a typo anyone made.
    @Test func oneRuleCannotBothFloatAWindowAndPlaceItOnTheStrip() {
        let both = "[[window-rules]]\napp-id = \"x\"\nfloat = true\nworkspace = \"3\"\n"
        #expect(Self.diagnostic(both)?.description
                == "line 1: 'window-rules' floats a window and then places it on the strip — a "
                 + "floating window has no column, so drop 'float = true' or drop the workspace "
                 + "and width")
        #expect(Self.diagnostic("[[window-rules]]\napp-id = \"x\"\nfloat = false\nwidth = 0.5\n")
                == nil)
    }

    @Test func theRelationalMatchersParseOnTheirOwn() throws {
        let config = try Self.parse("""
        [[window-rules]]
        smaller-than-focused = 0.2
        from-focused-app = true
        float = true

        [[window-rules]]
        app-id = "com.jetbrains.intellij"
        smaller-than-focused = 0.25
        float = true
        """)
        #expect(config.windowRules[0] == WindowRule(smallerThanFocused: 0.2, fromFocusedApp: true,
                                                    float: true))
        #expect(config.windowRules[1] == WindowRule(appId: "com.jetbrains.intellij",
                                                    smallerThanFocused: 0.25, float: true))
    }

    @Test func aRoleMatcherParsesAndNamesItsSpellings() throws {
        let config = try Self.parse("[[window-rules]]\nrole = \"dialog\"\nfloat = true\n")
        #expect(config.windowRules == [WindowRule(role: .dialog, float: true)])
        #expect(Self.diagnostic("[[window-rules]]\nrole = \"modal\"\nfloat = true\n")?.description
                == "line 2: 'window-rules.role' must be one of \"standard\", \"dialog\", \"sheet\", "
                 + "\"panel\", \"popover\", \"other\"")
    }

    @Test func aFractionIsANumberOverZero() {
        #expect(Self.diagnostic("[[window-rules]]\nsmaller-than-focused = 0\nfloat = true\n")?
                .description == "line 2: 'window-rules.smaller-than-focused' must be greater than 0")
        #expect(Self.diagnostic("[[window-rules]]\nsmaller-than-focused = \"a fifth\"\nfloat = true\n")?
                .description
                == "line 2: 'window-rules.smaller-than-focused' must be a number, not a string")
        #expect(Self.diagnostic("[[window-rules]]\nfrom-focused-app = 1\nfloat = true\n")?.description
                == "line 2: 'window-rules.from-focused-app' must be true or false, not a number")
    }

    @Test func aRuleWidthIsBoundedLikeAPreset() {
        #expect(Self.diagnostic("[[window-rules]]\napp-id = \"x\"\nwidth = 0\n")?.description
                == "line 3: 'window-rules.width' must be greater than 0")
        #expect(Self.diagnostic("[[window-rules]]\napp-id = \"x\"\nwidth = \"half\"\n")?.description
                == "line 3: 'window-rules.width' must be a number, not a string")
    }

    @Test func aBadKeyInsideARuleIsReportedUnderTheTableItIsWrittenIn() {
        #expect(Self.diagnostic("[[window-rules]]\napp-di = \"x\"\nworkspace = \"3\"\n")?.description
                == "line 2: unknown setting 'window-rules.app-di'")
        #expect(Self.diagnostic("[[window-rules]]\napp-id = 3\nworkspace = \"3\"\n")?.description
                == "line 2: 'window-rules.app-id' must be text in quotes, not a number")
    }

    /// Compiled here so a broken pattern is a line in a file rather than a rule that never fires.
    @Test func anUnreadableRegexIsRefusedWithItsLine() throws {
        let error = try #require(Self.diagnostic("[[window-rules]]\napp-id-regex = 'com.(apple'\n"))
        #expect(error.line == 2)
        #expect(error.description.hasPrefix("line 2: 'window-rules.app-id-regex' "
                                          + "is not a regular expression — "))
    }

    /// Addresses are quoted characters, never bare numbers: half the domain isn't numeric and the
    /// tenth address is spelled `"0"`, neither of which a TOML integer could carry.
    @Test func aWorkspaceIsNamedByItsCharacterInQuotes() throws {
        let expected = "must be a workspace name in quotes — \"1\"-\"9\", \"0\", then \"a\"-\"z\""
        #expect(Self.diagnostic("[[window-rules]]\napp-id = \"x\"\nworkspace = 3\n")?.description
                == "line 3: 'window-rules.workspace' \(expected)")
        #expect(Self.diagnostic("[[window-rules]]\napp-id = \"x\"\nworkspace = \"33\"\n")?.description
                == "line 3: 'window-rules.workspace' \(expected)")
        for character in "1234567890az" {
            let text = "[[window-rules]]\napp-id = \"x\"\nworkspace = \"\(character)\"\n"
            #expect(try Self.parse(text).windowRules.first?.workspace == WorkspaceName(character))
        }
    }

    @Test func aSinglyBracketedRulesTableSaysItIsAList() {
        #expect(Self.diagnostic("[window-rules]\napp-id = \"x\"\nworkspace = \"3\"\n")?.description
                == "line 1: 'window-rules' is a list of rules — "
                 + "write each one under its own '[[window-rules]]'")
    }

    // [[display]]

    @Test func displayBlocksParseInFileOrder() throws {
        let config = try Self.parse("""
        [layout]
        column-gap = 16

        [[display]]
        name = "Built-in Retina Display"
        column-gap = 4
        window-gap = 2
        outer-gap = 8
        outer-gap-top = 0

        [[display]]
        name-regex = '^DELL '
        outer-gap-left = 30
        """)
        #expect(config.columnGap == 16)
        #expect(config.displays == [
            DisplayRule(name: "Built-in Retina Display", columnGap: 4, windowGap: 2,
                        outerGaps: EdgeInsetsPatch(top: 0, left: 8, bottom: 8, right: 8)),
            DisplayRule(nameRegex: "^DELL ", outerGaps: EdgeInsetsPatch(left: 30)),
        ])
    }

    @Test func aDisplayBlockHasToNameADisplayAndSetSomething() {
        #expect(Self.diagnostic("[[display]]\ncolumn-gap = 4\n")?.description
                == "line 1: 'display' must name a display — set name or name-regex")
        #expect(Self.diagnostic("[[display]]\nname = \"Built-in Retina Display\"\n")?.description
                == "line 1: 'display' must set something — column-gap, window-gap or outer-gap")
    }

    @Test func aDisplaysGapIsBoundedAsLayoutsIs() {
        #expect(Self.diagnostic("[[display]]\nname = \"x\"\ncolumn-gap = -1\n")?.description
                == "line 3: 'display.column-gap' must be at least 0")
        #expect(Self.diagnostic("[[display]]\nname = \"x\"\nwindow-gap = \"wide\"\n")?.description
                == "line 3: 'display.window-gap' must be a number, not a string")
        #expect(Self.diagnostic("[[display]]\nname = \"x\"\nouter-gap-left = -2\n")?.description
                == "line 3: 'display.outer-gap-left' must be at least 0")
    }

    @Test func aLayoutKeyADisplayCannotSetSaysSo() {
        #expect(Self.diagnostic("[[display]]\nname = \"x\"\ndefault = \"stack\"\n")?.description
                == "line 3: 'display.default' is set in [layout] for every display — a display can "
                 + "only set column-gap, window-gap and outer-gap")
        #expect(Self.diagnostic("[[display]]\nname = \"x\"\ncolum-gap = 4\n")?.description
                == "line 3: unknown setting 'display.colum-gap'")
    }

    @Test func aDisplaysPatternIsCompiledWhenTheFileIsRead() throws {
        let error = try #require(Self.diagnostic("[[display]]\nname-regex = 'DELL('\ncolumn-gap = 4\n"))
        #expect(error.description.hasPrefix("line 2: 'display.name-regex' is not a regular expression — "))
    }

    @Test func aSinglyBracketedDisplayTableSaysItIsAList() {
        #expect(Self.diagnostic("[display]\nname = \"x\"\ncolumn-gap = 4\n")?.description
                == "line 1: 'display' is a list of displays — write each one under its own '[[display]]'")
    }

    @Test func malformedLinesAreSyntaxErrors() {
        #expect(Self.diagnostic("[layout\n")?.line == 1)
        #expect(Self.diagnostic("column-gap\n")?.description == "line 1: expected 'key = value'")
        #expect(Self.diagnostic("[layout]\ncolumn-gap =\n")?.description
                == "line 2: missing value after '='")
        #expect(Self.diagnostic("[layout]\nx = \"unterminated\n")?.description
                == "line 2: unterminated string")
        #expect(Self.diagnostic("[layout]\nx = \"bad\\qescape\"\n")?.description
                == "line 2: unknown escape '\\q'")
        #expect(Self.diagnostic("[]\n")?.line == 1)
    }

    /// `Double("inf")`, `Double("nan")` and `Double("0x1p3")` all succeed.
    @Test func numbersThatOnlySwiftWouldAcceptAreRefused() {
        #expect(Self.diagnostic("[layout]\ncolumn-gap = 0x1p3\n")?.line == 2)
        // `inf` and `nan` *are* TOML floats, so the grammar takes them and the schema is what refuses:
        // they pass every bound it has, since `inf` is at least anything.
        #expect(Self.diagnostic("[layout]\ncolumn-gap = inf\n")?.description
                == "line 2: 'layout.column-gap' must be a finite number")
        #expect(Self.diagnostic("[layout]\ncolumn-gap = nan\n")?.description
                == "line 2: 'layout.column-gap' must be a finite number")
    }

    // The diagnostic is the product

    @Test func diagnosticsReadAsSentences() {
        #expect(ConfigSyntaxError.unknownKey(line: 4, key: "layout.colum-gap").description
                == "line 4: unknown setting 'layout.colum-gap'")
        #expect(ConfigSyntaxError.duplicateKey(line: 9, key: "layout.column-gap").description
                == "line 9: 'layout.column-gap' is set twice")
        #expect(ConfigSyntaxError.badValue(line: 2, key: "layout.column-gap",
                                           message: "must be at least 0").description
                == "line 2: 'layout.column-gap' must be at least 0")
        #expect(ConfigSyntaxError.syntax(line: 1, message: "unterminated string").description
                == "line 1: unterminated string")
    }

    /// `emira config set` validates an argument through these codecs, and there is no line to name.
    @Test func aDiagnosticDropsTheLineItHasNoneToName() {
        #expect(ConfigSyntaxError.unknownKey(line: 0, key: "layout.colum-gap").message
                == "unknown setting 'layout.colum-gap'")
        #expect(ConfigSyntaxError.badValue(line: 0, key: "layout.column-gap",
                                           message: "must be at least 0").message
                == "'layout.column-gap' must be at least 0")
        #expect(ConfigSyntaxError.syntax(line: 1, message: "unterminated string").message
                == "unterminated string")
    }

    @Test func theDocumentedExampleIsExactlyTheDefaults() throws {
        let text = """
        [layout]
        column-gap = 0
        window-gap = 0
        width-presets = [0.333, 0.5, 0.667]
        center-focused-column = false

        [animation]
        snap-all = false
        hold-timeout = 1.0

        [animation.spring]
        stiffness = 800
        damping-ratio = 1.0
        """
        let config = try Self.parse(text)
        let defaults = Config()
        #expect(config.columnGap == defaults.columnGap)
        #expect(config.windowGap == defaults.windowGap)
        #expect(config.centerFocusedColumn == defaults.centerFocusedColumn)
        #expect(config.snapAll == defaults.snapAll)
        #expect(config.holdTimeout == defaults.holdTimeout)
        #expect(abs(config.spring.stiffness - defaults.spring.stiffness) < 1e-9)
        #expect(abs(config.spring.damping - defaults.spring.damping) < 1e-9)
        // The presets are the ⅓/½/⅔ ladder to three decimal places, which is as close as a file gets.
        #expect(config.widthPresets.presets.count == 3)
        #expect(config.widthPresets.resolved(at: 1, in: Extent(span: 1000, gap: 0)) == 500)
        #expect(config.keys.isEmpty)
    }

    // The `[keys]` table (the one open table in the schema)

    @Test func bindingsAreReadInFileOrder() throws {
        let config = try Self.parse("""
        [keys]
        alt-h = "focus left"
        alt-l = "focus right"
        alt-shift-h = "move-window left"
        cmd-alt-f = "fullscreen"
        """)
        #expect(config.keys == [
            KeyBinding(KeyChord([.option], .h), .focus(.left)),
            KeyBinding(KeyChord([.option], .l), .focus(.right)),
            KeyBinding(KeyChord([.option, .shift], .h), .moveWindow(.left)),
            KeyBinding(KeyChord([.option, .command], .f), .fullscreen(.toggle)),
        ])
    }

    @Test func aChordMayBeWrittenBareOrQuoted() throws {
        let config = try Self.parse("""
        [keys]
        "cmd-alt-h" = "focus left"
        cmd-alt-l = "focus right"
        """)
        #expect(config.keys.map(\.chord) == [KeyChord([.command, .option], .h),
                                             KeyChord([.command, .option], .l)])
    }

    @Test func aBindingSpellsACommandExactlyAsTheCLIDoes() throws {
        let config = try Self.parse("""
        [keys]
        cmd-1 = "focus-workspace 1"
        alt-c = "close-window"
        alt-r = "center-column"
        """)
        #expect(config.keys.map(\.command)
                == [.focusWorkspace(.name(WorkspaceName("1")!)), .closeWindow, .centerColumn])
    }

    /// Written the way a user writes it: a basic string whose `\"` escapes leave the shell's own
    /// quoting intact.
    @Test func aBindingMayLaunchSomethingThroughTheShell() throws {
        let config = try Self.parse("""
        [keys]
        alt-space = "exec osascript -e 'tell application \\"Ghostty\\" to new window'"
        alt-shift-space = "exec /opt/homebrew/bin/ghostty"
        """)
        #expect(config.keys.map(\.command) == [
            .exec("osascript -e 'tell application \"Ghostty\" to new window'"),
            .exec("/opt/homebrew/bin/ghostty"),
        ])
        #expect(config.keys.map(\.chord) == [KeyChord([.option], .space),
                                             KeyChord([.option, .shift], .space)])
    }

    @Test func anUnreadableChordIsRefusedWithItsLine() {
        let error = Self.diagnostic("""
        [keys]
        alt-h = "focus left"
        cmd-zz = "focus right"
        """)
        #expect(error?.line == 3)
        #expect(error?.description
                == "line 3: 'keys.cmd-zz' is not a key combination — unknown key or modifier 'zz'")
    }

    @Test func anUnreadableCommandIsRefusedWithItsLine() {
        let error = Self.diagnostic("""
        [keys]
        alt-h = "focus lefft"
        """)
        #expect(error?.line == 2)
        #expect(error?.description
                == "line 2: 'keys.alt-h' must be a command — "
                + "'focus': bad argument 'lefft' — expected <left|right|up|down>")
    }

    @Test func aDebugCommandCannotBeBound() {
        let error = Self.diagnostic("""
        [keys]
        alt-d = "debug move com.apple.Terminal 3"
        """)
        #expect(error?.line == 2)
        #expect(error?.description
                == "line 2: 'keys.alt-d' must be a command — "
                + "'debug' is a debug command — it runs from the CLI, and cannot be bound")
    }

    /// A typo is a line number rather than a press that is logged and does nothing.
    @Test func anOverrideBindingIsCheckedAgainstTheSchema() throws {
        let config = try Self.parse("""
        [keys]
        fn-o = "config override toggle focus.unfocused-opacity 1"
        fn-shift-o = "config override reset"
        """)
        #expect(config.keys.map(\.command) == [
            .override(.toggle(key: "focus.unfocused-opacity", value: "1")),
            .override(.reset(key: nil)),
        ])

        let unknown = Self.diagnostic("""
        [keys]
        fn-o = "config override toggle focus.unfocused-opacty 1"
        """)
        #expect(unknown?.description == "line 2: 'keys.fn-o' must be a command — "
                + "'config override': unknown setting 'focus.unfocused-opacty'")
        let bad = Self.diagnostic("""
        [keys]
        fn-o = "config override focus.unfocused-opacity -1"
        """)
        #expect(bad?.description == "line 2: 'keys.fn-o' must be a command — "
                + "'config override': 'focus.unfocused-opacity' must be at least 0")
    }

    @Test func aBindingsValueMustBeAString() {
        let error = Self.diagnostic("""
        [keys]
        alt-h = 3
        """)
        #expect(error?.description == "line 2: 'keys.alt-h' must be a command in quotes, not a number")
    }

    /// The check the grammar can't make: `cmd-alt-h` and `alt-cmd-h` are two TOML keys and one hotkey,
    /// so without this the second registers over the first and silently never fires.
    @Test func twoSpellingsOfOneChordAreADuplicate() {
        let error = Self.diagnostic("""
        [keys]
        cmd-alt-h = "focus left"
        alt-cmd-h = "focus right"
        """)
        #expect(error?.line == 3)
        // Named in the canonical spelling, which is what connects it to the line above.
        #expect(error?.description == "line 3: 'keys.alt-cmd-h' is set twice")
    }

    @Test func theSameSpellingTwiceIsStillADuplicate() {
        #expect(Self.diagnostic("""
        [keys]
        alt-h = "focus left"
        alt-h = "focus right"
        """)?.line == 3)
    }

    @Test func opennessDoesNotLeakToTheRestOfTheSchema() {
        #expect(Self.diagnostic("""
        [kesy]
        alt-h = "focus left"
        """)?.line == 1)
        #expect(Self.diagnostic("""
        [layout]
        alt-h = "focus left"
        """)?.line == 2)
    }

    @Test func anEmptyKeysTableIsLegalAndBindsNothing() throws {
        #expect(try Self.parse("[keys]\n").keys.isEmpty)
    }

    /// Worth pinning because `[keys]` is read by a different mechanism (`takeAll`) than every other
    /// setting.
    @Test func bindingsCoexistWithTheOtherSettings() throws {
        let config = try Self.parse("""
        [layout]
        column-gap = 8

        [keys]
        alt-h = "focus left"

        [animation]
        hold-timeout = 2.0
        """)
        #expect(config.columnGap == 8)
        #expect(config.holdTimeout == 2.0)
        #expect(config.keys.count == 1)
    }
}

/// `outer-gap` is the one setting written as a family of keys, so precedence and partial
/// specification both need pinning.
@Suite struct OuterGapConfigTests {

    @Test func theBareKeySetsAllFourEdges() throws {
        let config = try ConfigSyntaxTests.parse("[layout]\nouter-gap = 12\n")
        #expect(config.outerGaps == EdgeInsets(uniform: 12))
    }

    @Test func oneSideAloneLeavesTheOthersAtTheirDefault() throws {
        let config = try ConfigSyntaxTests.parse("[layout]\nouter-gap-left = 20\n")
        #expect(config.outerGaps == EdgeInsets(top: 0, left: 20, bottom: 0, right: 0))
    }

    @Test func aSideOverridesTheBareKeyWhicheverOrderTheyAreWritten() throws {
        let after = try ConfigSyntaxTests.parse("[layout]\nouter-gap = 8\nouter-gap-right = 40\n")
        let before = try ConfigSyntaxTests.parse("[layout]\nouter-gap-right = 40\nouter-gap = 8\n")
        #expect(after.outerGaps == EdgeInsets(top: 8, left: 8, bottom: 8, right: 40))
        #expect(before.outerGaps == after.outerGaps)
    }

    @Test func allFourSidesCanBeNamedIndividually() throws {
        let text = """
        [layout]
        outer-gap-top = 1
        outer-gap-left = 2
        outer-gap-bottom = 3
        outer-gap-right = 4
        """
        #expect(try ConfigSyntaxTests.parse(text).outerGaps
                == EdgeInsets(top: 1, left: 2, bottom: 3, right: 4))
    }

    @Test func absentKeysLeaveTheGapsAtZero() throws {
        #expect(try ConfigSyntaxTests.parse("[layout]\ncolumn-gap = 8\n").outerGaps == .zero)
    }

    /// A negative margin would push the strip back under the menu bar the struts keep it out of.
    @Test func aNegativeGapIsRefused() {
        #expect(ConfigSyntaxTests.diagnostic("[layout]\nouter-gap = -1\n")
                == .badValue(line: 2, key: "layout.outer-gap", message: "must be at least 0"))
        #expect(ConfigSyntaxTests.diagnostic("[layout]\nouter-gap-top = -1\n")
                == .badValue(line: 2, key: "layout.outer-gap-top", message: "must be at least 0"))
    }

    @Test func aNonNumberIsRefused() {
        #expect(ConfigSyntaxTests.diagnostic("[layout]\nouter-gap = true\n")
                == .badValue(line: 2, key: "layout.outer-gap",
                             message: "must be a number, not a boolean"))
    }

    @Test func aPlausibleNearMissIsStillAnUnknownKey() {
        #expect(ConfigSyntaxTests.diagnostic("[layout]\nouter-gaps = 8\n")
                == .unknownKey(line: 2, key: "layout.outer-gaps"))
        #expect(ConfigSyntaxTests.diagnostic("[layout]\nouter-gap-horizontal = 8\n")
                == .unknownKey(line: 2, key: "layout.outer-gap-horizontal"))
    }

    @Test func theDottedSpellingIsRefusedRatherThanSilentlyIgnored() {
        #expect(ConfigSyntaxTests.diagnostic("[layout]\nouter-gap.left = 20\n")
                == .unknownKey(line: 2, key: "layout.outer-gap.left"))
    }

    @Test func strutsAreStillNotAKey() {
        #expect(ConfigSyntaxTests.diagnostic("[layout]\nstruts = 8\n")
                == .unknownKey(line: 2, key: "layout.struts"))
    }

    // `animation.cover`

    @Test func theCoverModeIsExactUntilAskedOtherwise() throws {
        #expect(try ConfigSyntaxTests.parse("").coverMode == .exact)
        #expect(try ConfigSyntaxTests.parse("[animation]\nhold-timeout = 2\n").coverMode == .exact)
    }

    @Test func everyCoverModeParses() throws {
        #expect(try ConfigSyntaxTests.parse("[animation]\ncover = \"off\"\n").coverMode == .off)
        #expect(try ConfigSyntaxTests.parse("[animation]\ncover = \"immediate\"\n").coverMode
                    == .immediate)
        #expect(try ConfigSyntaxTests.parse("[animation]\ncover = \"exact\"\n").coverMode == .exact)
        #expect(try ConfigSyntaxTests.parse("[animation]\ncover = \"immediate-fresh\"\n").coverMode
                    == .immediateFresh)
    }

    /// `fill` is about a rect the still no longer fits, `cover` about a still that has not arrived.
    @Test func theCoverModeAndTheFillDoNotImplyEachOther() throws {
        let config = try ConfigSyntaxTests.parse(
            "[animation]\nfill = \"crop\"\ncover = \"immediate\"\n")
        #expect(config.fill == .crop)
        #expect(config.coverMode == .immediate)
    }

    @Test func anUnknownCoverModeIsRefusedAndTheLegalOnesNamed() {
        #expect(ConfigSyntaxTests.diagnostic("[animation]\ncover = \"fast\"\n")
                == .badValue(line: 2, key: "animation.cover",
                             message: "must be \"off\" or \"exact\" or \"immediate\" or \"immediate-fresh\", not \"fast\""))
    }

    // `animation.fill`

    @Test func theFillIsStretchUntilAskedOtherwise() throws {
        #expect(try ConfigSyntaxTests.parse("").fill == .stretch)
        #expect(try ConfigSyntaxTests.parse("[animation]\nhold-timeout = 2\n").fill == .stretch)
    }

    @Test func bothFillsParse() throws {
        #expect(try ConfigSyntaxTests.parse("[animation]\nfill = \"crop\"\n").fill == .crop)
        #expect(try ConfigSyntaxTests.parse("[animation]\nfill = \"stretch\"\n").fill == .stretch)
    }

    @Test func anUnknownWordIsRefusedAndTheLegalOnesNamed() {
        #expect(ConfigSyntaxTests.diagnostic("[animation]\nfill = \"fit\"\n")
                == .badValue(line: 2, key: "animation.fill",
                             message: "must be \"stretch\" or \"crop\", not \"fit\""))
    }

    @Test func anUnquotedFillIsRefused() {
        #expect(ConfigSyntaxTests.diagnostic("[animation]\nfill = true\n")
                == .badValue(line: 2, key: "animation.fill",
                             message: "must be a word in quotes, not a boolean"))
    }

}

/// The behaviour behind `[focus]` is `SystemFocusEventTests`; this is only the reading of the file.
@Suite struct FocusConfigTests {

    private static func parse(_ text: String,
                              sourceLocation: SourceLocation = #_sourceLocation) throws -> Config {
        try ConfigSyntaxTests.parse(text, sourceLocation: sourceLocation)
    }

    private static func diagnostic(_ text: String) -> ConfigSyntaxError? {
        ConfigSyntaxTests.diagnostic(text)
    }

    @Test func systemFocusEventsAreRespectedUntilAskedOtherwise() throws {
        #expect(try Self.parse("").systemFocusEvents == .respect)
        #expect(try Self.parse("[focus]\n").systemFocusEvents == .respect)
    }

    @Test func allThreeSystemFocusEventModesParse() throws {
        let read = { (word: String) in try Self.parse("[focus]\nsystem-events = \"\(word)\"\n") }
        #expect(try read("respect").systemFocusEvents == .respect)
        #expect(try read("on-screen").systemFocusEvents == .onScreen)
        #expect(try read("ignore").systemFocusEvents == .ignore)
    }

    /// Hyphenated in the file and camel-cased in Swift, so the diagnostic must quote the file's
    /// spelling.
    @Test func anUnknownSystemFocusEventModeIsRefusedAndTheLegalOnesNamed() {
        #expect(Self.diagnostic("[focus]\nsystem-events = \"onscreen\"\n")
                == .badValue(line: 2, key: "focus.system-events",
                             message: "must be \"respect\" or \"on-screen\" or \"ignore\", "
                                    + "not \"onscreen\""))
    }

    @Test func anUnquotedSystemFocusEventModeIsRefused() {
        #expect(Self.diagnostic("[focus]\nsystem-events = false\n")
                == .badValue(line: 2, key: "focus.system-events",
                             message: "must be a word in quotes, not a boolean"))
    }

    @Test func theBareSystemSpellingIsNotAKey() {
        #expect(Self.diagnostic("[focus]\nsystem = \"ignore\"\n")
                == .unknownKey(line: 2, key: "focus.system"))
    }

    @Test func anUnknownKeyUnderFocusIsRefused() {
        #expect(Self.diagnostic("[focus]\nfollow-pointer = true\n")
                == .unknownKey(line: 2, key: "focus.follow-pointer"))
    }
}
