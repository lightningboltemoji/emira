import Testing
import EmiraConfig
import EmiraCore
@testable import EmiraSettings

@Suite struct CatalogTests {

    @Test func everySettingIsDemonstratedOrSaysWhyNot() {
        var orphans: [String] = []
        for setting in ConfigSchema.settings {
            if Catalog.notDemonstrable[setting.key] != nil { continue }
            if Catalog.take(for: setting.key, config: Config()) == nil { orphans.append(setting.key) }
        }

        #expect(orphans.isEmpty, """
        These settings have no take and are not on `Catalog.notDemonstrable`: \(orphans.sorted()). \
        Either give it a demonstration or name it on the list with a reason — a control with no picture \
        is honest, a picture that mimes one is not.
        """)
    }

    @Test func theNotDemonstrableListIsShortAndReal() {
        // Every entry has to be a setting the schema actually knows, or the list is protecting a typo.
        for key in Catalog.notDemonstrable.keys {
            #expect(ConfigSchema.setting(for: key) != nil,
                    "`\(key)` is on notDemonstrable but is not a setting")
        }
        // A list of reasons that grows is a plan going quiet about what it can't show. Three: no cover,
        // one workspace, no drawer coming or going.
        #expect(Set(Catalog.notDemonstrable.values).count <= 3)
    }

    /// A key renamed in the schema but not in the catalog falls back to its section's still set, which
    /// the orphan check can't tell from a setting that is only geometry. So every key the catalog spells
    /// has to be one the file can hold.
    @Test func everyKeyTheCatalogSpellsIsReal() throws {
        let source = ImportFenceTests.root.appending(path: "Sources/EmiraSettings/Catalog.swift")
        let text = try String(contentsOf: source, encoding: .utf8)
        let sections = Setting.Section.allCases.map(\.rawValue) + ["trackpad"]
        let pattern = try Regex("\"((?:\(sections.joined(separator: "|")))\\.[a-z.-]+)\"")
        let spelled = text.matches(of: pattern).map { String(text[$0.range].dropFirst().dropLast()) }
        #expect(spelled.count > 20, "the scan found almost nothing — it's checking nothing")
        for key in spelled {
            let real = ConfigSchema.setting(for: key) != nil
                || ConfigSchema.bespoke.contains { key.hasPrefix($0.key) }
            #expect(real, "Catalog.swift spells `\(key)`, which is not a key the file can hold")
        }
    }

    @Test func aSettingWithNoTakeOfItsOwnFallsBackToItsSectionsSet() throws {
        let take = try #require(Catalog.take(for: "layout.column-gap", config: Config()))
        #expect(take.isStatic)
        #expect(take.scene == Scenes.threeColumns)
    }

    @Test func settingsThatShareASectionShareTheirSet() throws {
        // Crossing from one row to the next moves no window at all.
        let gap = try #require(Catalog.take(for: "layout.column-gap", config: Config()))
        let window = try #require(Catalog.take(for: "layout.window-gap", config: Config()))
        #expect(gap.scene == window.scene)
        #expect(gap.isStatic && window.isStatic)
    }


    @Test func onlyTheOuterGapEdgeUnderTheHandIsMarked() throws {
        // Four controls on one row, so the mock has to say which one — and only that one.
        for edge in Mark.Edge.allCases {
            let take = try #require(Catalog.take(for: "layout.outer-gap-\(edge.rawValue)", config: Config()))
            #expect(take.mark == .outerGap(edge))
            // Wide, always: the value is measured from the screen's own edges, and a frame that lost
            // them would lose the setting.
            #expect(take.camera == .wide)
        }
    }

    @Test func aSettingThatIsPureGeometryDrawsNoFocusRing() throws {
        // A gap is the same number whichever window is focused, so a ring would give the eye a subject
        // the setting does not have.
        let geometry = ["layout.column-gap", "layout.window-gap"]
            + Mark.Edge.allCases.map { "layout.outer-gap-\($0.rawValue)" }
        for key in geometry {
            let take = try #require(Catalog.take(for: key, config: Config()))
            #expect(!take.showsFocus, "\(key) has no attachment to focus and should not ring one")
        }
        for key in ["layout.center-focused-column", "layout.width-presets", "focus.follows-pointer"] {
            #expect(try #require(Catalog.take(for: key, config: Config())).showsFocus)
        }
    }

    @Test func aRowWithNothingToShowHoldsTheStage() {
        #expect(Catalog.take(for: "animation.hold-timeout", config: Config()) == nil)
    }

    @Test func aSettingThatIsBehaviourCarriesBeats() throws {
        let take = try #require(Catalog.take(for: "focus.system-events", config: Config()))
        #expect(!take.isStatic)
        // A spring with nothing to animate shows nothing.
        let spring = try #require(Catalog.take(for: "animation.spring.stiffness", config: Config()))
        #expect(!spring.isStatic)
    }

    @Test func aNotDemonstrableSettingHasNoTakeAtAll() {
        for key in Catalog.notDemonstrable.keys {
            #expect(Catalog.take(for: key, config: Config()) == nil, "`\(key)` is on the list but answers a take")
        }
    }

    @Test func aKeyTheSchemaDoesNotKnowHasNoTake() {
        #expect(Catalog.take(for: "layout.colum-gap", config: Config()) == nil)
    }

    @Test func everyTakesBeatsFallInsideItsOwnLoop() {
        for setting in ConfigSchema.settings {
            guard let take = Catalog.take(for: setting.key, config: Config()), !take.isStatic else { continue }
            for (at, _) in take.beats {
                #expect(at >= 0 && at < take.period,
                        "\(setting.key)'s beat at \(at)s is outside its \(take.period)s loop")
            }
        }
    }

    @Test func everyTakeEndsWhereItStarted() {
        // Compared as frames rather than as sets: `cycleWidth` runs its preset index on unbounded and
        // `PresetCycle` wraps it at resolution, so a take that cycles a column all the way round ends on
        // a different index and the same geometry.
        let config = Config()
        let area = PreviewModelTests.workingArea
        for setting in ConfigSchema.settings {
            guard let take = Catalog.take(for: setting.key, config: Config()), !take.isStatic else { continue }
            let start = PreviewModel.state(of: take, at: 0, config: config, workingArea: area)
            let end = PreviewModel.state(of: take, at: take.period - 1e-6,
                                         config: config, workingArea: area)
            #expect(end.frames == start.frames,
                    "\(setting.key)'s take does not return to its own start")
            #expect(end.scene.focus == start.scene.focus,
                    "\(setting.key)'s take ends on a different window than it began on")
        }
    }

    @Test func everySectionAnswersASet() {
        for section in Setting.Section.allCases {
            #expect(!Catalog.take(for: section).scene.columns.isEmpty)
        }
    }

    // The bindings
    //
    // The list of excused verbs is longer than the settings' and is meant to be: the mock is one
    // display showing one workspace, and a third of the vocabulary is about the others.

    static func everyVerbBound() throws -> Config {
        let spellings = Vocabulary.verbs.map { verb -> String in
            switch verb.argument {
            case .none:                    return verb.name
            case .words(let words, _):     return "\(verb.name) \(words[0])"
            case .address(let words, _, _): return "\(verb.name) \(words[0])"
            case .magnitude(let units):    return "\(verb.name) 100\(units[0])"
            case .line(_, let example, _), .name(_, let example, _): return "\(verb.name) \(example)"
            }
        }
        // One chord per verb: a letter, then the same letter with shift once the alphabet runs out.
        let letters = "abcdefghijklmnopqrstuvwxyz".map(String.init)
        let chords = letters.map { "ctrl-alt-\($0)" } + letters.map { "ctrl-alt-shift-\($0)" }
        let lines = zip(chords, spellings).map { "\($0.0) = \"\($0.1)\"" }
        #expect(lines.count == Vocabulary.verbs.count, "not every verb got a chord")
        return try Config.parse("[keys]\n" + lines.joined(separator: "\n") + "\n")
    }

    @Test func everyVerbIsDemonstratedOrSaysWhyNot() throws {
        let config = try Self.everyVerbBound()
        var orphans: [String] = []
        for binding in config.keys {
            let verb = String(binding.spelling.prefix { !$0.isWhitespace })
            if Catalog.notDemonstrableVerbs[verb] != nil { continue }
            if Catalog.take(for: "keys.\(binding.chord)", config: config) == nil { orphans.append(verb) }
        }
        #expect(orphans.isEmpty, """
        These verbs have no take and are not on `Catalog.notDemonstrableVerbs`: \(orphans.sorted()). \
        Either give it a demonstration or name it with what a take would have had to invent — a row \
        with only its sentence under it is honest, a picture that mimes one is not.
        """)
    }

    /// A bare list would be a licence to forget.
    @Test func everyReasonNamesARealVerbAndSaysSomething() {
        let named = Set(Vocabulary.verbs.map(\.name))
        for (verb, reason) in Catalog.notDemonstrableVerbs {
            #expect(named.contains(verb), "`\(verb)` is on the list but is not a verb")
            #expect(reason.count > 80, "`\(verb)`'s reason does not say what a take would have to invent")
        }
    }

    /// Being on both is how a demonstration quietly stops being watched.
    @Test func noVerbIsBothDemonstratedAndExcused() throws {
        let config = try Self.everyVerbBound()
        for binding in config.keys {
            let verb = String(binding.spelling.prefix { !$0.isWhitespace })
            guard Catalog.notDemonstrableVerbs[verb] != nil else { continue }
            #expect(Catalog.take(for: "keys.\(binding.chord)", config: config) == nil,
                    "`\(verb)` is excused and demonstrated at the same time")
        }
    }

    @Test func aBindingsTakeNamesTheCommandItRuns() throws {
        let config = try Config.parse("[keys]\nalt-h = \"focus left\"\n")
        let take = try #require(Catalog.take(for: "keys.alt-h", config: config))
        let cues = take.beats.compactMap { beat -> Cue? in
            if case .cue(let cue) = beat.beat { return cue }
            return nil
        }
        #expect(cues.first?.glyph == .command("focus left"))
        // …and it comes down again, so the badge is a moment rather than a label on the mock.
        #expect(take.beats.contains { beat in
            if case .cue(nil) = beat.beat { return true }
            return false
        })
    }

    @Test func retargetingABindingRetargetsItsDemonstration() throws {
        let before = try Config.parse("[keys]\nalt-h = \"focus left\"\n")
        let after = try Config.parse("[keys]\nalt-h = \"cycle-width\"\n")
        let one = try #require(Catalog.take(for: "keys.alt-h", config: before))
        let two = try #require(Catalog.take(for: "keys.alt-h", config: after))
        #expect(one.scene != two.scene, "two verbs demonstrated over the same set")
    }

    /// `nil` holds the stage, so a half-built row in the composer leaves whatever was playing alone.
    @Test func aChordTheFileDoesNotCarryHoldsTheStage() throws {
        let config = try Config.parse("[keys]\nalt-h = \"focus left\"\n")
        #expect(Catalog.take(for: "keys.cmd-j", config: config) == nil)
    }

    /// The badge is part of where it started: a cue still up when the take restarts is lowered by
    /// nothing, so it cuts at the seam rather than landing.
    @Test func everyBindingTakeReturnsToItsOwnStart() throws {
        let config = try Self.everyVerbBound()
        let area = PreviewModelTests.workingArea
        for binding in config.keys {
            guard let take = Catalog.take(for: "keys.\(binding.chord)", config: config),
                  !take.isStatic else { continue }
            let start = PreviewModel.state(of: take, at: 0, config: config, workingArea: area)
            let end = PreviewModel.state(of: take, at: take.period - 1e-6,
                                         config: config, workingArea: area)
            #expect(end.frames == start.frames,
                    "\(binding.spelling)'s take does not return to its own start")
            #expect(end.scene.cue == nil,
                    "\(binding.spelling)'s badge is still up when its loop wraps")
        }
    }

    /// A beat at or past the period never plays at all.
    @Test func everyBindingTakesBeatsFallInsideItsOwnLoop() throws {
        let config = try Self.everyVerbBound()
        for binding in config.keys {
            guard let take = Catalog.take(for: "keys.\(binding.chord)", config: config),
                  !take.isStatic else { continue }
            for (at, _) in take.beats {
                #expect(at >= 0 && at < take.period,
                        "\(binding.spelling)'s beat at \(at)s is outside its \(take.period)s loop")
            }
        }
    }

    /// A ladder is as long as the preset list, so a single width preset is a 1.8 s loop against a 1.1 s
    /// dwell. The dwell shortens to fit rather than the badge outliving it.
    @Test func aBadgeOnAShortLoopStillComesDownInsideIt() throws {
        let config = try Config.parse("""
        [layout]
        width-presets = [0.5]

        [keys]
        alt-c = "cycle-width"
        """)
        let take = try #require(Catalog.take(for: "keys.alt-c", config: config))
        let lowered = try #require(take.beats.first { beat in
            if case .cue(nil) = beat.beat { return true }
            return false
        }, "a short loop dropped the badge rather than shortening it")

        #expect(lowered.at < take.period, "the badge is still up when the loop restarts")
        #expect(take.period - lowered.at >= Take.badgeTail, "the badge stops rather than lands")
    }
}
