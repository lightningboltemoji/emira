import Foundation
import Testing
import EmiraMotion
@testable import EmiraCore

@Suite struct EngineSoloFullscreenTests {

    /// ⅓ / ½ / ⅔ over a 1000-wide display, snapping: these are about *what* width results.
    static let config = Config(transitionMode: .off)

    static func booted() -> State { EngineFix.booted(config: config) }

    static func opened(_ count: UInt64) -> State {
        EngineFix.run(booted(), (1...count).map { .windowCreated(EngineFix.snapshot($0)) }).0
    }

    // The rule itself

    @Test func theFirstWindowOnAStripTakesTheWholeStrip() {
        let s = Self.opened(1)
        #expect(EngineFix.width(s) == 1000)
        #expect(s.layout.columns[0].fullscreen?.origin == .solo)
    }

    @Test func aSecondWindowPutsBothOnTheLadder() {
        let s = Self.opened(2)
        #expect(s.layout.columns.allSatisfy { !$0.isFullscreen })
        #expect(EngineFix.approxScalar(EngineFix.width(s, 0), EngineFix.third))
        #expect(EngineFix.approxScalar(EngineFix.width(s, 1), EngineFix.third))
    }

    @Test func closingBackToOneWindowGivesTheSurvivorTheStrip() {
        var s = Self.opened(2)
        (s, _) = Engine.reduce(s, .windowDestroyed(WindowId(2)))

        #expect(s.layout.columns.count == 1)
        #expect(EngineFix.width(s) == 1000)
        #expect(s.layout.columns[0].fullscreen?.origin == .solo)
    }

    @Test func theRungUnderneathIsUntouchedWhileTheRuleHoldsIt() {
        var s = Self.opened(1)
        #expect(s.layout.columns[0].widthPreset == 0)
        #expect(s.layout.columns[0].widthOverride == nil)

        (s, _) = Engine.reduce(s, .windowCreated(EngineFix.snapshot(2)))
        #expect(EngineFix.approxScalar(EngineFix.width(s, 0), EngineFix.third))
    }

    /// The rule counts windows, not columns, and expels nobody to come true.
    @Test func aStackAloneOnTheStripKeepsTheWidthTheUserGaveIt() {
        var s = Self.opened(2)
        (s, _) = Engine.reduce(s, .command(.consumeOrExpel(.left)))

        #expect(s.layout.columns.count == 1)
        #expect(s.layout.columns[0].windowIds.count == 2)
        #expect(!s.layout.columns[0].isFullscreen)
        #expect(EngineFix.approxScalar(EngineFix.width(s), EngineFix.third))
    }

    // The transition it rides

    /// Asserted as the invariant every structural edit owes: `natural(after) + displacement(0) ==
    /// natural(before)` on the first frame.
    @Test func theIncumbentsShrinkRidesTheArrivalsOwnCover() {
        // The default config: this one needs the cover the rest of the suite turns off.
        var (s, _) = EngineFix.run(EngineFix.booted(), [.windowCreated(EngineFix.snapshot(1))])
        (s, _) = EngineFix.drive(s)
        let metrics = try! #require(s.metrics())
        let before = s.layout.naturalFrames(scrollOffset: s.viewport.offset.current, metrics: metrics)
        #expect(EngineFix.approxScalar(try! #require(before[WindowId(1)]).width, 1000))

        (s, _) = Engine.reduce(s, .windowCreated(EngineFix.snapshot(2)))
        #expect(s.motion.isTransitioning)
        for w in s.transition?.windows ?? [] {
            (s, _) = Engine.reduce(s, .captureReady(w))
        }
        (s, _) = Engine.reduce(s, .coverOnScreen(MonitorId(1)))
        #expect(s.motion.isCovered(on: s.monitors.focused))

        let (_, tickFx) = Engine.reduce(s, .tick(dt: 1e-6))
        var checked = 0
        for effect in tickFx {
            guard case .setLayerFrame(let layer, let rect) = effect,
                  let window = s.transition?.bindings.first(where: { $0.layer == layer })?.window,
                  let was = before[window] else { continue }
            #expect(EngineFix.approx(rect, was), "layer for \(window) popped at the raise")
            checked += 1
        }
        #expect(checked > 0)
    }

    // What takes it back off

    @Test func cycleWidthOnALoneWindowIsLiveAndSticks() {
        var s = Self.opened(1)
        (s, _) = Engine.reduce(s, .command(.cycleWidth))            // ⅓ → ½
        #expect(!s.layout.columns[0].isFullscreen)
        #expect(EngineFix.width(s) == 500)

        // Any number of events that leave the population alone.
        (s, _) = Engine.reduce(s, .command(.focus(.right)))
        (s, _) = Engine.reduce(s, .dragEnded)
        #expect(EngineFix.width(s) == 500)
    }

    @Test func aGrownLoneWindowKeepsItsWidthWhenTheSecondWindowOpens() {
        var s = Self.opened(1)
        (s, _) = Engine.reduce(s, .command(.grow(.points(100))))
        let grown = EngineFix.width(s)

        (s, _) = Engine.reduce(s, .windowCreated(EngineFix.snapshot(2)))
        #expect(EngineFix.approxScalar(EngineFix.width(s, 0), grown))
    }

    @Test func theNextDepartureHandsAnEscapedColumnBackToTheRule() {
        var s = Self.opened(1)
        (s, _) = Engine.reduce(s, .command(.cycleWidth))
        (s, _) = Engine.reduce(s, .windowCreated(EngineFix.snapshot(2)))
        #expect(EngineFix.width(s, 0) == 500)

        (s, _) = Engine.reduce(s, .windowDestroyed(WindowId(2)))
        #expect(EngineFix.width(s) == 1000)
        // The rung it escaped to is still underneath, so `fullscreen off` gives back ½ and not ⅓.
        (s, _) = Engine.reduce(s, .command(.fullscreen(.off)))
        #expect(EngineFix.width(s) == 500)
    }

    @Test func fullscreenOffTakesALoneWindowOffTheRule() {
        var s = Self.opened(1)
        (s, _) = Engine.reduce(s, .command(.fullscreen(.off)))

        #expect(!s.layout.columns[0].isFullscreen)
        #expect(EngineFix.approxScalar(EngineFix.width(s), EngineFix.third))
    }

    // The `fullscreen` verb and the rule are two records, not one

    @Test func fullscreenOnALoneWindowAdoptsTheRuleSoTheNextWindowLeavesItFull() {
        var s = Self.opened(1)
        let (adopted, fx) = Engine.reduce(s, .command(.fullscreen(.on)))
        s = adopted
        #expect(fx.isEmpty)
        #expect(s.layout.columns[0].fullscreen?.origin == .asked)

        (s, _) = Engine.reduce(s, .windowCreated(EngineFix.snapshot(2)))
        #expect(s.layout.columns[0].isFullscreen)
        #expect(EngineFix.width(s, 0) == 1000)
    }

    @Test func anAskedFullscreenSurvivesANeighbourArriving() {
        var s = Self.opened(2)
        (s, _) = Engine.reduce(s, .command(.fullscreen(.on)))
        #expect(s.layout.columns.contains { $0.fullscreen?.origin == .asked })

        (s, _) = Engine.reduce(s, .windowCreated(EngineFix.snapshot(3)))
        #expect(s.layout.columns.contains { $0.fullscreen?.origin == .asked })
    }

    // The other ways a strip's population moves

    @Test func floatingTheNeighbourLeavesTheSurvivorAlone() {
        var s = Self.opened(2)
        (s, _) = Engine.reduce(s, .command(.float(.on)))

        #expect(s.layout.columns.count == 1)
        #expect(EngineFix.width(s) == 1000)
    }

    @Test func aMoveAnswersForBothStrips() {
        var s = Self.opened(2)
        let away = WorkspaceName("2")!
        (s, _) = Engine.reduce(s, .command(.moveToWorkspace(.name(away))))

        #expect(EngineFix.width(s) == 1000)                          // the source, down to one
        #expect(s.workspaces[away].columns[0].fullscreen?.origin == .solo)
    }

    @Test func aParkedStripsLoneWindowIsFullBeforeTheSwitch() {
        var s = Self.opened(2)
        let away = WorkspaceName("2")!
        (s, _) = Engine.reduce(s, .command(.moveToWorkspace(.name(away))))
        (s, _) = Engine.reduce(s, .command(.focusWorkspace(.name(away))))

        #expect(s.layout.columns.count == 1)
        #expect(EngineFix.width(s) == 1000)
    }

    // What outranks it

    @Test func aWindowRulesWidthIsTheRungUnderTheRule() {
        var config = Self.config
        config.windowRules = [WindowRule(appId: "com.test.app", width: .proportion(0.5))]
        var s = EngineFix.run(EngineFix.booted(config: config),
                              [.windowCreated(EngineFix.snapshot(1))]).0
        #expect(s.layout.columns[0].widthOverride == .proportion(0.5))
        #expect(EngineFix.width(s) == 1000)

        (s, _) = Engine.reduce(s, .windowCreated(EngineFix.snapshot(2)))
        #expect(EngineFix.width(s, 0) == 500)
    }

    @Test func theLaunchScanIsNotExemptAndTheWidthItKeptIsUnderneath() {
        let open = EngineFix.snapshot(1, frame: Rect(x: 0, y: 0, width: 640, height: 500),
                                      wasAlreadyOpen: true)
        var s = EngineFix.run(Self.booted(), [.windowCreated(open)]).0
        #expect(s.layout.columns[0].fullscreen?.origin == .solo)
        #expect(EngineFix.width(s) == 1000)

        (s, _) = Engine.reduce(s, .command(.fullscreen(.off)))
        #expect(EngineFix.approxScalar(EngineFix.width(s), 640))
    }

    @Test func everySeededWidthIsARungUnderTheRuleAndEveryVerbTakesItOff() {
        var config = Self.config
        config.windowRules = [WindowRule(appId: "seeded", width: .proportion(0.5))]
        let seeds: [WindowSnapshot] = [
            EngineFix.snapshot(1),                                                    // the ladder
            EngineFix.snapshot(1, bundle: "seeded"),                                  // a rule's width
            EngineFix.snapshot(1, frame: Rect(x: 0, y: 0, width: 640, height: 500),
                               wasAlreadyOpen: true),                                 // the launch scan
        ]
        for seed in seeds {
            var s = EngineFix.run(EngineFix.booted(config: config), [.windowCreated(seed)]).0
            #expect(EngineFix.width(s) == 1000, "\(seed.bundleId) was exempt")

            (s, _) = Engine.reduce(s, .command(.cycleWidth))
            #expect(EngineFix.width(s) != 1000, "\(seed.bundleId) ignored a verb")
        }
    }

    // The setting

    @Test func theSettingOffLeavesALoneWindowOnTheLadder() {
        let s = EngineFix.run(EngineFix.booted(config: EngineFix.laddered(Self.config)),
                              [.windowCreated(EngineFix.snapshot(1))]).0

        #expect(!s.layout.columns[0].isFullscreen)
        #expect(EngineFix.approxScalar(EngineFix.width(s), EngineFix.third))
    }

    /// The one pass over every strip, since a change to the setting itself is what the user is watching
    /// for.
    @Test func aReloadAppliesTheSettingInBothDirections() {
        var s = Self.opened(1)
        #expect(EngineFix.width(s) == 1000)

        (s, _) = Engine.reduce(s, .configChanged(EngineFix.laddered(Self.config)))
        #expect(!s.layout.columns[0].isFullscreen)
        #expect(EngineFix.approxScalar(EngineFix.width(s), EngineFix.third))

        (s, _) = Engine.reduce(s, .configChanged(Self.config))
        #expect(s.layout.columns[0].fullscreen?.origin == .solo)
        #expect(EngineFix.width(s) == 1000)
    }

    @Test func aReloadOffLeavesAnAskedFullscreenStanding() {
        var s = Self.opened(2)
        (s, _) = Engine.reduce(s, .command(.fullscreen(.on)))
        (s, _) = Engine.reduce(s, .configChanged(EngineFix.laddered(Self.config)))

        #expect(s.layout.columns.contains { $0.fullscreen?.origin == .asked })
    }
}
