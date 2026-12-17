import Foundation
import Testing
import EmiraCore
@testable import EmiraConfig

// What being a table is for: the document it generates is the file it describes, and nothing can be
// added to `Config` without saying how it is configured.

@Suite struct ConfigSchemaTests {

    /// From this file rather than the working directory, since `swift test` is run from more than one
    /// place.
    static let root = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    /// `make example` runs this as the generator. CI never sets `EMIRA_UPDATE_GOLDEN`: a retry would go
    /// green with a modified tree.
    @Test func theGeneratedDocumentIsTheGoldenFile() throws {
        let file = Self.root.appendingPathComponent("config.example.toml")
        let updating = ProcessInfo.processInfo.environment["EMIRA_UPDATE_GOLDEN"]
        if let updating, !updating.isEmpty {
            try ConfigSchema.document.write(to: file, atomically: true, encoding: .utf8)
            return
        }
        let golden = try String(contentsOf: file, encoding: .utf8)
        #expect(ConfigSchema.document == golden, """
        config.example.toml is stale. Run `make example` to regenerate it, and read the diff.
        """)
    }

    /// The four hand-written blocks included, whose spellings nothing else checks.
    @Test func theDocumentParses() throws {
        _ = try Config.parse(ConfigSchema.document)
    }

    /// The four sections with no default are copied across: no chord is bound, no rule exists and no
    /// display or drawer is named until asked.
    @Test func theDocumentSaysNothingButTheDefaults() throws {
        let parsed = try Config.parse(ConfigSchema.document)
        var expected = Config()
        expected.keys = parsed.keys
        expected.windowRules = parsed.windowRules
        expected.displays = parsed.displays
        expected.drawerRules = parsed.drawerRules
        #expect(parsed == expected)

        #expect(parsed.keys.count == 6)
        #expect(parsed.windowRules.count == 5)
        #expect(parsed.displays.count == 2)
        #expect(parsed.drawerRules.count == 1)
    }

    /// A setting's help is read back across the comment lines the document wraps it onto.
    @Test func everySettingIsWrittenDown() {
        let unwrapped = ConfigSchema.document.replacingOccurrences(of: "\n# ", with: " ")
        for setting in ConfigSchema.settings {
            #expect(ConfigSchema.document.contains("\(setting.name) = "),
                    "\(setting.key) is missing from the generated document")
            #expect(unwrapped.contains(setting.help),
                    "\(setting.key)'s help is missing from the generated document")
        }
    }

    // Every field of `Config` has a config story

    /// The compiler can't check that a field is reachable from the file, so this suite does.
    static func fields(of config: Config) -> [String: String] {
        Dictionary(uniqueKeysWithValues: Mirror(reflecting: config).children.compactMap { child in
            child.label.map { ($0, String(describing: child.value)) }
        })
    }

    /// Empty, and that is the claim. A field added here needs a reason in writing, and the bar is that
    /// the file genuinely may not decide it.
    static let notKeys: Set<String> = []

    /// A file that disagrees with every default, built off the schema and the bespoke list: any field
    /// of `Config` still at its default after reading it has no way to be configured.
    @Test func everyFieldOfConfigIsCoveredClaimedOrExcluded() throws {
        var tables: [(name: String, lines: [String])] = []
        for setting in ConfigSchema.settings {
            let value = Self.disagreeing(with: setting)
            #expect(value.spelled != setting.defaultValue.spelled,
                    "\(setting.key)'s generated value is its default, so it proves nothing")
            if tables.last?.name != setting.table { tables.append((setting.table, [])) }
            tables[tables.endIndex - 1].lines.append("\(setting.name) = \(value.spelled)")
        }
        for surface in ConfigSchema.bespoke {
            guard let table = surface.table,
                  let i = tables.firstIndex(where: { $0.name == table }) else { continue }
            tables[i].lines.append(surface.sample)
        }
        let blocks = ConfigSchema.bespoke.filter { $0.table == nil }.map(\.sample)
        let text = (tables.map { "[\($0.name)]\n\($0.lines.joined(separator: "\n"))" } + blocks)
            .joined(separator: "\n\n") + "\n"

        let config = try Config.parse(text)
        let defaults = Self.fields(of: Config())
        let unchanged = Set(Self.fields(of: config).filter { defaults[$0.key] == $0.value }.keys)

        #expect(unchanged == Self.notKeys, """
        These fields of Config came back at their default from a file that disagrees with every \
        setting the schema knows: \(unchanged.subtracting(Self.notKeys).sorted()). Each needs a schema \
        entry, an entry on `ConfigSchema.bespoke`, or a line in `notKeys` saying why it isn't a setting.
        """)
    }

    // The bespoke list

    /// The reason is checked because it is the only thing standing between "the table cannot describe
    /// this" and "nobody got round to it".
    @Test func everyBespokeSurfaceIsDescribed() {
        for surface in ConfigSchema.bespoke {
            #expect(!surface.label.isEmpty, "\(surface.key) has no label")
            #expect(surface.help.hasSuffix("."), "\(surface.key)'s help is not a sentence")
            #expect(surface.reason.count > 40, "\(surface.key)'s reason does not say anything")
        }
        // A list that grows is the table quietly giving up on being one. Five: two of them are the
        // same shape, a partial table per name, over [layout] and over [drawers].
        #expect(ConfigSchema.bespoke.count <= 5)
    }

    /// A row placed after a dial would be inside the advanced group in the panel and outside it in the
    /// document.
    @Test func everySurfacesPlacementNamesSomethingItCanFollow() throws {
        for surface in ConfigSchema.bespoke {
            guard let after = surface.after else {
                #expect(surface.table == nil || surface.section != .layout,
                        "\(surface.key) has a table but no key to follow, so it lands at the end")
                continue
            }
            let anchor = try #require(ConfigSchema.setting(for: after),
                                      "\(surface.key) follows `\(after)`, which is not a setting")
            #expect(anchor.table == surface.table, "\(surface.key) follows a key in another table")
            #expect(anchor.section == surface.section, "\(surface.key) follows a key in another section")
            #expect(!anchor.isAdvanced, "\(surface.key) follows a dial behind the disclosure")
        }
    }

    /// Two entries for one key would be two opinions about what writes it.
    @Test func aSurfaceIsNotAlsoASetting() {
        for surface in ConfigSchema.bespoke {
            #expect(ConfigSchema.setting(for: surface.key) == nil,
                    "\(surface.key) is on both lists")
        }
    }

    /// Every surface's sample actually sets something, which is what makes the coverage test above a
    /// proof rather than a shape.
    @Test func everyBespokeSampleParsesAndChangesSomething() throws {
        for surface in ConfigSchema.bespoke {
            let text = surface.table.map { "[\($0)]\n\(surface.sample)" } ?? surface.sample
            let config = try Config.parse(text)
            #expect(config != Config(), "\(surface.key)'s sample changes nothing")
        }
    }

    /// A legal value that isn't the default, built off the entry's `kind` alone, so a new setting is
    /// exercised without being named.
    static func disagreeing(with setting: Setting) -> TOMLValue {
        switch setting.kind {
        case .toggle:
            return .bool(setting.defaultValue.spelled != "true")
        case .number:
            // One more than the default clears either bound, since the default already does.
            return .number((Double(setting.defaultValue.spelled) ?? 0) + 1)
        case .choice(let words):
            let other = words.first { TOMLValue.string($0).spelled != setting.defaultValue.spelled }
            return .string(other ?? "")
        case .sizeList:
            return .array([.number(0.25)])
        }
    }

    // A value from a word

    /// What makes `emira config get` and `emira config set` one vocabulary.
    @Test func everySettingReadsBackWhateverItPrints() throws {
        for setting in ConfigSchema.settings {
            for value in [setting.defaultValue, Self.disagreeing(with: setting)] {
                let read = try setting.value(from: value.spelled)
                #expect(read.spelled == value.spelled, "\(setting.key) did not read back \(value.spelled)")
            }
            #expect(setting.isDefault(try setting.value(from: setting.defaultValue.spelled)))
        }
    }

    /// The file's own sentence rather than a second one written for the command line.
    @Test func aWordThatIsNotTheKindIsRefusedInTheFilesWords() throws {
        func refusal(_ key: String, _ text: String) -> String? {
            guard let setting = ConfigSchema.setting(for: key) else { return "no such setting" }
            do {
                _ = try setting.value(from: text)
                return nil
            } catch let error as ConfigSyntaxError {
                return error.message
            } catch {
                return "\(error)"
            }
        }
        #expect(refusal("layout.column-gap", "eight") == "'layout.column-gap' must be a number, not a string")
        #expect(refusal("layout.column-gap", "-5") == "'layout.column-gap' must be at least 0")
        #expect(refusal("animation.scroll.stiffness", "0")
                == "'animation.scroll.stiffness' must be greater than 0")
        #expect(refusal("layout.center-focused-column", "yes")
                == "'layout.center-focused-column' must be true or false, not a string")
        #expect(refusal("focus.system-events", "adopt")
                == "'focus.system-events' must be \"respect\" or \"on-screen\" or \"ignore\", not \"adopt\"")
        #expect(refusal("layout.width-presets", "") == "'layout.width-presets' must list at least one width")
        #expect(refusal("layout.width-presets", "0.5 wide")
                == "'layout.width-presets' must be a number, not a string")
    }

    /// A shell eats the quotes the file wants and splits a list on its spaces, so a word arrives in
    /// spellings the file would never carry — and every one of them means the same value.
    @Test func aWordIsReadAsATerminalHandsItOver() throws {
        let choice = try #require(ConfigSchema.setting(for: "focus.system-events"))
        for spelling in ["ignore", "\"ignore\"", "'ignore'"] {
            #expect(try choice.value(from: spelling).spelled == "\"ignore\"")
        }
        let list = try #require(ConfigSchema.setting(for: "layout.width-presets"))
        for spelling in ["[0.5, 1]", "0.5, 1", "0.5 1", "0.5,1"] {
            #expect(try list.value(from: spelling).spelled == "[0.5, 1]")
        }
    }

    /// The sections the table doesn't describe are edited as blocks, not one value at a time.
    @Test func onlyTheTablesOwnKeysResolve() {
        for setting in ConfigSchema.settings {
            #expect(ConfigSchema.setting(for: setting.key)?.key == setting.key)
        }
        #expect(ConfigSchema.setting(for: "layout.colum-gap") == nil)
        #expect(ConfigSchema.setting(for: "layout") == nil)
        #expect(ConfigSchema.setting(for: "keys.alt-h") == nil)
        #expect(ConfigSchema.setting(for: "window-rules") == nil)
    }

    // The table's own shape

    /// Listed by hand, `Kind` having associated values and so no `CaseIterable`: a fifth case must be
    /// added to the list as well as to the switch, or it goes unchecked.
    @Test func everyKindCaseServesASetting() {
        var uses: [String: Int] = [:]
        for setting in ConfigSchema.settings {
            let name: String
            switch setting.kind {
            case .toggle:   name = "toggle"
            case .number:   name = "number"
            case .choice:   name = "choice"
            case .sizeList: name = "sizeList"
            }
            uses[name, default: 0] += 1
        }
        for kind in ["toggle", "number", "choice", "sizeList"] {
            #expect(uses[kind, default: 0] > 0, "\(kind) serves no setting — it is a shape nothing spells")
        }
    }

    /// A duplicate would be dead code: `take` is destructive, so the first one wins and nothing says so.
    @Test func everyKeyIsDistinctAndSitsInADeclaredTable() {
        var seen: Set<String> = []
        for setting in ConfigSchema.settings {
            #expect(seen.insert(setting.key).inserted, "\(setting.key) appears twice in the table")
            #expect(ConfigSchema.tables.contains(setting.table))
        }
    }
}
