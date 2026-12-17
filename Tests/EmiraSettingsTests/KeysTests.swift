import AppKit
import Testing
import EmiraConfig
import EmiraCore
@testable import EmiraSettings

@MainActor
@Suite struct KeysTests {

    static func editor(onChange: @escaping @MainActor (Draft.Edit) -> Void = { _ in },
                       onHover: @escaping @MainActor (String) -> Void = { _ in }) throws -> KeysEditor {
        let surface = try #require(ConfigSchema.bespoke.first { $0.key == "keys" })
        return KeysEditor(surface: surface, onChange: onChange, onHover: onHover)
    }

    static let bound = """
    [keys]
    alt-h = "focus left"
    alt-l = "focus right"
    alt-equal = "grow 100px"
    alt-space = "exec ghostty"
    """

    // The vocabulary, as controls

    @Test func everyVerbBuildsAControl() throws {
        for verb in Vocabulary.verbs {
            let bubble = CommandBubble()
            bubble.show(verb.name)
            #expect(bubble.summary == verb.summary, "\(verb.name) showed no summary")
            let controls = Self.controls(in: bubble)
            switch verb.argument {
            case .none:
                #expect(controls.popUps.count == 1, "\(verb.name) built a control for no argument")
            case .words(let words, _):
                #expect(controls.popUps.count == 2, "\(verb.name) has no word popup")
                #expect(controls.popUps.last?.itemTitles == words)
            case .address(let words, _, _):
                #expect(controls.popUps.count == 2, "\(verb.name) has no address popup")
                #expect(controls.popUps.last?.itemTitles == words + [AddressControl.specific])
            case .magnitude(let units):
                #expect(controls.fields.count == 1, "\(verb.name) has no number field")
                #expect(controls.segments.first?.segmentCount == units.count)
            case .line, .name:
                #expect(controls.fields.count == 1, "\(verb.name) has no line field")
                #expect(controls.fields.first?.placeholderString?.isEmpty == false,
                        "\(verb.name)'s open argument carries no hint")
            }
        }
    }

    /// Not the popup's first rung: a bare `fullscreen` is `fullscreen toggle`, and a control resting on
    /// `on` would be saying the opposite half the time.
    @Test func anOmittedArgumentShowsAsWhatItMeans() {
        for verb in Vocabulary.verbs {
            guard case .words(_, let fallback) = verb.argument, let fallback else { continue }
            let bubble = CommandBubble()
            bubble.show(verb.name)
            #expect(bubble.written == "\(verb.name) \(fallback)",
                    "a bare '\(verb.name)' offers '\(bubble.written ?? "nothing")'")
        }
    }

    @Test func everyVerbsCanonicalSpellingSurvivesTheBubble() {
        for binding in Self.everyVerbSpelled() {
            let bubble = CommandBubble()
            bubble.show(binding)
            #expect(bubble.written == binding,
                    "'\(binding)' came back as '\(bubble.written ?? "nothing")'")
        }
    }

    static func everyVerbSpelled() -> [String] {
        Vocabulary.verbs.map { verb in
            switch verb.argument {
            case .none:
                return verb.name
            case .words(let words, _):
                return "\(verb.name) \(words[0])"
            case .address(let words, _, _):
                return "\(verb.name) \(words[0])"
            case .magnitude(let units):
                return "\(verb.name) 100\(units[0])"
            case .line:
                return "\(verb.name) ghostty"
            case .name(_, let placeholder, _):
                return "\(verb.name) \(placeholder)"
            }
        }
    }

    // The list

    @Test func theEditorShowsOneRowPerBinding() throws {
        let editor = try Self.editor()
        editor.show(try Draft(Self.bound))
        #expect(editor.rows.count == 4)
        #expect(editor.rows.map { $0.chord?.description }
                == ["alt-h", "alt-l", "alt-equal", "alt-space"])
    }

    @Test func anEmptyTableShowsWhyItIsEmpty() throws {
        let editor = try Self.editor()
        editor.show(try Draft(""))
        #expect(editor.rows.isEmpty)
        #expect(KeysEditor.emptyState.contains("every other app on the machine"))
    }

    // The four edits, as text

    @Test func removingABindingUnsetsItsWholeLine() throws {
        var edits: [Draft.Edit] = []
        let editor = try Self.editor(onChange: { edits.append($0) })
        var draft = try Draft(Self.bound)
        editor.show(draft)

        try Self.press(remove: editor.rows[1])
        let edit = try #require(edits.first)
        #expect(edit.key == "keys.alt-l")

        draft.apply(edit)
        #expect(draft.config.keys.map(\.chord.description) == ["alt-h", "alt-equal", "alt-space"])
        #expect(!draft.rendered.contains("alt-l"))
    }

    @Test func retypingAChordRenamesTheLineInPlace() throws {
        var edits: [Draft.Edit] = []
        let editor = try Self.editor(onChange: { edits.append($0) })
        var draft = try Draft(Self.bound)
        editor.show(draft)

        editor.rows[0].onChord?(KeyChord([.control, .option], .h))
        draft.apply(try #require(edits.first))

        #expect(draft.refusal == nil)
        #expect(draft.config.keys.map(\.chord.description)
                == ["ctrl-alt-h", "alt-l", "alt-equal", "alt-space"])
        #expect(draft.rendered.contains("[keys]\nctrl-alt-h = \"focus left\""))
    }

    @Test func retargetingABindingWritesTheNewCommand() throws {
        var edits: [Draft.Edit] = []
        let editor = try Self.editor(onChange: { edits.append($0) })
        var draft = try Draft(Self.bound)
        editor.show(draft)

        editor.rows[0].onSpelling?("move-window left")
        draft.apply(try #require(edits.first))

        #expect(draft.refusal == nil)
        #expect(draft.config.keys.first?.spelling == "move-window left")
        #expect(draft.rendered.contains("alt-h = \"move-window left\""))
    }

    /// A binding with a chord and no command is not something `[keys]` can hold.
    @Test func theComposerReachesTheDraftOnlyWhenItIsWhole() throws {
        var edits: [Draft.Edit] = []
        let editor = try Self.editor(onChange: { edits.append($0) })
        var draft = try Draft(Self.bound)
        editor.show(draft)

        try Self.pressAdd(editor)
        let composer = try #require(editor.composer)
        #expect(editor.rows.count == 4, "the half-built row joined the bound ones")

        composer.onChord?(KeyChord([.command, .option], .j))
        #expect(edits.isEmpty, "a chord with no command reached the draft")

        composer.onSpelling?("cycle-width")
        let edit = try #require(edits.first)
        // Spelled the canonical way — 🌐⌃⌥⇧⌘ — whichever order the modifiers were composed in.
        #expect(edit.key == "keys.alt-cmd-j")

        draft.apply(edit)
        #expect(draft.refusal == nil)
        #expect(draft.config.keys.last?.spelling == "cycle-width")
        #expect(editor.composer == nil, "the composer stayed open after committing")

        editor.show(draft)
        #expect(editor.rows.count == 5)
    }

    // Recording is a state the capsule wears, not one it disappears into

    /// Recording is the shortcut, and the chips are the floor.
    @Test func theChipsAndTheKeyPopUpSurviveRecording() throws {
        let bubble = ChordBubble()
        bubble.show(KeyChord([.option], .h))
        let before = Self.controls(in: bubble)

        bubble.record()
        let during = Self.controls(in: bubble)

        #expect(during.popUps.count == before.popUps.count, "the key popup went away while listening")
        #expect(Self.buttons(in: bubble).count == Self.buttons(in: bubble).count)
        for view in Self.buttons(in: bubble) + during.popUps {
            #expect(!view.isHiddenOrHasHiddenAncestor, "\(type(of: view)) hid itself while listening")
        }
        bubble.stopListening()
    }

    /// A press arriving after the click would carry whatever modifiers are physically held and overwrite
    /// what was just clicked.
    @Test func aHandOnAChipEndsTheRecording() throws {
        var reported: [KeyChord] = []
        let bubble = ChordBubble()
        bubble.onChord = { reported.append($0) }
        bubble.show(KeyChord([], .h))
        bubble.record()
        #expect(bubble.isListening)

        let chip = try #require(Self.buttons(in: bubble).first { $0.toolTip == "alt" })
        chip.state = .on
        _ = chip.target?.perform(chip.action, with: chip)

        #expect(!bubble.isListening, "a chip was clicked and the bubble went on listening")
        #expect(reported == [KeyChord([.option], .h)], "the hand's chord was not reported")
    }

    /// Caught on the way down: a menu runs its own event loop, so a recorder still installed would
    /// swallow the arrow keys used to walk it.
    @Test func openingTheKeyPopUpEndsTheRecording() throws {
        let bubble = ChordBubble()
        bubble.show(KeyChord([.option], .h))
        bubble.record()
        #expect(bubble.isListening)

        let popUp = try #require(Self.controls(in: bubble).popUps.first as? PressReportingPopUpButton)
        popUp.onPress?()
        #expect(!bubble.isListening, "the popup opened over a live recorder")
    }

    @Test func theComposerOpensListening() throws {
        let editor = try Self.editor()
        editor.show(try Draft(""))
        try Self.pressAdd(editor)
        let composer = try #require(editor.composer)
        #expect(composer.isListening)
    }

    @Test func aBindingCanBeBuiltEntirelyByHand() throws {
        var edits: [Draft.Edit] = []
        let editor = try Self.editor(onChange: { edits.append($0) })
        var draft = try Draft("")
        editor.show(draft)
        try Self.pressAdd(editor)
        let composer = try #require(editor.composer)

        let bubble = try #require(Self.chordBubble(in: composer.view))
        let chip = try #require(Self.buttons(in: bubble).first { $0.toolTip == "alt" })
        chip.state = .on
        _ = chip.target?.perform(chip.action, with: chip)
        #expect(!composer.isListening, "the hand took over and the bubble kept listening")
        #expect(composer.chord == nil, "modifiers alone were read as a chord")

        let popUp = try #require(Self.controls(in: bubble).popUps.first)
        let index = try #require(popUp.itemTitles.firstIndex(of: Keycap.label(for: .j)))
        popUp.selectItem(at: index)
        _ = popUp.target?.perform(popUp.action, with: popUp)
        #expect(composer.chord == KeyChord([.option], .j))
        #expect(edits.isEmpty, "a chord with no command reached the draft")

        composer.onSpelling?("cycle-width")
        draft.apply(try #require(edits.first))
        #expect(draft.refusal == nil)
        #expect(draft.rendered.contains("alt-j = \"cycle-width\""))
    }

    // Conflicts

    /// Caught before it reaches the draft, which would refuse the whole edit with a sentence at the foot
    /// of the slab, a long way from either bubble.
    @Test func twoSpellingsOfOneChordAreMarkedRatherThanSent() throws {
        var edits: [Draft.Edit] = []
        let editor = try Self.editor(onChange: { edits.append($0) })
        editor.show(try Draft(Self.bound))

        // Retype `alt-l` as a chord `alt-h` already holds — canonically the same hotkey.
        editor.rows[1].onChord?(KeyChord([.option], .h))
        #expect(edits.isEmpty, "a conflicting chord was sent to the draft")
    }

    @Test func aChordThatClashesWithNothingIsSent() throws {
        var edits: [Draft.Edit] = []
        let editor = try Self.editor(onChange: { edits.append($0) })
        editor.show(try Draft(Self.bound))

        editor.rows[1].onChord?(KeyChord([.option], .k))
        #expect(edits.count == 1)
        #expect(edits.first?.key == "keys.alt-k")
    }

    // The names are the user's
    //
    // Every fixture above is spelled canonically, so an editor that keyed its edits by
    // `KeyChord.description` would pass them all while doing nothing to a file written any other way.

    static let spelledOtherwise = """
    [keys]
    cmd-alt-h = "focus left"
    option-l = "focus right"
    """

    @Test func aBindingSpelledAnyOtherWayIsStillRemovable() throws {
        var edits: [Draft.Edit] = []
        let editor = try Self.editor(onChange: { edits.append($0) })
        var draft = try Draft(Self.spelledOtherwise)
        editor.show(draft)

        try Self.press(remove: editor.rows[0])
        // The file's own spelling, not the row's.
        #expect(try #require(edits.first).key == "keys.cmd-alt-h")

        draft.apply(try #require(edits.first))
        #expect(draft.refusal == nil)
        #expect(draft.isDirty, "the line was never found, so nothing was written")
        #expect(draft.config.keys.map(\.chord.description) == ["alt-l"])
    }

    @Test func aBindingSpelledAnyOtherWayIsStillRetargetable() throws {
        var edits: [Draft.Edit] = []
        let editor = try Self.editor(onChange: { edits.append($0) })
        var draft = try Draft(Self.spelledOtherwise)
        editor.show(draft)

        editor.rows[1].onSpelling?("cycle-width")
        draft.apply(try #require(edits.first))

        // Not a second line under a second spelling, which the schema would then refuse as one hotkey
        // set twice — a complaint naming a key the file does not contain.
        #expect(draft.refusal == nil)
        #expect(draft.rendered.contains("option-l = \"cycle-width\""))
        #expect(draft.config.keys.count == 2)
    }

    /// The file's old spelling was the user's, and the new chord is the panel's, so it lands canonical.
    @Test func aBindingSpelledAnyOtherWayIsStillRetypable() throws {
        var edits: [Draft.Edit] = []
        let editor = try Self.editor(onChange: { edits.append($0) })
        var draft = try Draft(Self.spelledOtherwise)
        editor.show(draft)

        editor.rows[0].onChord?(KeyChord([.control], .k))
        draft.apply(try #require(edits.first))

        #expect(draft.refusal == nil)
        #expect(draft.config.keys.map(\.chord.description) == ["ctrl-k", "alt-l"])
        #expect(draft.rendered.contains("[keys]\nctrl-k = \"focus left\""))
    }

    @Test func aBindingSpelledAnyOtherWayStillDemonstratesItsVerb() throws {
        let config = try Config.parse(Self.spelledOtherwise)
        #expect(Catalog.take(for: "keys.cmd-alt-h", config: config) != nil)
    }

    // Reconciliation

    @Test func showingTheSameBindingsKeepsTheSameRows() throws {
        let editor = try Self.editor()
        let draft = try Draft(Self.bound)
        editor.show(draft)
        let first = editor.rows

        editor.show(draft)
        #expect(zip(first, editor.rows).allSatisfy { $0 === $1 }, "a row was rebuilt for nothing")
    }

    /// The case chord-keyed matching alone would get wrong: the chord moved, so the row has to be found
    /// by position instead.
    @Test func aRenamedBindingKeepsItsRow() throws {
        let editor = try Self.editor()
        var draft = try Draft(Self.bound)
        editor.show(draft)
        let renamed = editor.rows[0]

        draft.apply(.rename("keys.alt-h", to: "keys.ctrl-alt-h"))
        editor.show(draft)

        #expect(editor.rows.first === renamed, "the renamed row was rebuilt")
        #expect(editor.rows.first?.chord?.description == "ctrl-alt-h")
    }

    @Test func anEditLeavesTheOtherRowsWhereTheyAreInTheHierarchy() throws {
        var edits: [Draft.Edit] = []
        let editor = try Self.editor(onChange: { edits.append($0) })
        var draft = try Draft(Self.bound)
        editor.show(draft)
        let stacks = editor.rows.map(\.view.superview)

        editor.rows[0].onSpelling?("move-window left")
        draft.apply(try #require(edits.first))
        editor.show(draft)

        #expect(zip(stacks, editor.rows).allSatisfy { $0 === $1.view.superview },
                "a row left the hierarchy for an edit that moved nothing")
        #expect(editor.rows.allSatisfy { $0.view.superview != nil })
    }

    /// The row that was marked never sees a draft round trip to restore what it said.
    @Test func resolvingAClashPutsTheOtherRowsSentenceBack() throws {
        let editor = try Self.editor()
        editor.show(try Draft(Self.bound))
        let summary = try #require(Self.labels(in: editor.rows[0].view).last)
        let resting = summary.stringValue

        editor.rows[1].onChord?(KeyChord([.option], .h))
        #expect(summary.stringValue == "That combination is already bound.")

        editor.rows[1].onChord?(KeyChord([.option], .k))
        #expect(summary.stringValue == resting, "the row kept a clash it no longer has")
    }

    static let boundReversed = """
    [keys]
    alt-space = "exec ghostty"
    alt-equal = "grow 100px"
    alt-l = "focus right"
    alt-h = "focus left"
    """

    /// Only the field editor can tell a reorder in place from a rebuild, since `reconcile` matches by
    /// chord and row identity survives either. So this needs a real window and a real first responder.
    @Test func reorderingTheListKeepsTheFieldUnderTheHand() throws {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1000, height: 800),
                              styleMask: [.titled], backing: .buffered, defer: false)
        let root = try #require(window.contentView)
        let slab = ControlSlab()
        root.addSubview(slab)
        NSLayoutConstraint.activate([
            slab.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            slab.topAnchor.constraint(equalTo: root.topAnchor),
        ])
        slab.select(section: try #require(ControlSlab.sections.firstIndex(of: .keys)))

        var draft = try Draft(Self.bound)
        slab.show(draft)
        slab.layoutSubtreeIfNeeded()
        window.makeKeyAndOrderFront(nil)

        let editor = try #require(slab.controls.compactMap { $0 as? KeysEditor }.first)
        let typing = try #require(editor.rows.last, "no row to put the hand on")
        let field = try #require(Self.controls(in: typing.view).fields.first,
                                 "the shell line has no field")
        #expect(window.makeFirstResponder(field), "the field would not take the keyboard")
        #expect(field.currentEditor() != nil, "nothing was being edited to begin with")

        try draft.reload(Self.boundReversed)
        slab.show(draft)

        #expect(editor.rows.first === typing, "the row moved by being rebuilt")
        #expect(editor.rows.map { $0.chord?.description }
                == ["alt-space", "alt-equal", "alt-l", "alt-h"])
        #expect(field.currentEditor() != nil,
                "the reorder ended the editing session in the row it moved")
        window.orderOut(nil)
    }

    /// A control whose result appears at the far end of a scrolling list is one nobody connects to what
    /// they just clicked.
    @Test func theComposerOpensAboveTheBoundRows() throws {
        let editor = try Self.editor()
        editor.show(try Draft(Self.many))
        try Self.pressAdd(editor)

        let composer = try #require(editor.composer)
        let stack = try #require(composer.view.superview as? NSStackView)
        #expect(stack.arrangedSubviews.first === composer.view,
                "the composer opened below \(stack.arrangedSubviews.count - 1) bound rows")
    }

    /// A row rebuilt at the moment the work is finished takes the control under the hand with it: for
    /// an `exec` line, the field the user was still typing in.
    @Test func committingTheComposerKeepsTheRowItWasBuiltIn() throws {
        var edits: [Draft.Edit] = []
        let editor = try Self.editor(onChange: { edits.append($0) })
        var draft = try Draft(Self.bound)
        editor.show(draft)

        try Self.pressAdd(editor)
        let composer = try #require(editor.composer)
        composer.onChord?(KeyChord([.command, .option], .j))
        composer.onSpelling?("exec ghostty")
        draft.apply(try #require(edits.first))
        editor.show(draft)

        #expect(draft.refusal == nil)
        #expect(editor.rows.last === composer, "the finished row was rebuilt from scratch")
        #expect(composer.view.superview != nil, "the finished row left the hierarchy")
    }

    @Test func aDiscardBringsTheRowsBack() throws {
        let editor = try Self.editor()
        var draft = try Draft(Self.bound)
        editor.show(draft)

        draft.apply(.unset("keys.alt-h"))
        editor.show(draft)
        #expect(editor.rows.count == 3)

        draft.discard()
        editor.show(draft)
        #expect(editor.rows.count == 4)
        #expect(editor.rows.first?.chord?.description == "alt-h")
    }

    @Test func aReloadShowsTheNewFile() throws {
        let editor = try Self.editor()
        var draft = try Draft(Self.bound)
        editor.show(draft)

        try draft.reload("[keys]\ncmd-j = \"cycle-height\"\n")
        editor.show(draft)
        #expect(editor.rows.map { $0.chord?.description } == ["cmd-j"])
    }

    // Hover

    @Test func hoveringABindingNamesItsOwnKey() throws {
        var hovered: [String] = []
        let editor = try Self.editor(onHover: { hovered.append($0) })
        editor.show(try Draft(Self.bound))

        (editor.rows[2].view as? RowView)?.onHover?()
        #expect(hovered == ["keys.alt-equal"])
    }

    // The keycap vocabulary

    @Test func everyKeyIsOfferedExactlyOnce() {
        let offered = Keycap.groups.flatMap(\.keys)
        #expect(Set(offered) == Set(Key.allCases))
        #expect(offered.count == Key.allCases.count)
    }

    @Test func everyKeyHasALabel() {
        for key in Key.allCases {
            #expect(!Keycap.label(for: key).isEmpty, "\(key.rawValue) has no label")
        }
        #expect(Keycap.glyph(for: .backspace) == "⌫")
        #expect(Keycap.glyph(for: .left) == "←")
        #expect(Keycap.label(for: .period) == ".")
        #expect(Keycap.label(for: .h) == "H")
    }

    /// A drawn chip among spelled ones is coloured by a different mechanism (`contentTintColor` reaches
    /// an image and never a title), so the two drift.
    @Test func everyModifierHasItsOwnGlyphAndAllOfThemAreText() {
        let glyphs = KeyModifiers.canonical.map { Keycap.glyph(for: $0.modifier) }
        #expect(glyphs == ["fn", "⌃", "⌥", "⇧", "⌘"])

        let bubble = ChordBubble()
        bubble.show(KeyChord([.option], .h))
        let chips = Self.buttons(in: bubble).filter { button in
            KeyModifiers.canonical.contains { $0.word == button.toolTip }
        }
        #expect(chips.count == 5)
        for chip in chips {
            #expect(chip.image == nil, "a chip is drawn rather than spelled and will colour differently")
            #expect(!chip.attributedTitle.string.isEmpty, "a chip carries no glyph")
        }
    }

    /// A held chip is not inked with the accent: AppKit draws a recessed button's on state with an
    /// accent-coloured fill, so an accent glyph on it is invisible, though only while the window is
    /// active.
    @Test func aChipsInkIsTheSystemsAndSaysWhetherItIsHeld() throws {
        let bubble = ChordBubble()
        bubble.show(KeyChord([.option], .h))
        let chips = Self.buttons(in: bubble).filter { button in
            KeyModifiers.canonical.contains { $0.word == button.toolTip }
        }
        let held = try #require(chips.first { $0.toolTip == "alt" })
        let unheld = try #require(chips.first { $0.toolTip == "cmd" })

        func ink(_ button: NSButton) -> NSColor? {
            button.attributedTitle.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor
        }
        #expect(ink(held) == .alternateSelectedControlTextColor)
        #expect(ink(held) != .controlAccentColor, "the glyph is the same colour as the fill under it")
        // Not `tertiaryLabelColor`: an unheld modifier is still a label to be read, and tertiary over a
        // dark chip on a dark panel is a glyph you have to hunt for.
        #expect(ink(unheld) == .secondaryLabelColor)
    }

    // The panel

    @Test func theKeysTabBuildsTheEditorAndShowsTheFile() throws {
        let slab = ControlSlab()
        let index = try #require(ControlSlab.sections.firstIndex(of: .keys))
        slab.select(section: index)
        slab.show(try Draft(Self.bound))

        let editor = try #require(slab.controls.compactMap { $0 as? KeysEditor }.first)
        #expect(slab.controls.count == 1, "the Keys tab carries something other than the editor")
        #expect(editor.rows.count == 4)

        slab.layoutSubtreeIfNeeded()
        for row in editor.rows {
            let frame = row.view.convert(row.view.bounds, to: slab)
            #expect(frame.width > 0 && frame.height > 0, "a binding row laid out at zero size")
        }
    }

    /// The panel is one height for every tab and eight bindings are twice the viewport, so a button
    /// after the last row is a button nobody can reach.
    @Test func theAddButtonIsAboveTheFoldOnAPopulatedFile() throws {
        let slab = ControlSlab()
        slab.select(section: try #require(ControlSlab.sections.firstIndex(of: .keys)))
        slab.show(try Draft(Self.many))
        slab.layoutSubtreeIfNeeded()

        let editor = try #require(slab.controls.compactMap { $0 as? KeysEditor }.first)
        let button = try #require(Self.buttons(in: editor.view).first { $0.title.contains("Add a binding") })
        let scroller = try #require(button.enclosingScrollView)
        let frame = button.convert(button.bounds, to: scroller.contentView)

        #expect(editor.rows.count == 8)
        #expect(scroller.contentView.bounds.intersects(frame),
                "the only way to add a binding is \(frame.minY - scroller.contentView.bounds.maxY) pt below the fold")
        // Above the rows rather than merely on screen: the list is what scrolls, and the button is not
        // part of it.
        let first = try #require(editor.rows.first).view
        #expect(frame.maxY <= first.convert(first.bounds, to: scroller.contentView).minY)
    }

    /// Twice what the viewport holds, which is an ordinary file.
    static let many = """
    [keys]
    alt-h = "focus left"
    alt-l = "focus right"
    alt-j = "focus down"
    alt-k = "focus up"
    alt-equal = "grow 100px"
    alt-minus = "shrink 10%"
    alt-f = "fullscreen toggle"
    alt-space = "exec ghostty"
    """

    /// One binding per argument shape, including the longest verb name the vocabulary offers and the
    /// address popup in the state that reveals its field.
    static let everyShape = """
    [keys]
    alt-c = "cycle-width"
    alt-1 = "focus-workspace 1"
    alt-2 = "focus-monitor 2"
    alt-equal = "grow 100px"
    cmd-alt-f = "fullscreen toggle"
    alt-space = "exec ghostty"
    alt-w = "move-workspace-to-monitor-and-focus next"
    """

    /// The bubble's width comes from the row, so a control sized by its own content breaks a required
    /// constraint: the well collapses and strands the ⊖, or it overruns and the ⊖ is drawn over.
    @Test func everyArgumentShapeFitsTheRowItIsGiven() throws {
        let slab = ControlSlab()
        slab.select(section: try #require(ControlSlab.sections.firstIndex(of: .keys)))
        slab.show(try Draft(Self.everyShape))
        slab.layoutSubtreeIfNeeded()

        let editor = try #require(slab.controls.compactMap { $0 as? KeysEditor }.first)
        let list = try #require(editor.rows.first?.view.superview)
        #expect(editor.rows.count == 7)

        var edges: Set<Int> = []
        for row in editor.rows {
            let spelling = row.spelling ?? "?"
            #expect(row.view.frame.width == list.frame.width,
                    "'\(spelling)' left its row \(list.frame.width - row.view.frame.width) pt short")

            let remove = try #require(Self.buttons(in: row.view).first {
                $0.image?.accessibilityDescription?.contains("Remove") == true
            }, "'\(spelling)' has no remove button")
            #expect(remove.convert(remove.bounds, to: row.view).maxX <= row.view.bounds.maxX + 0.5,
                    "'\(spelling)' pushed its ⊖ off the row")

            let bubble = try #require(Self.commandBubble(in: row.view))
            let box = bubble.convert(bubble.bounds, to: row.view)
            #expect(box.maxX <= remove.convert(remove.bounds, to: row.view).minX,
                    "'\(spelling)' runs its command bubble into the ⊖")
            edges.insert(Int(box.maxX.rounded()))
        }
        // The rows read as a column, which they only do if no shape moved the edge it shares.
        #expect(edges.count == 1, "the command bubbles end in \(edges.count) places: \(edges.sorted())")
    }

    // Poking the built views

    static func pressAdd(_ editor: KeysEditor) throws {
        let button = try #require(buttons(in: editor.view).first { $0.title.contains("Add a binding") })
        _ = button.target?.perform(button.action, with: button)
    }

    static func press(remove row: BindingRow) throws {
        let button = try #require(buttons(in: row.view).first {
            $0.image?.accessibilityDescription?.contains("Remove") == true
        })
        _ = button.target?.perform(button.action, with: button)
    }

    static func chordBubble(in view: NSView) -> ChordBubble? {
        if let bubble = view as? ChordBubble { return bubble }
        for child in view.subviews {
            if let found = chordBubble(in: child) { return found }
        }
        return nil
    }

    static func commandBubble(in view: NSView) -> CommandBubble? {
        if let bubble = view as? CommandBubble { return bubble }
        for child in view.subviews {
            if let found = commandBubble(in: child) { return found }
        }
        return nil
    }

    /// The plain labels in a row, in the order they are laid out — the last is the sentence under it.
    static func labels(in view: NSView) -> [NSTextField] {
        var found: [NSTextField] = []
        if let label = view as? NSTextField, !label.isEditable { found.append(label) }
        for child in view.subviews { found += labels(in: child) }
        return found
    }

    static func buttons(in view: NSView) -> [NSButton] {
        var found: [NSButton] = []
        if let button = view as? NSButton { found.append(button) }
        for child in view.subviews { found += buttons(in: child) }
        return found
    }

    static func controls(in view: NSView)
        -> (popUps: [NSPopUpButton], fields: [NSTextField], segments: [NSSegmentedControl]) {
        var popUps: [NSPopUpButton] = []
        var fields: [NSTextField] = []
        var segments: [NSSegmentedControl] = []
        func walk(_ view: NSView) {
            if let popUp = view as? NSPopUpButton { popUps.append(popUp) }
            else if let field = view as? NSTextField, field.isBezeled { fields.append(field) }
            else if let segment = view as? NSSegmentedControl { segments.append(segment) }
            for child in view.subviews { walk(child) }
        }
        walk(view)
        return (popUps, fields, segments)
    }
}
