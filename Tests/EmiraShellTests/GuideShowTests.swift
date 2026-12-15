import Foundation
import QuartzCore
import Testing
import EmiraCore
import EmiraGuide
@testable import EmiraShell

@MainActor
@Suite struct GuideShowTests {

    final class Surface: GuideSurface {
        let backingScale: CGFloat = 2
        var shown: [GuideStyle: Bool] = [:]
        var placed: [GuideStyle: Rect] = [:]
        var fades: [(GuideStyle, TimeInterval)] = []

        var isShown: Bool { shown.values.contains(true) }

        func adopt(_ renderer: any GuideRenderer) {}
        func isShown(_ renderer: any GuideRenderer) -> Bool { shown[renderer.style] ?? false }
        func place(_ renderer: any GuideRenderer, at panel: Rect) { placed[renderer.style] = panel }
        func show(_ renderer: any GuideRenderer) { shown[renderer.style] = true }

        func hide(_ renderer: any GuideRenderer, over duration: TimeInterval) {
            shown[renderer.style] = false
            fades.append((renderer.style, duration))
        }

        func fades(of style: GuideStyle) -> [TimeInterval] {
            fades.filter { $0.0 == style }.map(\.1)
        }
    }

    final class ManualScheduler: DelayScheduler {
        private var work: [(TimeInterval, @MainActor () -> Void)] = []
        var scheduledDelays: [TimeInterval] { work.map(\.0) }

        func schedule(after seconds: TimeInterval, _ work: @escaping @MainActor () -> Void) {
            self.work.append((seconds, work))
        }

        func fire(through seconds: TimeInterval = .infinity) {
            let due = work.filter { $0.0 <= seconds }
            work.removeAll { $0.0 <= seconds }
            for (_, item) in due { item() }
        }
    }

    static let working = Rect(x: 0, y: 0, width: 1000, height: 800)
    static let first = MonitorId(1)
    static let second = MonitorId(2)

    static func settings() -> GuideSettings {
        GuideSettings(preview: PreviewGuideSettings(enabled: true, position: .topRight, width: 0.3,
                                                    span: 3, gap: 16, duration: 1),
                      names: NamesGuideSettings(enabled: true, position: .bottomCenter, duration: 2))
    }

    /// Both windows are on the first display; the second shows an empty workspace.
    static func world(_ guide: GuideSettings = settings()) -> State {
        var state = State(config: Config(widthPresets: PresetCycle([.proportion(1.0)]),
                                         transitionMode: .off, guide: guide))
        state.setMonitors([MonitorInfo(id: first, frame: working),
                           MonitorInfo(id: second, frame: Rect(x: 1000, y: 0,
                                                               width: 800, height: 600))])
        for raw in UInt64(1)...2 {
            state = Engine.reduce(state, .windowCreated(
                WindowSnapshot(id: WindowId(raw), bundleId: "com.test.app", title: "w",
                               role: .standard,
                               frame: Rect(x: 0, y: 0, width: 10, height: 10)))).0
        }
        return state
    }

    static func guide(_ surface: Surface, _ scheduler: ManualScheduler,
                      on monitor: MonitorId = first) -> Guide {
        Guide(panel: surface, monitor: monitor, icons: GuideIcons(), names: GuideNames(),
              scheduler: scheduler)
    }

    @Test func everyEnabledGuideIsDrawnAndPlaced() {
        let surface = Surface()
        let guide = Self.guide(surface, ManualScheduler())

        guide.stateChanged(Self.world())

        #expect(surface.isShown)
        #expect(surface.shown == [.preview: true, .names: true])
        #expect(surface.placed[.preview]?.maxX ?? 0 > Self.working.midX)
        #expect(surface.placed[.names]?.maxY ?? 0 > Self.working.midY)
    }

    @Test func aGuideThatRunsOutOfSomethingToSayIsTakenDown() {
        let surface = Surface()
        let guide = Self.guide(surface, ManualScheduler())
        var state = Self.world()
        guide.stateChanged(state)
        #expect(surface.shown[.names] == true)

        // The minimap still draws the empty strip; the names guide has no column left to name.
        for raw in UInt64(1)...2 {
            state = Engine.reduce(state, .windowDestroyed(WindowId(raw))).0
        }
        guide.stateChanged(state)

        #expect(surface.shown[.names] == false)
        #expect(surface.shown[.preview] == true)
    }

    @Test func aDisplayShowingAnEmptyWorkspaceNamesNothing() {
        let surface = Surface()
        let guide = Self.guide(surface, ManualScheduler(), on: Self.second)

        guide.stateChanged(Self.world())

        #expect(surface.shown[.preview] == true)
        #expect(surface.shown[.names] == false)
    }

    @Test func aGuideThatIsOffShowsNothingWhateverElseIsUp() {
        var settings = Self.settings()
        settings.names.enabled = false
        let surface = Surface()
        let guide = Self.guide(surface, ManualScheduler())

        guide.stateChanged(Self.world(settings))

        #expect(surface.shown[.preview] == true)
        #expect(surface.shown[.names] == false)
        #expect(surface.placed[.names] == nil)
    }

    @Test func eachGuideIsArmedForItsOwnDuration() {
        let scheduler = ManualScheduler()
        let guide = Self.guide(Surface(), scheduler)

        guide.stateChanged(Self.world())

        #expect(scheduler.scheduledDelays == [1, 2])
    }

    @Test func theShorterGuideLeavesWhileTheOtherStaysUp() {
        let scheduler = ManualScheduler()
        let surface = Surface()
        let guide = Self.guide(surface, scheduler)
        guide.stateChanged(Self.world())

        scheduler.fire(through: 1)

        #expect(surface.fades(of: .preview) == [GuideFade.down])
        #expect(surface.shown[.preview] == false)
        #expect(surface.shown[.names] == true)

        scheduler.fire(through: 2)

        #expect(surface.fades(of: .names) == [GuideFade.down])
        #expect(!surface.isShown)
    }

    /// A guide that has gone mustn't go on costing a blit every frame.
    @Test func aGuideThatHasGoneIsNotDrawnAgainUntilTheTriggerChanges() {
        let scheduler = ManualScheduler()
        let surface = Surface()
        let guide = Self.guide(surface, scheduler)
        let state = Self.world()
        guide.stateChanged(state)
        scheduler.fire(through: 1)
        surface.placed.removeValue(forKey: .preview)

        guide.stateChanged(state)
        #expect(surface.placed[.preview] == nil)
        #expect(surface.shown[.preview] == false)

        let moved = Engine.reduce(state, .windowCreated(
            WindowSnapshot(id: WindowId(3), bundleId: "com.test.app", title: "w", role: .standard,
                           frame: Rect(x: 0, y: 0, width: 10, height: 10)))).0
        guide.stateChanged(moved)
        #expect(surface.placed[.preview] != nil)
        #expect(surface.shown == [.preview: true, .names: true])
    }

    @Test func switchingEveryGuideOffTakesThePanelDownImmediately() {
        let scheduler = ManualScheduler()
        let surface = Surface()
        let guide = Self.guide(surface, scheduler)
        guide.stateChanged(Self.world())

        var off = Self.settings()
        off.preview.enabled = false
        off.names.enabled = false
        guide.stateChanged(Self.world(off))

        #expect(surface.shown == [.preview: false, .names: false])
        #expect(surface.fades.suffix(2).allSatisfy { $0.1 == 0 })
        #expect(!surface.isShown)
    }
}
