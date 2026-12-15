import Foundation
import Testing
@testable import EmiraCore

@Suite struct WindowRuleMatchingTests {

    private func name(_ c: Character) -> WorkspaceName { WorkspaceName(c)! }

    /// A window with no anchor — the four metadata matchers never read one.
    private func window(_ bundleId: String, _ title: String = "") -> WindowArrival {
        WindowArrival(bundleId: bundleId, title: title)
    }

    @Test func everySetMatcherMustAgree() {
        let rule = WindowRule(appId: "com.tinyspeck.slackmacgap", title: "Slack", workspace: name("3"))
        #expect(rule.matches(window("com.tinyspeck.slackmacgap", "Slack")))
        #expect(!rule.matches(window("com.tinyspeck.slackmacgap", "Huddle")))
        #expect(!rule.matches(window("com.apple.Safari", "Slack")))
    }

    @Test func anUnsetMatcherSaysNothing() {
        let rule = WindowRule(appId: "com.apple.Safari", workspace: name("2"))
        #expect(rule.matches(window("com.apple.Safari")))
        #expect(rule.matches(window("com.apple.Safari", "anything at all")))
    }

    @Test func theExactMatchersAreExactAndTheRegexesAreNot() {
        let exact = WindowRule(title: "Huddle", workspace: name("4"))
        #expect(exact.matches(window("x", "Huddle")))
        #expect(!exact.matches(window("x", "Huddle — general")))

        let loose = WindowRule(titleRegex: "Huddle", workspace: name("4"))
        #expect(loose.matches(window("x", "Huddle — general")))
        #expect(loose.matches(window("x", "in a Huddle")))

        let anchored = WindowRule(appIdRegex: #"^com\.apple\."#, workspace: name("4"))
        #expect(anchored.matches(window("com.apple.Safari")))
        #expect(!anchored.matches(window("org.com.apple.fake")))
    }

    /// The config reader refuses such a rule, so only code can build one.
    @Test func aRuleThatConstrainsNothingMatchesNothing() {
        let empty = WindowRule(workspace: name("3"))
        #expect(!empty.hasMatcher)
        #expect(!empty.matches(window("com.apple.Safari", "anything")))
    }

    /// Refused at parse time too, so only code can build one.
    @Test func anUncompilablePatternMatchesNothing() {
        let broken = WindowRule(appIdRegex: "com.(apple", workspace: name("3"))
        #expect(!broken.matches(window("com.apple.Safari")))
    }

    @Test func laterMatchesOverrideEarlierOnesFieldByField() {
        let rules = [
            WindowRule(appIdRegex: "^com\\.apple\\.", workspace: name("2")),
            WindowRule(appId: "com.apple.Safari", workspace: name("5")),
        ]
        #expect(WindowRules.outcome(for: window("com.apple.Safari"), in: rules).workspace == name("5"))
        #expect(WindowRules.outcome(for: window("com.apple.Mail"), in: rules).workspace == name("2"))
        #expect(WindowRules.outcome(for: window("com.tinyspeck.slackmacgap"), in: rules)
                .workspace == nil)
    }

    @Test func actionsFromDifferentMatchingRulesCombine() {
        let rules = [
            WindowRule(appIdRegex: "^com\\.apple\\.", width: .proportion(0.5)),
            WindowRule(appId: "com.apple.Safari", workspace: name("5")),
            WindowRule(titleRegex: "^Inspector", float: true),
        ]
        let safari = WindowRules.outcome(for: window("com.apple.Safari", "emira"), in: rules)
        #expect(safari == RuleOutcome(workspace: name("5"), width: .proportion(0.5)))

        // Two rules, two different fields, both applied — the apple-wide width and the title's float.
        let inspector = WindowRules.outcome(for: window("com.apple.Mail", "Inspector"), in: rules)
        #expect(inspector == RuleOutcome(float: true, width: .proportion(0.5)))

        // …and a window matching only the last one carries only its field.
        let other = WindowRules.outcome(for: window("com.test.app", "Inspector"), in: rules)
        #expect(other == RuleOutcome(float: true))
    }

    @Test func precedenceIsPositionalAndNotCleverAboutIt() {
        let rules = [
            WindowRule(appId: "com.apple.Safari", workspace: name("5")),
            WindowRule(appIdRegex: "^com\\.apple\\.", workspace: name("2")),
        ]
        #expect(WindowRules.outcome(for: window("com.apple.Safari"), in: rules).workspace == name("2"))
    }
}

@Suite struct WindowRuleRelativeMatchingTests {

    private static let editor = WindowArrival.Anchor(
        bundleId: "com.jetbrains.intellij", frame: Rect(x: 0, y: 0, width: 2560, height: 1440))

    private func opening(_ width: Double, _ height: Double,
                         by bundleId: String = "com.jetbrains.intellij",
                         from anchor: WindowArrival.Anchor? = editor) -> WindowArrival {
        WindowArrival(bundleId: bundleId, title: "",
                      frame: Rect(x: 0, y: 0, width: width, height: height), from: anchor)
    }

    @Test func smallerThanFocusedSeparatesAPromptFromASecondWindow() {
        let rule = WindowRule(smallerThanFocused: 0.2, float: true)
        #expect(rule.matches(opening(400, 120)))            // 0.156 × 0.083
        #expect(!rule.matches(opening(1100, 900)))          // 0.43  × 0.63
    }

    /// Not area: a shape the strip can already hold needs no size invented for it, however little of the
    /// screen it covers.
    @Test func bothDimensionsAreRequired() {
        let rule = WindowRule(smallerThanFocused: 0.2, float: true)
        #expect(!rule.matches(opening(200, 1400)))          // narrow, but full height
        #expect(!rule.matches(opening(2400, 100)))          // short, but full width
    }

    /// The threshold is read against the anchor and not the screen, which is what makes it mean
    /// "how violently would tiling distort this" rather than "how big is it".
    @Test func theSameWindowMatchesOrNotDependingOnWhatItOpenedBeside() {
        let rule = WindowRule(smallerThanFocused: 0.2, float: true)
        let third = WindowArrival.Anchor(bundleId: "com.jetbrains.intellij",
                                         frame: Rect(x: 0, y: 0, width: 853, height: 1440))
        #expect(rule.matches(opening(400, 120)))
        // 400 of 853 is 0.47 — with that much screen unclaimed, a column beside it costs nothing.
        #expect(!rule.matches(opening(400, 120, from: third)))
    }

    @Test func roleMatchesWhatMacOSSaysTheWindowIs() {
        let rule = WindowRule(role: .dialog, float: true)
        #expect(rule.matches(WindowArrival(bundleId: "com.example.vpn", title: "Sign in", role: .dialog)))
        #expect(!rule.matches(WindowArrival(bundleId: "com.example.vpn", title: "Sign in", role: .panel)))
        #expect(!rule.matches(WindowArrival(bundleId: "com.example.vpn", title: "Sign in")))
    }

    /// A float is not placed and a foreign window is never re-levelled, so a surprise window from a
    /// background app is exactly the one emira must leave on the strip.
    @Test func fromFocusedAppSeparatesTheAppsOwnWindowFromASurprise() {
        let rule = WindowRule(fromFocusedApp: true, float: true)
        #expect(rule.matches(opening(400, 120)))
        #expect(!rule.matches(opening(400, 120, by: "com.apple.Console")))

        // …and `false` is the other half of the tri-state, not a synonym for unset.
        let inverted = WindowRule(fromFocusedApp: false, float: true)
        #expect(!inverted.matches(opening(400, 120)))
        #expect(inverted.matches(opening(400, 120, by: "com.apple.Console")))
    }

    @Test func theRelationalMatchersAndWithEachOtherAndWithTheOthers() {
        let both = WindowRule(smallerThanFocused: 0.2, fromFocusedApp: true, float: true)
        #expect(both.matches(opening(400, 120)))
        #expect(!both.matches(opening(1100, 900)))                          // right app, too big
        #expect(!both.matches(opening(400, 120, by: "com.apple.Console")))  // small enough, wrong app

        let scoped = WindowRule(appId: "com.jetbrains.intellij", smallerThanFocused: 0.2, float: true)
        #expect(scoped.matches(opening(400, 120)))
        #expect(!scoped.matches(opening(400, 120, by: "com.apple.Console",
                                        from: WindowArrival.Anchor(bundleId: "com.apple.Console",
                                                                     frame: Self.editor.frame))))

        let titled = WindowRule(titleRegex: "Preferences", smallerThanFocused: 0.2, float: true)
        var prompt = opening(400, 120)
        #expect(!titled.matches(prompt))
        prompt.title = "Preferences"
        #expect(titled.matches(prompt))
    }

    @Test func noAnchorMatchesNothing() {
        let smaller = WindowRule(smallerThanFocused: 0.2, float: true)
        let app = WindowRule(fromFocusedApp: true, float: true)
        #expect(!smaller.matches(opening(400, 120, from: nil)))
        #expect(!app.matches(opening(400, 120, from: nil)))

        // …and it fails the whole rule, not just its own clause.
        let scoped = WindowRule(appId: "com.jetbrains.intellij", smallerThanFocused: 0.2, float: true)
        #expect(!scoped.matches(opening(400, 120, from: nil)))
    }

    @Test func aRuleCarryingOnlyTheseHasAMatcher() {
        #expect(WindowRule(smallerThanFocused: 0.2, float: true).hasMatcher)
        #expect(WindowRule(fromFocusedApp: true, float: true).hasMatcher)
        #expect(!WindowRule(float: true).hasMatcher)
    }
}

@Suite struct WindowRuleArrivalTests {

    private func name(_ c: Character) -> WorkspaceName { WorkspaceName(c)! }

    private static func config(_ rules: [WindowRule]) -> Config {
        Config(widthPresets: PresetCycle([.proportion(0.5)]), transitionMode: .off,
               windowRules: rules)
    }

    private static let slackToThree = config([
        WindowRule(appId: "com.tinyspeck.slackmacgap", workspace: WorkspaceName("3")!)
    ])

    private func arrival(_ raw: UInt64, bundle: String, alreadyOpen: Bool = false) -> Event {
        .windowCreated(EngineFix.snapshot(raw, bundle: bundle, wasAlreadyOpen: alreadyOpen))
    }

    @Test func aMatchingWindowStartsOnTheWorkspaceItsRuleNames() {
        let s = EngineFix.booted(config: Self.slackToThree)
        let (after, _) = EngineFix.run(s, [arrival(1, bundle: "com.tinyspeck.slackmacgap")])

        #expect(after.workspaces.workspace(of: WindowId(1)) == name("3"))
        #expect(after.workspaces[.first].isEmpty)
    }

    @Test func anUnmatchedWindowStillJoinsTheFocusedStrip() {
        let s = EngineFix.booted(config: Self.slackToThree)
        let (after, _) = EngineFix.run(s, [arrival(1, bundle: "com.apple.Safari")])

        #expect(after.workspaces.workspace(of: WindowId(1)) == .first)
        #expect(after.monitors.shown == .first)
    }

    @Test func aRuleNamingTheFocusedWorkspaceChangesNothing() {
        let config = Self.config([WindowRule(appId: "com.test.app", workspace: .first)])
        let s = EngineFix.booted(config: config)
        let (after, _) = EngineFix.run(s, [arrival(1, bundle: "com.test.app")])

        #expect(after.workspaces.workspace(of: WindowId(1)) == .first)
        #expect(after.world.focusedWindow == WindowId(1))
    }

    @Test func aLiveArrivalTakesTheUserWithIt() {
        let s = EngineFix.booted(config: Self.slackToThree)
        let (after, fx) = EngineFix.run(s, [arrival(1, bundle: "com.tinyspeck.slackmacgap")])

        #expect(after.monitors.shown == name("3"))
        #expect(after.world.focusedWindow == WindowId(1))
        #expect(fx.contains(.focus(WindowId(1))))
    }

    /// Following each adoption would walk the user through every address they own before their first
    /// keystroke.
    @Test func theBootScanSortsTheDesktopWithoutMovingTheUser() {
        let s = EngineFix.booted(config: Self.slackToThree)
        let (after, fx) = EngineFix.run(
            s, [arrival(1, bundle: "com.tinyspeck.slackmacgap", alreadyOpen: true)])

        #expect(after.workspaces.workspace(of: WindowId(1)) == name("3"))
        #expect(after.monitors.shown == .first)         // still home
        #expect(after.world.focusedWindow == nil)           // and focus was never claimed
        #expect(!fx.contains(.focus(WindowId(1))))
    }

    @Test func anAssignedWindowIsParkedAtItsOwnNub() {
        let s = EngineFix.booted(config: Self.slackToThree)
        let (after, _) = EngineFix.run(s, [
            arrival(1, bundle: "com.tinyspeck.slackmacgap", alreadyOpen: true),
            arrival(2, bundle: "com.tinyspeck.slackmacgap", alreadyOpen: true),
        ])

        let frames = after.workspaces.targetFrames(after.placements())
        #expect(frames[WindowId(1)] != nil)
        #expect(frames[WindowId(1)] != frames[WindowId(2)])
    }

    @Test func theRuleIsNeverConsultedTwice() {
        let s = EngineFix.booted(config: Self.slackToThree)
        var (after, _) = EngineFix.run(s, [arrival(1, bundle: "com.tinyspeck.slackmacgap")])
        #expect(after.monitors.shown == name("3"))

        (after, _) = EngineFix.run(after, [.command(.moveToWorkspace(.name(name("7"))))])
        #expect(after.workspaces.workspace(of: WindowId(1)) == name("7"))

        // Minimized and restored, from a different workspace: it goes back to where it was put, not to
        // where the rule would send it, and the user follows it there.
        (after, _) = EngineFix.run(after, [
            .windowMinimized(WindowId(1)),
            .command(.focusWorkspace(.name(name("9")))),
            .windowDeminimized(WindowId(1)),
        ])
        #expect(after.workspaces.workspace(of: WindowId(1)) == name("7"))
        #expect(after.monitors.shown == name("7"))
    }

    @Test func aRuleCannotPlaceAWindowThatDoesNotTile() {
        let config = Self.config([WindowRule(appId: "com.test.app", workspace: name("3"))])
        let s = EngineFix.booted(config: config)
        let (after, _) = EngineFix.run(
            s, [.windowCreated(EngineFix.snapshot(1, bundle: "com.test.app", role: .dialog))])

        #expect(after.workspaces.workspace(of: WindowId(1)) == nil)
        #expect(after.monitors.shown == .first)
    }

    @Test func anAssignedBootWindowKeepsTheWidthItArrivedWith() {
        let s = EngineFix.booted(config: Self.slackToThree)
        let wide = WindowSnapshot(id: WindowId(1), bundleId: "com.tinyspeck.slackmacgap",
                                  title: "Slack", role: .standard,
                                  frame: Rect(x: 0, y: 0, width: 750, height: 400),
                                  wasAlreadyOpen: true)
        let (after, _) = EngineFix.run(s, [.windowCreated(wide)])

        let strip = after.workspaces[name("3")]
        #expect(strip.columns.count == 1)
        // 750 of a 1000-pt content area, not the ½ preset the ladder would have given it.
        #expect(strip.columns[0].widthOverride == .proportion(0.75))
    }

    @Test func floatTrueKeepsAStandardWindowOffTheStrip() {
        let config = Self.config([WindowRule(appId: "com.test.app", float: true)])
        let s = EngineFix.booted(config: config)
        let (after, fx) = EngineFix.run(s, [arrival(1, bundle: "com.test.app")])

        #expect(after.world.isFloating(WindowId(1)))
        #expect(!after.world.participatesInTiling(WindowId(1)))
        #expect(after.workspaces.workspace(of: WindowId(1)) == nil)
        // Where the window *goes* is the app's to decide, so nothing places it. The one effect is the
        // hoist plane being told the float exists, which builds its stand-in against the burial to come.
        #expect(fx == [.setHoists(after.hoists)])
        #expect(after.hoists.map(\.state) == [.standby])
    }

    /// Why `float` is a tri-state: a window macOS misclassified would otherwise be stuck floating.
    @Test func floatFalseTilesAWindowTheRoleWouldHaveFloated() {
        let config = Self.config([WindowRule(appId: "com.test.app", float: false)])
        let s = EngineFix.booted(config: config)
        let (after, _) = EngineFix.run(
            s, [.windowCreated(EngineFix.snapshot(1, bundle: "com.test.app", role: .dialog))])

        #expect(!after.world.isFloating(WindowId(1)))
        #expect(after.workspaces.workspace(of: WindowId(1)) == .first)
    }

    @Test func aFloatedWindowCanStillBeTiledByHand() {
        let config = Self.config([WindowRule(appId: "com.test.app", float: true)])
        let s = EngineFix.booted(config: config)
        var (after, _) = EngineFix.run(s, [arrival(1, bundle: "com.test.app")])
        #expect(after.workspaces.workspace(of: WindowId(1)) == nil)

        after.world.setFocus(WindowId(1))
        (after, _) = EngineFix.run(after, [.command(.float(.off))])
        #expect(after.workspaces.workspace(of: WindowId(1)) == .first)
    }

    @Test func widthSeedsTheColumnItOpens() {
        let config = EngineFix.laddered(Self.config([WindowRule(appId: "com.test.app",
                                                                width: .proportion(0.75))]))
        let s = EngineFix.booted(config: config)
        let (after, _) = EngineFix.run(s, [arrival(1, bundle: "com.test.app")])

        let column = after.workspaces[.first].columns[0]
        #expect(column.widthOverride == .proportion(0.75))
        #expect(after.workspaces[.first].resolvedWidth(of: column, metrics: after.metrics()!) == 750)
    }

    @Test func aWidthOverOneIsPoints() {
        let config = EngineFix.laddered(Self.config([WindowRule(appId: "com.test.app",
                                                                width: .fixed(420))]))
        let s = EngineFix.booted(config: config)
        let (after, _) = EngineFix.run(s, [arrival(1, bundle: "com.test.app")])

        let strip = after.workspaces[.first]
        #expect(strip.resolvedWidth(of: strip.columns[0], metrics: after.metrics()!) == 420)
    }

    @Test func cycleWidthClearsTheSeededWidth() {
        let config = Self.config([WindowRule(appId: "com.test.app", width: .proportion(0.75))])
        let s = EngineFix.booted(config: config)
        var (after, _) = EngineFix.run(s, [arrival(1, bundle: "com.test.app")])

        (after, _) = EngineFix.run(after, [.command(.cycleWidth)])
        #expect(after.workspaces[.first].columns[0].widthOverride == nil)
    }

    /// A rule is what the user asked for; the adopted width is an inference from what happened to be on
    /// screen.
    @Test func aRuleWidthOutranksTheWidthABootWindowArrivedWith() {
        let config = Self.config([WindowRule(appId: "com.test.app", width: .proportion(0.25))])
        let s = EngineFix.booted(config: config)
        let wide = WindowSnapshot(id: WindowId(1), bundleId: "com.test.app", title: "w",
                                  role: .standard, frame: Rect(x: 0, y: 0, width: 900, height: 400),
                                  wasAlreadyOpen: true)
        let (after, _) = EngineFix.run(s, [.windowCreated(wide)])

        #expect(after.workspaces[.first].columns[0].widthOverride == .proportion(0.25))
    }

    @Test func aWidthRidesAcrossToTheWorkspaceItWasAssigned() {
        let config = Self.config([WindowRule(appId: "com.test.app", workspace: name("4"),
                                             width: .proportion(0.25))])
        let s = EngineFix.booted(config: config)
        let (after, _) = EngineFix.run(s, [arrival(1, bundle: "com.test.app", alreadyOpen: true)])

        #expect(after.workspaces.workspace(of: WindowId(1)) == name("4"))
        #expect(after.workspaces[name("4")].columns[0].widthOverride == .proportion(0.25))
    }

    @Test func severalAssignedWindowsBuildTheStripTheyLandOn() {
        let s = EngineFix.booted(config: Self.slackToThree)
        let (after, _) = EngineFix.run(s, [
            arrival(1, bundle: "com.tinyspeck.slackmacgap", alreadyOpen: true),
            arrival(2, bundle: "com.tinyspeck.slackmacgap", alreadyOpen: true),
        ])

        #expect(after.workspaces[name("3")].allWindowIds == [WindowId(1), WindowId(2)])
        #expect(after.workspaces[name("3")].columns.count == 2)
    }
}

@Suite struct WindowRuleAnchorArrivalTests {

    /// One full-width preset, so the editor below fills the 1000×800 display it opened on.
    private static func config(_ rules: [WindowRule]) -> Config {
        Config(widthPresets: PresetCycle([.proportion(1.0)]), transitionMode: .off, windowRules: rules)
    }

    private static let floatSmallOnes = config([
        WindowRule(smallerThanFocused: 0.2, fromFocusedApp: true, float: true)
    ])

    private func editor(_ raw: UInt64, alreadyOpen: Bool = false) -> Event {
        .windowCreated(EngineFix.snapshot(raw, bundle: "com.jetbrains.intellij",
                                          frame: EngineFix.displayFrame, wasAlreadyOpen: alreadyOpen))
    }

    private func opens(_ raw: UInt64, _ width: Double, _ height: Double,
                       bundle: String = "com.jetbrains.intellij", alreadyOpen: Bool = false) -> Event {
        .windowCreated(EngineFix.snapshot(raw, bundle: bundle,
                                          frame: Rect(x: 400, y: 300, width: width, height: height),
                                          wasAlreadyOpen: alreadyOpen))
    }

    @Test func aPromptFloatsAndCostsTheWindowThatSpawnedItNothing() {
        let s = EngineFix.booted(config: Self.floatSmallOnes)
        var (after, _) = EngineFix.run(s, [editor(1)])
        let before = EngineFix.width(after)
        (after, _) = EngineFix.run(after, [opens(2, 150, 100)])

        #expect(after.world.isFloating(WindowId(2)))
        #expect(!after.world.participatesInTiling(WindowId(2)))
        #expect(after.workspaces.workspace(of: WindowId(2)) == nil)

        #expect(after.workspaces[.first].allWindowIds == [WindowId(1)])
        #expect(after.workspaces[.first].columns.count == 1)
        #expect(EngineFix.width(after) == before)
    }

    @Test func aSecondProjectWindowStillTiles() {
        let s = EngineFix.booted(config: Self.floatSmallOnes)
        var (after, _) = EngineFix.run(s, [editor(1)])
        (after, _) = EngineFix.run(after, [opens(2, 600, 700)])

        #expect(!after.world.isFloating(WindowId(2)))
        #expect(after.workspaces[.first].columns.count == 2)
    }

    /// Floated, it could be stranded behind a tile.
    @Test func aSmallWindowFromABackgroundAppStillTiles() {
        let s = EngineFix.booted(config: Self.floatSmallOnes)
        var (after, _) = EngineFix.run(s, [editor(1)])
        (after, _) = EngineFix.run(after, [opens(2, 150, 100, bundle: "com.apple.Console")])

        #expect(!after.world.isFloating(WindowId(2)))
        #expect(after.workspaces[.first].columns.count == 2)
    }

    @Test func aFloatedWindowIsStillAnAnchor() {
        let s = EngineFix.booted(config: Self.floatSmallOnes)
        var (after, _) = EngineFix.run(s, [editor(1)])
        (after, _) = EngineFix.run(after, [.command(.float(.on))])
        #expect(after.world.isFloating(WindowId(1)))
        #expect(after.workspaces[.first].columns.isEmpty)

        (after, _) = EngineFix.run(after, [opens(2, 150, 100)])
        #expect(after.world.isFloating(WindowId(2)))
    }

    /// Live focus is `nil` as a window arrives, and floating w1 emptied the strip so `lastTiledFocus`
    /// holds nothing: only `lastFocus` still names the anchor.
    @Test func theAnchorSurvivesTheFocusRace() {
        let s = EngineFix.booted(config: Self.floatSmallOnes)
        var (after, _) = EngineFix.run(s, [editor(1)])
        (after, _) = EngineFix.run(after, [.command(.float(.on)),
                                           .focusChanged(nil, origin: .system)])
        #expect(after.world.focusedWindow == nil)
        #expect(after.world.lastTiledFocus == nil)
        #expect(after.world.lastFocus == WindowId(1))

        (after, _) = EngineFix.run(after, [opens(2, 150, 100)])
        #expect(after.world.isFloating(WindowId(2)))
    }

    /// `WindowRole` classes native full screen `.other`, so it's in no column either.
    @Test func aFullScreenWindowIsStillAnAnchor() {
        var s = EngineFix.booted(config: Self.floatSmallOnes)
        (s, _) = EngineFix.run(s, [.windowCreated(
            EngineFix.snapshot(1, bundle: "com.jetbrains.intellij", role: .other,
                               frame: EngineFix.displayFrame))])
        s.world.setFocus(WindowId(1))
        #expect(s.workspaces[.first].columns.isEmpty)

        let (after, _) = EngineFix.run(s, [opens(2, 150, 100)])
        #expect(after.world.isFloating(WindowId(2)))
    }

    @Test func theAnchorIsMeasuredAtItsCurrentSize() {
        let s = EngineFix.booted(config: Self.floatSmallOnes)
        var (after, _) = EngineFix.run(s, [editor(1)])
        // Shrunk to a quarter of the screen: 150×100 is no longer small against it.
        (after, _) = EngineFix.run(
            after, [.windowFrameChanged(WindowId(1), Rect(x: 0, y: 0, width: 500, height: 400))])
        (after, _) = EngineFix.run(after, [opens(2, 150, 100)])

        #expect(!after.world.isFloating(WindowId(2)))
    }

    /// At boot `lastTiledFocus` is whichever window the scan reached first, which is noise.
    @Test func theLaunchScanNeverFloatsOnTheseMatchers() {
        let s = EngineFix.booted(config: Self.floatSmallOnes)
        let (after, _) = EngineFix.run(s, [editor(1, alreadyOpen: true),
                                           opens(2, 150, 100, alreadyOpen: true)])

        #expect(!after.world.isFloating(WindowId(2)))
        #expect(after.workspaces[.first].allWindowIds == [WindowId(1), WindowId(2)])
    }

    /// Floated, it would leave a desktop whose first window is unreachable.
    @Test func theFirstWindowOnAWorkspaceHasNoAnchorAndTiles() {
        let s = EngineFix.booted(config: Self.floatSmallOnes)
        let (after, _) = EngineFix.run(s, [opens(1, 150, 100)])

        #expect(!after.world.isFloating(WindowId(1)))
        #expect(after.workspaces.workspace(of: WindowId(1)) == .first)
    }

    /// `lastFocus` outlives the switch, so what makes this window anchorless is that the editor is
    /// parked.
    @Test func theFirstWindowOnAWorkspaceSwitchedToHasNoAnchorEither() {
        let s = EngineFix.booted(config: Self.floatSmallOnes)
        var (after, _) = EngineFix.run(s, [editor(1)])
        (after, _) = EngineFix.run(after, [.command(.focusWorkspace(.name(WorkspaceName("5")!)))])
        #expect(after.world.lastFocus == WindowId(1))
        #expect(!after.world.isOnScreen(WindowId(1)))

        (after, _) = EngineFix.run(after, [opens(2, 150, 100)])
        #expect(!after.world.isFloating(WindowId(2)))
    }

    /// `lastFocus` still names a minimized window, so this proves the anchor is gated on being on screen.
    @Test func aMinimizedAnchorIsNoAnchor() {
        let s = EngineFix.booted(config: Self.floatSmallOnes)
        var (after, _) = EngineFix.run(s, [editor(1)])
        (after, _) = EngineFix.run(after, [.windowMinimized(WindowId(1))])
        #expect(after.world.lastFocus == WindowId(1))

        (after, _) = EngineFix.run(after, [opens(2, 150, 100)])
        #expect(!after.world.isFloating(WindowId(2)))
    }

    @Test func aHiddenAppsWindowIsNoAnchor() {
        let s = EngineFix.booted(config: Self.floatSmallOnes)
        var (after, _) = EngineFix.run(s, [editor(1)])
        after.world.setAppHidden("com.jetbrains.intellij", true)
        #expect(after.world.lastFocus == WindowId(1))

        (after, _) = EngineFix.run(after, [opens(2, 150, 100)])
        #expect(!after.world.isFloating(WindowId(2)))
    }

    @Test func aFloatedPromptIsTiledByHand() {
        let s = EngineFix.booted(config: Self.floatSmallOnes)
        var (after, _) = EngineFix.run(s, [editor(1)])
        (after, _) = EngineFix.run(after, [opens(2, 150, 100)])
        #expect(after.workspaces.workspace(of: WindowId(2)) == nil)

        after.world.setFocus(WindowId(2))
        (after, _) = EngineFix.run(after, [.command(.float(.off))])

        #expect(!after.world.isFloating(WindowId(2)))
        #expect(after.workspaces[.first].allWindowIds == [WindowId(1), WindowId(2)])
    }
}
