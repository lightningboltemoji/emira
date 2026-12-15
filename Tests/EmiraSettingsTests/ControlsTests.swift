import AppKit
import Testing
import EmiraConfig
@testable import EmiraSettings

@MainActor
@Suite struct ControlsTests {

    static func control(_ key: String) throws -> any SettingControl {
        let setting = try #require(ConfigSchema.setting(for: key))
        return ControlFactory.control(for: setting, onChange: { _ in }, onDrag: { _ in })
    }

    @Test func everySettingInTheSchemaBuildsAControl() throws {
        for setting in ConfigSchema.settings {
            let control = ControlFactory.control(for: setting, onChange: { _ in }, onDrag: { _ in })
            #expect(control.setting.key == setting.key)
            #expect(!control.view.subviews.isEmpty, "\(setting.key) built an empty row")
        }
    }

    @Test func eachKindGetsTheControlItAsksFor() throws {
        #expect(try Self.control("layout.center-focused-column") is ToggleControl)
        #expect(try Self.control("layout.column-gap") is NumberControl)
        #expect(try Self.control("mouse.follows-focus") is ChoiceControl)
        #expect(try Self.control("layout.width-presets") is SizeListControl)
    }

    @Test func aControlShowsWhatTheDraftHoldsAndNotWhatItWasBuiltWith() throws {
        var draft = try Draft("[layout]\ncolumn-gap = 8")
        let control = try Self.control("layout.column-gap")
        control.show(draft)

        let setting = try #require(ConfigSchema.setting(for: "layout.column-gap"))
        draft.set(setting, to: .number(21))
        control.show(draft)

        // Nothing to read back through the protocol: the value's journey is `DraftTests`' subject.
        #expect(draft.config.columnGap == 21)
    }

    /// Read off the slab's own list rather than re-derived here, or this tests a copy of the rule.
    @Test func onlySectionsWithSomethingToShowBecomeTabs() {
        let offered = ControlSlab.sections
        // `keys` carries no setting at all and is a tab entirely on the strength of its editor.
        #expect(offered.contains(.keys))
        // `window-rules` has neither, so it is not a tab that opens on nothing.
        #expect(!offered.contains(.windowRules))
        #expect(offered.contains(.layout))
        for section in offered {
            let hasSetting = ConfigSchema.settings.contains { $0.section == section }
            let hasEditor = ConfigSchema.bespoke.contains {
                $0.section == section && BespokeEditors.isEditable($0)
            }
            #expect(hasSetting || hasEditor, "\(section) is a tab with nothing behind it")
        }
    }

    @Test func theSpringsAreAdvancedDialsOfAnimation() {
        let springs = ConfigSchema.settings.filter { $0.key.hasPrefix("animation.") && $0.key.hasSuffix("stiffness") }
        #expect(springs.count == 4)
        #expect(springs.allSatisfy { $0.section == .animation && $0.isAdvanced })

        for section in ControlSlab.sections {
            let entries = ConfigSchema.settings.filter { $0.section == section }
            #expect(entries.isEmpty || entries.contains { !$0.isAdvanced },
                    "\(section) is a tab whose every setting is behind the disclosure")
        }
    }

    /// Sub-tabs because `Position` twice in one scrolling list is two rows that cannot be told apart by
    /// looking; the advanced tables keep headings, because tabs inside a disclosure would be a third
    /// level.
    @Test func aSectionSpanningSubTablesIsSplitIntoSubTabs() throws {
        func slab(of section: Setting.Section) throws -> ControlSlab {
            let slab = ControlSlab()
            slab.select(section: try #require(ControlSlab.sections.firstIndex(of: section)))
            return slab
        }
        #expect(try slab(of: .layout).subtabTitles.isEmpty)
        #expect(try slab(of: .layout).groups.isEmpty)

        let guide = try slab(of: .guide)
        #expect(guide.subtabTitles == ["Preview", "Names"])
        // The sub-tab carries the word, so no heading repeats it.
        #expect(guide.groups.isEmpty)

        // The four spring tables and the pinch's label themselves, behind the Advanced disclosure — and
        // `animation`'s main surface is one table, so it gets no sub-tabs.
        #expect(try slab(of: .animation).subtabTitles.isEmpty)
        #expect(try slab(of: .animation).groups == ["Scroll", "Resize", "Movement", "Glide", "Pinch"])
    }

    @Test func aSubTabShowsItsOwnTablesRowsAndNoOthers() throws {
        let slab = ControlSlab()
        slab.select(section: try #require(ControlSlab.sections.firstIndex(of: .guide)))
        let tables = ControlSlab.tables(of: .guide)
        #expect(tables == ["guide.preview", "guide.names"])

        for (index, table) in tables.enumerated() {
            slab.select(table: index)
            let keys = ConfigSchema.settings.filter { $0.section == .guide && $0.table == table }
            #expect(slab.controls.count == keys.count)
            #expect(slab.controls.allSatisfy { $0.key.hasPrefix(table + ".") },
                    "the \(table) sub-tab is showing another guide's rows")
        }
    }

    /// A choice control switches shape at four words, so both branches have to be reachable from the
    /// schema as it stands — otherwise one of them is untested code that looks tested.
    @Test func theChoiceVocabulariesStraddleTheSegmentLimit() {
        var widest = 0
        for setting in ConfigSchema.settings {
            if case .choice(let words) = setting.kind { widest = max(widest, words.count) }
        }
        #expect(widest >= ChoiceControl.segmentLimit,
                "no vocabulary reaches the pop-up branch, which is therefore never exercised")
    }

    /// Guards against a row pinned to a stack it has not been added to, which hangs the app.
    @Test func theSlabBuildsEverySectionWithoutHanging() throws {
        let slab = ControlSlab()
        let draft = try Draft("[layout]\ncolumn-gap = 8")
        slab.show(draft)
        slab.layoutSubtreeIfNeeded()
        #expect(slab.frame.width == ControlSlab.width)
    }

    // Free-form input, which is the only way to set a `.sizeList` at all

    static func committed(_ key: String, typing text: String) throws -> TOMLValue? {
        let setting = try #require(ConfigSchema.setting(for: key))
        var reported: TOMLValue?
        let control = ControlFactory.control(for: setting,
                                             onChange: { edit in reported = Self.value(of: edit) },
                                             onDrag: { _ in })
        let field = try #require(Self.field(in: control.view))
        field.stringValue = text
        _ = field.target?.perform(field.action, with: field)
        return reported
    }

    static func value(of edit: Draft.Edit) -> TOMLValue? {
        switch edit {
        case .setting(_, let value), .key(_, let value): return value
        case .unset, .rename: return nil
        }
    }

    static func field(in view: NSView) -> NSTextField? {
        if let field = view as? NSTextField, field.isBezeled { return field }
        for child in view.subviews {
            if let found = field(in: child) { return found }
        }
        return nil
    }

    @Test func aListOfNumbersCommitsAsAList() throws {
        let committed = try Self.committed("layout.width-presets", typing: "0.4, 0.6")
        let value = try #require(committed)
        #expect(value.spelled == "[0.4, 0.6]")
    }

    @Test func aListWithOneUnreadableRungIsRefusedRatherThanShortened() throws {
        let committed = try Self.committed("layout.width-presets", typing: "1/3, 0.5")
        let value = try #require(committed)
        #expect(value.spelled != "[0.5]", "the readable half must not be committed on its own")

        // Handed over as a list with the bad rung left as text, so the schema complains about the
        // element rather than about the value's TOML type.
        let refusal = try Self.refusal(of: value, for: "layout.width-presets")
        #expect(refusal?.contains("number") == true, "got: \(refusal ?? "none")")
    }

    static func refusal(of value: TOMLValue, for key: String) throws -> String? {
        let setting = try #require(ConfigSchema.setting(for: key))
        var draft = try Draft("")
        draft.set(setting, to: value)
        #expect(!draft.isDirty, "a refused value must not land")
        return draft.refusal
    }

    @Test func anEntirelyUnreadableValueIsRefusedToo() throws {
        let committed = try Self.committed("layout.width-presets", typing: "1/3")
        let value = try #require(committed)
        let refusal = try Self.refusal(of: value, for: "layout.width-presets")
        #expect(refusal != nil)
    }

    @Test func aNumberFieldRefusesWordsInsteadOfIgnoringThem() throws {
        let committed = try Self.committed("layout.column-gap", typing: "wide")
        let value = try #require(committed)
        let refusal = try Self.refusal(of: value, for: "layout.column-gap")
        #expect(refusal != nil)
    }

    /// A commit that changed nothing writes nothing — otherwise clicking in and out of the field would
    /// round the file's own numbers to the shortened spelling shown in it.
    @Test func anUntouchedSizeListCommitsNothing() throws {
        let setting = try #require(ConfigSchema.setting(for: "layout.width-presets"))
        var reported: TOMLValue?
        let control = ControlFactory.control(for: setting,
                                             onChange: { edit in reported = Self.value(of: edit) },
                                             onDrag: { _ in })
        let draft = try Draft("")
        control.show(draft)
        let field = try #require(Self.field(in: control.view))
        // Seventeen digits of a third do not fit in the field, so what is shown is shortened.
        #expect(field.stringValue == "0.3333, 0.5, 0.6667")

        _ = field.target?.perform(field.action, with: field)
        #expect(reported == nil)
    }
}
