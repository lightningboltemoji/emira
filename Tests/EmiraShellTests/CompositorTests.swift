import CoreGraphics
import Foundation
import Testing
import EmiraCore
@testable import EmiraShell

@Suite struct ScreenGeometryTests {

    static let geometry = ScreenGeometry(flipHeight: 1000)

    @Test func aRectAtTheTopOfTheScreenLandsAtTheTopInCocoaToo() {
        let cocoa = Self.geometry.cocoa(Rect(x: 100, y: 0, width: 200, height: 50))
        #expect(cocoa == CGRect(x: 100, y: 950, width: 200, height: 50))
    }

    @Test func aRectAtTheBottomOfTheScreenLandsAtTheCocoaOrigin() {
        let cocoa = Self.geometry.cocoa(Rect(x: 0, y: 900, width: 300, height: 100))
        #expect(cocoa == CGRect(x: 0, y: 0, width: 300, height: 100))
    }

    @Test func theFlipIsItsOwnInverse() {
        // The strip produces negative x and rects taller than the screen.
        let rects = [Rect(x: 0, y: 0, width: 100, height: 100),
                     Rect(x: -4200, y: 37, width: 640, height: 460),
                     Rect(x: 1512, y: -300, width: 1000, height: 1400)]
        for rect in rects {
            #expect(Self.geometry.core(Self.geometry.cocoa(rect)) == rect)
        }
    }

    @Test func aDisplayAboveThePrimaryHasNegativeCoreY() {
        let core = Self.geometry.core(CGRect(x: 0, y: 1000, width: 1920, height: 600))
        #expect(core == Rect(x: 0, y: -600, width: 1920, height: 600))
    }

    // The cover's local space

    /// The gap above it is the room its shadow reaches into.
    @Test func aWindowAtTheTopOfTheWorkingAreaSitsBelowTheCoversTopEdge() {
        let display = Rect(x: 0, y: 0, width: 800, height: 1000)
        let cover = Self.geometry.cocoa(display)
        #expect(cover == CGRect(x: 0, y: 0, width: 800, height: 1000))
        #expect(Self.geometry.local(display, in: cover) == CGRect(x: 0, y: 0, width: 800, height: 1000))
        let top = Self.geometry.local(Rect(x: 100, y: 25, width: 200, height: 50), in: cover)
        #expect(top == CGRect(x: 100, y: 925, width: 200, height: 50))
        #expect(cover.maxY - top.maxY == 25)
    }

    /// Guide panels are inset by the struts, so `local` has to handle a frame that isn't the display.
    @Test func theDisplayOverhangsAnInsetPanelByTheStrut() {
        let display = Rect(x: 0, y: 0, width: 800, height: 1000)
        let panel = Self.geometry.cocoa(display.inset(by: EdgeInsets(top: 25, bottom: 60)))
        let full = Self.geometry.local(display, in: panel)
        #expect(full.width == 800 && full.height == 1000)        // still the whole display…
        #expect(full.origin == CGPoint(x: 0, y: -60))            // …hanging below by the Dock strut
        #expect(full.maxY == 940)                                // …and above by the menu bar's 25
    }

    /// The flip touches `y` only, so an `x` error here has nothing to cancel it.
    @Test func localHandlesAnInsetOnTheHorizontalEdgesToo() {
        let display = Rect(x: 0, y: 0, width: 800, height: 1000)
        let panel = Self.geometry.cocoa(display.inset(by: EdgeInsets(left: 70, right: 10)))
        #expect(panel.origin.x == 70)
        #expect(Self.geometry.local(display, in: panel).origin.x == -70)
        let tile = Self.geometry.local(Rect(x: 70, y: 0, width: 100, height: 1000), in: panel)
        #expect(tile == CGRect(x: 0, y: 0, width: 100, height: 1000))
    }
}

@Suite struct CoverCutTests {

    static let display = CGRect(x: 0, y: 0, width: 1710, height: 1107)
    static let pin = PinSilhouette(box: CGRect(x: 0, y: 0, width: 845, height: 1073), radius: 12)

    static func draws(_ point: CGPoint, _ pins: [PinSilhouette] = [pin]) -> Bool {
        guard let cut = Overlay.cut(of: pins, in: display) else { return true }
        return cut.contains(point, using: .evenOdd)
    }

    @Test func aCoverWithNothingPinnedIsNotCutAtAll() {
        #expect(Overlay.cut(of: [], in: Self.display) == nil)
    }

    @Test func theCoverStopsAtThePinAndNowhereElse() {
        #expect(!Self.draws(CGPoint(x: 400, y: 500)), "the middle of the pin is the pin's")
        #expect(Self.draws(CGPoint(x: 1000, y: 500)), "the strip beside it is the cover's")
        #expect(Self.draws(CGPoint(x: 400, y: 1090)), "so is the margin the pin stands in")
    }

    /// Left to the desktop, a notch would show a window teleporting under the pin at once.
    @Test func theCornerNotchesAreTheCoversToDraw() {
        let box = Self.pin.box
        for notch in [CGPoint(x: box.maxX - 2, y: box.maxY - 2),
                      CGPoint(x: box.maxX - 2, y: box.minY + 2),
                      CGPoint(x: box.minX + 2, y: box.maxY - 2),
                      CGPoint(x: box.minX + 2, y: box.minY + 2)] {
            #expect(Self.draws(notch), "the notch at \(notch) was left to the desktop")
        }
        #expect(!Self.draws(CGPoint(x: box.maxX - 12, y: box.maxY - 12)))
    }

    @Test func eachPinOnTheDisplayIsCutOut() {
        let right = PinSilhouette(box: CGRect(x: 1200, y: 0, width: 510, height: 1073), radius: 12)
        #expect(!Self.draws(CGPoint(x: 400, y: 500), [Self.pin, right]))
        #expect(!Self.draws(CGPoint(x: 1400, y: 500), [Self.pin, right]))
        #expect(Self.draws(CGPoint(x: 1000, y: 500), [Self.pin, right]), "the strip between them")
    }
}

@Suite @MainActor struct CompositingExecutorTests {

    static let bindings = [LayerBinding(window: WindowId(1), layer: LayerId(1)),
                           LayerBinding(window: WindowId(2), layer: LayerId(2))]

    static func rect(_ x: Double) -> Rect { Rect(x: x, y: 0, width: 100, height: 100) }

    @MainActor final class Timeline {
        private(set) var entries: [String] = []
        func record(_ entry: String) { entries.append(entry) }

        static func pins(_ pins: [PinnedFrame]) -> String {
            pins.map { "\($0.window.raw)@\(Int($0.frame.minX))" }.joined(separator: ",")
        }
    }

    @MainActor final class RecordingPlane: CoverPlane {
        let timeline: Timeline
        var completesDismissal = true
        private(set) var heldCompletion: (@MainActor () -> Void)?
        /// Always held: a real fence is a refresh away.
        private(set) var heldFence: (@MainActor () -> Void)?
        var drawn: [DrawnWindow] = []

        init(_ timeline: Timeline) { self.timeline = timeline }

        func beginFrame() { timeline.record("beginFrame") }
        func endFrame() { timeline.record("endFrame") }
        func raiseCover(on monitor: MonitorId, _ bindings: [LayerBinding],
                        onScreen: @escaping @MainActor () -> Void) {
            timeline.record("raise@\(monitor.raw)(\(bindings.map { "\($0.layer.raw)" }.joined(separator: ",")))")
            heldFence = onScreen
        }
        func extendCover(on monitor: MonitorId, _ bindings: [LayerBinding]) {
            timeline.record("extend@\(monitor.raw)(\(bindings.map { "\($0.layer.raw)" }.joined(separator: ",")))")
        }
        func setClearing(on monitor: MonitorId, _ pins: [PinnedFrame]) {
            timeline.record("clear@\(monitor.raw)(\(Timeline.pins(pins)))")
        }
        func elevate(_ layer: LayerId) {
            timeline.record("elevate(\(layer.raw))")
        }
        func setLayerFrame(_ layer: LayerId, to rect: Rect) {
            timeline.record("blit(\(layer.raw)@\(Int(rect.minX)))")
        }
        func setLayerOpacity(_ layer: LayerId, to opacity: Double) {
            timeline.record("opacity(\(layer.raw)=\(opacity))")
        }
        func setScale(on monitor: MonitorId, _ scale: Double) {
            timeline.record("scale@\(monitor.raw)(\(scale))")
        }
        func hideLayer(_ layer: LayerId) {
            timeline.record("hide(\(layer.raw))")
        }
        func refreshLayer(_ layer: LayerId) {
            timeline.record("refresh(\(layer.raw))")
        }
        func refreshVeils() {
            timeline.record("veils")
        }
        private(set) var dismissedOver: TimeInterval?

        func dismiss(on monitor: MonitorId, over duration: TimeInterval,
                     completion: @escaping @MainActor () -> Void) {
            dismissedOver = duration
            timeline.record("dismiss@\(monitor.raw)")
            if completesDismissal { completion() } else { heldCompletion = completion }
        }
    }

    @MainActor final class RecordingTruth: Executor {
        let timeline: Timeline
        private(set) var batches: [[Effect]] = []

        init(_ timeline: Timeline) { self.timeline = timeline }

        func execute(_ effects: [Effect], feedback: EventSink) {
            batches.append(effects)
            timeline.record("truth[\(effects.map(Self.name).joined(separator: ","))]")
        }

        static func name(_ effect: Effect) -> String {
            switch effect {
            case .setFrame(let w, _):  return "setFrame\(w.raw)"
            case .park(let w, _):      return "park\(w.raw)"
            case .capture(_, let w, _): return "capture\(w.raw)"
            case .focus(let w):        return "focus\(w.raw)"
            case .raise(let w):        return "raise\(w.raw)"
            default:                   return "?"
            }
        }
    }

    @MainActor final class RecordingStore: CaptureStore {
        let timeline: Timeline
        private(set) var requests: [[CaptureTarget]] = []
        private(set) var discards = 0
        private(set) var closes = 0
        private(set) var discarded: [CoverToken] = []
        private var nextToken = 0

        init(_ timeline: Timeline) { self.timeline = timeline }

        func capture(_ targets: [CaptureTarget], on monitor: MonitorId, feedback: EventSink) {
            requests.append(targets)
            timeline.record("capture@\(monitor.raw)[\(targets.map { "\($0.id.raw)" }.joined(separator: ","))]")
        }
        func keep(_ targets: [CaptureTarget], on monitor: MonitorId) {
            timeline.record("keep@\(monitor.raw)[\(targets.map { "\($0.id.raw)" }.joined(separator: ","))]")
        }
        func surface(for window: WindowId) -> CapturedSurface? { nil }
        func base(of monitor: MonitorId) -> CGImage? { nil }
        func closeCover(on monitor: MonitorId) -> CoverToken {
            closes += 1
            nextToken += 1
            timeline.record("closeCover@\(monitor.raw)")
            return CoverToken(monitor, nextToken)
        }
        func discard(_ token: CoverToken) {
            discards += 1
            discarded.append(token)
            timeline.record("discard")
        }
    }

    @MainActor final class RecordingHoists: HoistPlane {
        let timeline: Timeline
        private(set) var sets: [[HoistBinding]] = []
        var current: [HoistBinding] { sets.last ?? [] }

        init(_ timeline: Timeline) { self.timeline = timeline }

        func setHoists(_ bindings: [HoistBinding], feedback: EventSink) {
            sets.append(bindings)
            timeline.record("hoists[" + bindings.map { "w\($0.window.raw)" }.joined(separator: ",") + "]")
        }
    }

    @MainActor final class RecordingPointer: Executor {
        let timeline: Timeline
        private(set) var batches: [[Effect]] = []

        init(_ timeline: Timeline) { self.timeline = timeline }

        func execute(_ effects: [Effect], feedback: EventSink) {
            batches.append(effects)
            timeline.record("pointer[\(effects.map(Self.name).joined(separator: ","))]")
        }

        static func name(_ effect: Effect) -> String {
            switch effect {
            case .setCursorHidden(let hidden): return hidden ? "hide" : "show"
            case .warpPointer(let rect):      return "warp@\(Int(rect.midX))"
            default:                          return "?"
            }
        }
    }

    @MainActor final class RecordingLauncher: ProcessLauncher {
        let timeline: Timeline
        private(set) var launched: [String] = []

        init(_ timeline: Timeline) { self.timeline = timeline }

        func launch(_ line: String) {
            launched.append(line)
            timeline.record("exec[\(line)]")
        }
    }

    @MainActor final class EventLog {
        private(set) var events: [Event] = []
        lazy var sink = EventSink { [self] event in events.append(event) }
    }

    static func harness() -> (CompositingExecutor, RecordingPlane, RecordingTruth, Timeline, EventLog) {
        let (executor, surface, truth, _, timeline, log) = fullHarness()
        return (executor, surface, truth, timeline, log)
    }

    static func fullHarness() -> (CompositingExecutor, RecordingPlane, RecordingTruth,
                                  RecordingStore, Timeline, EventLog) {
        let timeline = Timeline()
        let surface = RecordingPlane(timeline)
        let truth = RecordingTruth(timeline)
        let store = RecordingStore(timeline)
        return (CompositingExecutor(surface: surface, hoists: RecordingHoists(timeline),
                                    store: store, truth: truth,
                                    pointer: RecordingPointer(timeline),
                                    launcher: RecordingLauncher(timeline)),
                surface, truth, store, timeline, EventLog())
    }

    static func execHarness() -> (CompositingExecutor, RecordingLauncher, Timeline, EventLog) {
        let timeline = Timeline()
        let launcher = RecordingLauncher(timeline)
        return (CompositingExecutor(surface: RecordingPlane(timeline),
                                    hoists: RecordingHoists(timeline),
                                    store: RecordingStore(timeline),
                                    truth: RecordingTruth(timeline),
                                    pointer: RecordingPointer(timeline),
                                    launcher: launcher),
                launcher, timeline, EventLog())
    }

    @MainActor final class RecordingScrims: ScrimPlane {
        let timeline: Timeline
        init(_ timeline: Timeline) { self.timeline = timeline }
        func setScrims(_ bindings: [ScrimBinding], on monitor: MonitorId, change: ScrimChange,
                       moving: Set<WindowId>) {
            let windows = bindings.map { "\($0.window.raw)" }.joined(separator: ",")
            timeline.record("\(change)@\(monitor.raw)(\(windows))")
        }
        func setTarp(_ tarp: Tarp?, on monitor: MonitorId) {
            let windows = (tarp?.slots.keys.map(\.raw).sorted() ?? []).map { "\($0)" }
            timeline.record("tarp@\(monitor.raw)(\(windows.joined(separator: ",")))")
        }
        func setCovered(_ covered: Bool, on monitor: MonitorId) {
            timeline.record("\(covered ? "covered" : "uncovered")@\(monitor.raw)")
        }
        func setDesktopShown(_ shown: Bool, on monitor: MonitorId) {
            timeline.record("desktop \(shown ? "shown" : "unshown")@\(monitor.raw)")
        }
    }

    static func scrimHarness() -> (CompositingExecutor, RecordingPlane, Timeline, EventLog) {
        let timeline = Timeline()
        let surface = RecordingPlane(timeline)
        return (CompositingExecutor(surface: surface, hoists: RecordingHoists(timeline),
                                    store: RecordingStore(timeline),
                                    truth: RecordingTruth(timeline),
                                    pointer: RecordingPointer(timeline),
                                    scrims: RecordingScrims(timeline),
                                    launcher: RecordingLauncher(timeline)),
                surface, timeline, EventLog())
    }

    static func pointerHarness() -> (CompositingExecutor, RecordingPointer, RecordingTruth,
                                     Timeline, EventLog) {
        let timeline = Timeline()
        let pointer = RecordingPointer(timeline)
        let truth = RecordingTruth(timeline)
        return (CompositingExecutor(surface: RecordingPlane(timeline),
                                    hoists: RecordingHoists(timeline),
                                    store: RecordingStore(timeline),
                                    truth: truth, pointer: pointer,
                                    launcher: RecordingLauncher(timeline)),
                pointer, truth, timeline, EventLog())
    }

    /// The scrim plane is the one authority on the veil; the cover asks it rather than deciding again.
    @Test func aScrimSetIsFollowedByTheCoversOwnVeils() {
        let (executor, _, timeline, log) = Self.scrimHarness()
        let binding = ScrimBinding(window: WindowId(1), veil: 0.3)
        executor.execute([.setScrims(MonitorId(1), [binding], .dissolve, moving: [])], feedback: log.sink)
        #expect(timeline.entries == ["dissolve@1(1)", "veils"])
    }

    @Test func oneRunOfSetsAsksTheCoverOnce() {
        let (executor, _, timeline, log) = Self.scrimHarness()
        let first = ScrimBinding(window: WindowId(1), veil: 0.3)
        let second = ScrimBinding(window: WindowId(2), veil: 0.3)
        executor.execute([.setScrims(MonitorId(1), [first], .dissolve, moving: []),
                          .setScrims(MonitorId(2), [second], .dissolve, moving: [])], feedback: log.sink)
        #expect(timeline.entries == ["dissolve@1(1)", "dissolve@2(2)", "veils"])
    }

    /// Uncovered as the dismissal begins, not when the fade ends: the fade is what reveals it.
    @Test func theScrimPlaneHearsWhenACoverStandsOverItAndWhenItLifts() {
        let (executor, _, timeline, log) = Self.scrimHarness()
        executor.execute([.beginTransition(MonitorId(1), [])], feedback: log.sink)
        executor.execute([.endTransition(MonitorId(1), fade: Motion.animatedFade)], feedback: log.sink)

        let covering = timeline.entries.filter { $0.contains("covered") }
        #expect(covering == ["covered@1", "uncovered@1"])
    }

    /// An empty set is what tells the store the last set is over.
    @Test func keptStillsReachTheStoreAsOneSet() {
        let (executor, _, timeline, log) = Self.scrimHarness()
        let size = Size(width: 10, height: 10)
        executor.execute([.keepStills(MonitorId(1), [WindowId(5): size, WindowId(3): size]),
                          .keepStills(MonitorId(2), [:])],
                         feedback: log.sink)
        #expect(timeline.entries == ["keep@1[3,5]", "keep@2[]"])
        #expect(log.events.isEmpty)
    }

    @Test func aLiftedSetReachesThePlaneLifted() {
        let (executor, _, timeline, log) = Self.scrimHarness()
        executor.execute([.setScrims(MonitorId(1), [], .cut, moving: [])], feedback: log.sink)
        #expect(timeline.entries == ["cut@1()", "veils"])
    }

    @Test func everyEffectIsAssignedToAPlane() {
        #expect(CompositingExecutor.plane(of: .beginTransition(MonitorId(1), [])) == .presentation)
        #expect(CompositingExecutor.plane(of: .extendCover(MonitorId(1), [])) == .presentation)
        #expect(CompositingExecutor.plane(of: .setLayerFrame(LayerId(1), .zero)) == .presentation)
        #expect(CompositingExecutor.plane(of: .setLayerOpacity(LayerId(1), 0.5)) == .presentation)
        #expect(CompositingExecutor.plane(of: .setCoverScale(MonitorId(1), 0.9)) == .presentation)
        #expect(CompositingExecutor.plane(of: .endTransition(MonitorId(1), fade: Motion.animatedFade)) == .presentation)
        #expect(CompositingExecutor.plane(of: .setFrame(WindowId(1), .zero)) == .truth)
        #expect(CompositingExecutor.plane(of: .park(WindowId(1), .zero)) == .truth)
        #expect(CompositingExecutor.plane(of: .focus(WindowId(1))) == .truth)
        #expect(CompositingExecutor.plane(of: .raise(WindowId(1))) == .truth)
        #expect(CompositingExecutor.plane(of: .closeWindow(WindowId(1))) == .truth)
        #expect(CompositingExecutor.plane(of: .capture(MonitorId(1), WindowId(1), size: .zero)) == .capture)
        #expect(CompositingExecutor.plane(of: .keepStills(MonitorId(1), [:])) == .capture)
        #expect(CompositingExecutor.plane(of: .refreshLayer(LayerId(1))) == .presentation)
        #expect(CompositingExecutor.plane(of: .hideLayer(LayerId(1))) == .presentation)
        #expect(CompositingExecutor.plane(of: .setCursorHidden(true)) == .pointer)
        #expect(CompositingExecutor.plane(of: .warpPointer(into: .zero)) == .pointer)
        #expect(CompositingExecutor.plane(of: .exec("ghostty")) == .system)
        #expect(CompositingExecutor.plane(of: .override(.reset(key: nil))) == .config)
    }

    /// The pointer is gone before the first window moves under it.
    @Test func aHideReachesThePointerPlaneAheadOfTheTruthPlane() {
        let (executor, pointer, truth, timeline, log) = Self.pointerHarness()
        executor.execute([.setCursorHidden(true), .setFrame(WindowId(1), .zero)], feedback: log.sink)
        #expect(timeline.entries == ["pointer[hide]", "truth[setFrame1]"])
        #expect(pointer.batches == [[.setCursorHidden(true)]])
        #expect(truth.batches.count == 1)
    }

    @Test func anExecReachesTheLauncherAndNoOtherPlane() {
        let (executor, launcher, timeline, log) = Self.execHarness()
        let line = "osascript -e 'tell application \"Ghostty\" to new window'"
        executor.execute([.exec(line)], feedback: log.sink)

        #expect(launcher.launched == [line])
        #expect(timeline.entries == ["exec[\(line)]"])
        #expect(log.events.isEmpty)             // unacked by contract
    }

    @Test func execKeepsItsPlaceInEmissionOrder() {
        let (executor, launcher, timeline, log) = Self.execHarness()
        executor.execute([.focus(WindowId(1)), .exec("a"), .exec("b"), .raise(WindowId(2))],
                         feedback: log.sink)

        #expect(launcher.launched == ["a", "b"])
        #expect(timeline.entries == ["truth[focus1]", "exec[a]", "exec[b]", "truth[raise2]"])
    }

    /// The reload it causes is the daemon's, and arrives as `configChanged` rather than as an ack.
    @Test func anOverrideReachesItsHandlerAndNoPlane() {
        let (executor, launcher, timeline, log) = Self.execHarness()
        var heard: [OverrideIntent] = []
        executor.onOverride = { heard.append($0) }
        let toggle = OverrideIntent.toggle(key: "focus.unfocused-opacity", value: "1")
        executor.execute([.override(toggle), .override(.reset(key: nil))], feedback: log.sink)

        #expect(heard == [toggle, .reset(key: nil)])
        #expect(timeline.entries.isEmpty)
        #expect(launcher.launched.isEmpty)
        #expect(log.events.isEmpty)
    }

    @Test func aBatchIsSplitIntoMaximalContiguousRuns() {
        let runs = CompositingExecutor.runs(of: [
            .beginTransition(MonitorId(1), Self.bindings),
            .setFrame(WindowId(1), Self.rect(0)),
            .park(WindowId(2), Self.rect(0)),
            .setLayerFrame(LayerId(1), Self.rect(0)),
        ])
        #expect(runs.map(\.plane) == [.presentation, .truth, .presentation])
        #expect(runs.map(\.effects.count) == [1, 2, 1])
    }

    @Test func anEmptyBatchProducesNoRuns() {
        #expect(CompositingExecutor.runs(of: []).isEmpty)
    }

    @Test func theCoverIsRaisedBeforeTheRealWindowsTeleport() {
        // The reducer holds teleports for `coverOnScreen`, so it never builds this batch, but the
        // routing rule stands on its own.
        let (executor, _, _, timeline, log) = Self.harness()
        executor.execute([.beginTransition(MonitorId(1), Self.bindings),
                          .setFrame(WindowId(1), Self.rect(0)),
                          .park(WindowId(2), Self.rect(9999))], feedback: log.sink)

        #expect(timeline.entries == ["beginFrame", "raise@1(1,2)", "endFrame", "truth[setFrame1,park2]"])
    }

    @Test func theRaiseAcksOnlyWhenTheCoverReachesTheScreen() {
        let (executor, surface, _, _, log) = Self.harness()
        executor.execute([.beginTransition(MonitorId(1), Self.bindings)], feedback: log.sink)

        #expect(log.events.isEmpty)
        surface.heldFence?()
        #expect(log.events == [.coverOnScreen(MonitorId(1))])
    }

    @Test func emissionOrderSurvivesAPlaneChangeInEitherDirection() {
        // A "presentation first, then the rest" partition would reorder this; contiguous runs don't.
        let (executor, _, _, timeline, log) = Self.harness()
        executor.execute([.focus(WindowId(1)),
                          .setLayerFrame(LayerId(1), Self.rect(10)),
                          .raise(WindowId(2))], feedback: log.sink)

        #expect(timeline.entries == ["truth[focus1]", "beginFrame", "blit(1@10)", "endFrame",
                                     "truth[raise2]"])
    }

    @Test func aTicksBlitsAllLandInOneFrame() {
        let (executor, _, _, timeline, log) = Self.harness()
        executor.execute([.setLayerFrame(LayerId(1), Self.rect(10)),
                          .setLayerFrame(LayerId(2), Self.rect(20)),
                          .setLayerFrame(LayerId(3), Self.rect(30))], feedback: log.sink)

        #expect(timeline.entries == ["beginFrame", "blit(1@10)", "blit(2@20)", "blit(3@30)", "endFrame"])
    }

    /// One transaction, so the strip never shrinks a frame ahead of the layers inside it.
    @Test func aPinchingFrameLandsInOneTransaction() {
        let (executor, _, _, timeline, log) = Self.harness()
        executor.execute([.setCoverScale(MonitorId(1), 0.9),
                          .setLayerFrame(LayerId(1), Self.rect(10)), .setLayerOpacity(LayerId(1), 0.5)],
                         feedback: log.sink)

        #expect(timeline.entries == ["beginFrame", "scale@1(0.9)", "blit(1@10)", "opacity(1=0.5)",
                                     "endFrame"])
    }

    @Test func aTruthOnlyBatchOpensNoFrame() {
        let (executor, _, truth, timeline, log) = Self.harness()
        executor.execute([.focus(WindowId(1)), .raise(WindowId(2))], feedback: log.sink)

        #expect(!timeline.entries.contains("beginFrame"))
        #expect(truth.batches == [[.focus(WindowId(1)), .raise(WindowId(2))]])
    }

    /// The batch is the unit: one shareable-content fetch, one fan-out, one set of acks.
    @Test func aRunOfCapturesReachesTheStoreAsASingleBatch() {
        let (executor, _, truth, store, timeline, log) = Self.fullHarness()
        let size = Size(width: 800, height: 600)
        executor.execute([.capture(MonitorId(1), WindowId(1), size: size),
                          .capture(MonitorId(1), WindowId(2), size: size),
                          .capture(MonitorId(1), WindowId(3), size: .zero)], feedback: log.sink)

        #expect(store.requests == [[CaptureTarget(id: WindowId(1), size: size),
                                    CaptureTarget(id: WindowId(2), size: size),
                                    CaptureTarget(id: WindowId(3), size: .zero)]])
        #expect(truth.batches.isEmpty)
        #expect(!timeline.entries.contains("beginFrame"))
    }

    /// The reducer's capture batches are captures alone, but a mixed one must still keep its order.
    @Test func captureRunsKeepTheirPlaceAmongTheOtherPlanes() {
        let (executor, _, _, _, timeline, log) = Self.fullHarness()
        executor.execute([.focus(WindowId(1)),
                          .capture(MonitorId(1), WindowId(1), size: .zero), .capture(MonitorId(1), WindowId(2), size: .zero),
                          .setLayerFrame(LayerId(1), Self.rect(0))], feedback: log.sink)

        #expect(timeline.entries == ["truth[focus1]", "capture@1[1,2]",
                                     "beginFrame", "blit(1@0)", "endFrame"])
    }

    // The cover that grows

    /// Split across two frames, a newcomer shows for one refresh where its capture was taken.
    @Test func growingTheCoverAndPlacingTheNewLayerAreOneFrame() {
        let (executor, _, _, timeline, log) = Self.harness()
        executor.execute([.extendCover(MonitorId(1), [LayerBinding(window: WindowId(3), layer: LayerId(3))]),
                          .setLayerFrame(LayerId(1), Self.rect(10)),
                          .setLayerFrame(LayerId(3), Self.rect(20))], feedback: log.sink)

        #expect(timeline.entries == ["beginFrame", "extend@1(3)", "blit(1@10)", "blit(3@20)", "endFrame"])
    }

    /// An extra frame would inflate the only smoothness number there is.
    @Test func growingTheCoverCountsAsOneFrameNotTwo() {
        let (executor, _, _, _, log) = Self.harness()
        var reported: Int?
        executor.onCoverDismissed = { _, frames, _ in reported = frames }

        executor.execute([.beginTransition(MonitorId(1), Self.bindings)], feedback: log.sink)
        executor.execute([.setLayerFrame(LayerId(1), Self.rect(0))], feedback: log.sink)
        executor.execute([.extendCover(MonitorId(1), [LayerBinding(window: WindowId(3), layer: LayerId(3))]),
                          .setLayerFrame(LayerId(3), Self.rect(1))], feedback: log.sink)
        executor.execute([.endTransition(MonitorId(1), fade: Motion.animatedFade)], feedback: log.sink)

        #expect(reported == 2)
    }

    /// A raise can sit behind a window-server deferral for hundreds of milliseconds; that isn't animation.
    @Test func aCoverIsTimedFromTheGlassAndNotFromTheRaise() {
        let (executor, surface, _, _, log) = Self.harness()
        var reported: TimeInterval?
        executor.onCoverDismissed = { _, _, seconds in reported = seconds }

        executor.execute([.beginTransition(MonitorId(1), Self.bindings)], feedback: log.sink)
        usleep(60_000)
        surface.heldFence?()
        executor.execute([.setLayerFrame(LayerId(1), Self.rect(0))], feedback: log.sink)
        executor.execute([.endTransition(MonitorId(1), fade: Motion.animatedFade)], feedback: log.sink)

        // What follows the fence costs microseconds; timed from the raise it would be over 60 ms.
        #expect((reported ?? .infinity) < 0.03, "the wait before the glass is not animation")
    }

    /// The stills are on screen for the whole cross-fade, held by `CALayer.contents`.
    @Test func theStillsAreReleasedOnlyAfterTheCrossFadeCompletes() {
        let (executor, surface, _, store, timeline, log) = Self.fullHarness()
        surface.completesDismissal = false
        executor.execute([.endTransition(MonitorId(1), fade: Motion.animatedFade)], feedback: log.sink)
        #expect(store.discards == 0)

        surface.heldCompletion?()
        #expect(store.discards == 1)
        // `closeCover` lands with `endTransition`, before the fade, so a command arriving mid-fade
        // opens a new cover with its own base. Only the release waits for the fade.
        #expect(timeline.entries == ["beginFrame", "endFrame", "closeCover@1", "dismiss@1", "discard"])
        #expect(store.discarded.count == 1)
    }

    /// The core prices the fade; the shell only plays it.
    @Test func eachDismissalLeavesOverTheLengthItCarries() {
        for fade in [Motion.animatedFade, Motion.snappedFade] {
            let (executor, surface, _, _, log) = Self.harness()
            executor.execute([.endTransition(MonitorId(1), fade: fade)], feedback: log.sink)
            #expect(surface.dismissedOver == fade)
        }
        // About two frames at 60 Hz, which reads as a seam rather than as motion.
        #expect(Motion.snappedFade <= 0.05)
        #expect(Motion.snappedFade < Motion.animatedFade)
    }

    @Test func aSnappedDismissalTearsTheCoverDownLikeAnyOther() {
        let (executor, _, _, store, timeline, log) = Self.fullHarness()
        executor.execute([.endTransition(MonitorId(1), fade: Motion.snappedFade)], feedback: log.sink)

        #expect(timeline.entries == ["beginFrame", "endFrame", "closeCover@1", "dismiss@1", "discard"])
        #expect(store.discards == 1)
        #expect(log.events.contains(.crossfadeDone(MonitorId(1))))
    }

    @Test func theCrossFadeStartsOnlyAfterTheFinalFrameIsCommitted() {
        // The last tick of a scroll emits its blits *and* `endTransition` in one batch; fading before
        // committing them would cross-fade away from a stale frame.
        let (executor, _, _, timeline, log) = Self.harness()
        executor.execute([.setLayerFrame(LayerId(1), Self.rect(42)), .endTransition(MonitorId(1), fade: Motion.animatedFade)], feedback: log.sink)

        #expect(timeline.entries == ["beginFrame", "blit(1@42)", "endFrame",
                                     "closeCover@1", "dismiss@1", "discard"])
    }

    /// Only after the run, so what `watch presentation` reports is what the glass is about to show.
    @Test func everyPresentationRunEndsByReportingItWasPresented() {
        let (executor, _, _, timeline, log) = Self.harness()
        executor.onPresented = { timeline.record("presented") }
        executor.execute([.setLayerFrame(LayerId(1), Self.rect(42)), .endTransition(MonitorId(1), fade: Motion.animatedFade)],
                         feedback: log.sink)
        executor.execute([.setLayerFrame(LayerId(2), Self.rect(7))], feedback: log.sink)

        #expect(timeline.entries == ["beginFrame", "blit(1@42)", "endFrame",
                                     "closeCover@1", "dismiss@1", "discard", "presented",
                                     "beginFrame", "blit(2@7)", "endFrame", "presented"])
    }

    @Test func aFinishedCrossFadeAcksCrossfadeDone() {
        let (executor, _, _, _, log) = Self.harness()
        executor.execute([.endTransition(MonitorId(1), fade: Motion.animatedFade)], feedback: log.sink)

        #expect(log.events == [.crossfadeDone(MonitorId(1))])
    }

    @Test func anInFlightCrossFadeAcksNothingUntilItLands() {
        let (executor, surface, _, _, log) = Self.harness()
        surface.completesDismissal = false
        executor.execute([.endTransition(MonitorId(1), fade: Motion.animatedFade)], feedback: log.sink)
        #expect(log.events.isEmpty)

        surface.heldCompletion?()
        #expect(log.events == [.crossfadeDone(MonitorId(1))])
    }

    @MainActor final class Counter { var frames: Int? }

    @Test func theFrameCounterCountsFramesNotLayers() {
        let (executor, _, _, _, log) = Self.harness()
        let counter = Counter()
        executor.onCoverDismissed = { _, frames, _ in counter.frames = frames }

        executor.execute([.beginTransition(MonitorId(1), Self.bindings)], feedback: log.sink)
        for step in 0..<3 {
            executor.execute([.setLayerFrame(LayerId(1), Self.rect(Double(step))),
                              .setLayerFrame(LayerId(2), Self.rect(Double(step)))], feedback: log.sink)
        }
        executor.execute([.endTransition(MonitorId(1), fade: Motion.animatedFade)], feedback: log.sink)

        #expect(counter.frames == 3)
    }

    /// A hide is a correction, not motion; the layers that are moving blit in the same run.
    @Test func aHideReachesTheSurfaceAndIsNotCountedAsAFrame() {
        let (executor, surface, _, _, log) = Self.harness()
        let counter = Counter()
        executor.onCoverDismissed = { _, frames, _ in counter.frames = frames }

        executor.execute([.beginTransition(MonitorId(1), Self.bindings)], feedback: log.sink)
        executor.execute([.setLayerFrame(LayerId(1), Self.rect(0)),
                          .hideLayer(LayerId(2))], feedback: log.sink)
        executor.execute([.endTransition(MonitorId(1), fade: Motion.animatedFade)], feedback: log.sink)

        #expect(counter.frames == 1)
        #expect(surface.timeline.entries.contains("hide(2)"))
        #expect(surface.timeline.entries.firstIndex(of: "hide(2)")
                    .map { $0 < (surface.timeline.entries.lastIndex(of: "endFrame") ?? 0) } == true,
                "inside the frame, not after it")
    }

    /// Counted, a transition whose stand-ins all sharpened would read smoother than an identical one
    /// that needed none.
    @Test func aRefreshIsNotCountedAsAFrame() {
        let (executor, surface, _, _, log) = Self.harness()
        let counter = Counter()
        executor.onCoverDismissed = { _, frames, _ in counter.frames = frames }

        executor.execute([.beginTransition(MonitorId(1), Self.bindings)], feedback: log.sink)
        executor.execute([.setLayerFrame(LayerId(1), Self.rect(0))], feedback: log.sink)
        executor.execute([.refreshLayer(LayerId(1)), .refreshLayer(LayerId(2))], feedback: log.sink)
        executor.execute([.endTransition(MonitorId(1), fade: Motion.animatedFade)], feedback: log.sink)

        #expect(counter.frames == 1)
        #expect(surface.timeline.entries.contains("refresh(1)"))
        #expect(surface.timeline.entries.contains("refresh(2)"))
    }

    @Test func aRefreshSharesTheFrameOfTheBlitsAroundIt() {
        let (executor, surface, _, _, log) = Self.harness()
        executor.execute([.beginTransition(MonitorId(1), Self.bindings)], feedback: log.sink)
        surface.timeline.record("—")

        executor.execute([.setLayerFrame(LayerId(1), Self.rect(7)),
                          .refreshLayer(LayerId(1)),
                          .setLayerFrame(LayerId(2), Self.rect(7))], feedback: log.sink)

        let frame = surface.timeline.entries.drop { $0 != "—" }.dropFirst()
        #expect(Array(frame) == ["beginFrame", "blit(1@7)", "refresh(1)", "blit(2@7)", "endFrame"])
    }

    @Test func theFrameCounterResetsWithEachCover() {
        let (executor, _, _, _, log) = Self.harness()
        let counter = Counter()
        executor.onCoverDismissed = { _, frames, _ in counter.frames = frames }

        for _ in 0..<2 {
            executor.execute([.beginTransition(MonitorId(1), Self.bindings)], feedback: log.sink)
            executor.execute([.setLayerFrame(LayerId(1), Self.rect(0))], feedback: log.sink)
            executor.execute([.endTransition(MonitorId(1), fade: Motion.animatedFade)], feedback: log.sink)
        }

        #expect(counter.frames == 1)
    }

    @Test func presentationEffectsNeverReachTheTruthPlane() {
        let (executor, _, truth, _, log) = Self.harness()
        executor.execute([.beginTransition(MonitorId(1), Self.bindings),
                          .setLayerFrame(LayerId(1), Self.rect(0)),
                          .endTransition(MonitorId(1), fade: Motion.animatedFade)], feedback: log.sink)

        #expect(truth.batches.isEmpty)
    }
}

@Suite @MainActor struct CompositorTests {

    typealias Timeline = CompositingExecutorTests.Timeline

    static let bindings = CompositingExecutorTests.bindings
    static let otherBindings = [LayerBinding(window: WindowId(3), layer: LayerId(3))]

    @MainActor final class RecordingSurface: CoverSurface {
        let timeline: Timeline
        let name: String
        var completesDismissal = true
        private(set) var heldCompletion: (@MainActor () -> Void)?
        /// Always held: a real fence is a refresh away.
        private(set) var heldFence: (@MainActor () -> Void)?
        private(set) var dismissedOver: TimeInterval?
        var drawn: [DrawnWindow] = []

        init(_ timeline: Timeline, _ name: String) {
            self.timeline = timeline
            self.name = name
        }

        func raiseCover(_ bindings: [LayerBinding], onScreen: @escaping @MainActor () -> Void) {
            timeline.record("raise\(name)(\(bindings.map { "\($0.layer.raw)" }.joined(separator: ",")))")
            heldFence = onScreen
        }
        func extendCover(_ bindings: [LayerBinding]) {
            timeline.record("extend\(name)(\(bindings.map { "\($0.layer.raw)" }.joined(separator: ",")))")
        }
        func setClearing(_ pins: [PinnedFrame]) {
            timeline.record("clear\(name)(\(Timeline.pins(pins)))")
        }
        func elevate(_ layer: LayerId) { timeline.record("elevate\(name)(\(layer.raw))") }
        func setLayerFrame(_ layer: LayerId, to rect: Rect) {
            timeline.record("blit\(name)(\(layer.raw)@\(Int(rect.minX)))")
        }
        func setLayerOpacity(_ layer: LayerId, to opacity: Double) {
            timeline.record("opacity\(name)(\(layer.raw)=\(opacity))")
        }
        func setScale(_ scale: Double) { timeline.record("scale\(name)(\(scale))") }
        func hideLayer(_ layer: LayerId) { timeline.record("hide\(name)(\(layer.raw))") }
        func refreshLayer(_ layer: LayerId) { timeline.record("refresh\(name)(\(layer.raw))") }
        func refreshVeils() { timeline.record("veils\(name)") }
        func dismiss(over duration: TimeInterval, completion: @escaping @MainActor () -> Void) {
            dismissedOver = duration
            timeline.record("dismiss\(name)")
            if completesDismissal { completion() } else { heldCompletion = completion }
        }
    }

    static func plane(_ count: Int) -> (Compositor, [RecordingSurface], Timeline) {
        let timeline = Timeline()
        let surfaces = (0..<count).map { RecordingSurface(timeline, "@\($0 + 1)") }
        let compositor = Compositor(surfaces: surfaces.enumerated().map {
            (MonitorId(UInt64($0.offset + 1)), $0.element as any CoverSurface)
        })
        return (compositor, surfaces, timeline)
    }

    @Test func aRaiseReachesOnlyTheDisplayItNames() {
        let (compositor, _, timeline) = Self.plane(2)
        compositor.raiseCover(on: MonitorId(2), Self.otherBindings) { }
        #expect(timeline.entries == ["raise@2(3)"])
    }

    @Test func aLayerCallGoesToTheDisplayThatMintedIt() {
        let (compositor, _, timeline) = Self.plane(2)
        compositor.raiseCover(on: MonitorId(1), Self.bindings) { }
        compositor.raiseCover(on: MonitorId(2), Self.otherBindings) { }

        compositor.setLayerFrame(LayerId(1), to: Rect(x: 10, y: 0, width: 1, height: 1))
        compositor.setLayerFrame(LayerId(3), to: Rect(x: 20, y: 0, width: 1, height: 1))
        compositor.elevate(LayerId(3))
        compositor.refreshLayer(LayerId(1))
        compositor.hideLayer(LayerId(2))
        compositor.setLayerOpacity(LayerId(3), to: 0.5)
        #expect(timeline.entries == ["raise@1(1,2)", "raise@2(3)",
                                     "blit@1(1@10)", "blit@2(3@20)", "elevate@2(3)", "refresh@1(1)",
                                     "hide@1(2)", "opacity@2(3=0.5)"])
    }

    @Test func aScaleGoesToTheDisplayItNames() {
        let (compositor, _, timeline) = Self.plane(2)
        compositor.setScale(on: MonitorId(2), 0.9)
        #expect(timeline.entries == ["scale@2(0.9)"])
    }

    /// A fading cover is a picture of the truth, so a reader is handed back to the window server as
    /// the fade begins.
    @Test func whatIsDrawnIsWhatTheCoversThatAreUpDraw() {
        let (compositor, surfaces, _) = Self.plane(2)
        func window(_ id: UInt64) -> DrawnWindow {
            DrawnWindow(window: WindowId(id), frame: .zero, opacity: 1, focused: false, cornerRadius: 12)
        }
        surfaces[0].drawn = [window(1), window(2)]
        surfaces[1].drawn = [window(3)]
        surfaces[0].completesDismissal = false
        #expect(compositor.drawn.isEmpty)

        compositor.raiseCover(on: MonitorId(2), Self.otherBindings) { }
        compositor.raiseCover(on: MonitorId(1), Self.bindings) { }
        #expect(compositor.drawn.map(\.window) == [WindowId(1), WindowId(2), WindowId(3)])

        compositor.dismiss(on: MonitorId(1), over: 0.2) { }
        #expect(compositor.drawn.map(\.window) == [WindowId(3)])
        compositor.setSurfaces([])
        #expect(compositor.drawn.isEmpty)
    }

    /// Not fanned out to every surface on the chance that one still holds it.
    @Test func aLayerFromAClosedCoverReachesNoSurface() {
        let (compositor, _, timeline) = Self.plane(2)
        compositor.raiseCover(on: MonitorId(1), Self.bindings) { }
        compositor.dismiss(on: MonitorId(1), over: 0.04) { }
        compositor.setLayerFrame(LayerId(1), to: .zero)
        #expect(timeline.entries == ["raise@1(1,2)", "dismiss@1"])
    }

    @Test func anExtensionsLayersRouteToTheCoverTheyGrew() {
        let (compositor, _, timeline) = Self.plane(2)
        compositor.raiseCover(on: MonitorId(2), Self.otherBindings) { }
        compositor.extendCover(on: MonitorId(2), Self.bindings)
        compositor.setLayerFrame(LayerId(2), to: Rect(x: 5, y: 0, width: 1, height: 1))
        #expect(timeline.entries == ["raise@2(3)", "extend@2(1,2)", "blit@2(2@5)"])
    }

    /// `coverOnScreen` entitles the reducer to teleport only the windows that cover shows.
    @Test func theOnScreenReportComesFromItsOwnDisplaysFence() {
        let (compositor, surfaces, _) = Self.plane(2)
        var first = 0, second = 0
        compositor.raiseCover(on: MonitorId(1), Self.bindings) { first += 1 }
        compositor.raiseCover(on: MonitorId(2), Self.otherBindings) { second += 1 }
        #expect(first == 0 && second == 0)

        surfaces[1].heldFence?()
        #expect(first == 0 && second == 1)
        surfaces[0].heldFence?()
        #expect(first == 1 && second == 1)
    }

    /// A second report would be a teleport the reducer has already made.
    @Test func theOnScreenReportIsMadeOnlyOnce() {
        let (compositor, surfaces, _) = Self.plane(2)
        var reports = 0
        compositor.raiseCover(on: MonitorId(1), Self.bindings) { reports += 1 }
        surfaces[0].heldFence?()
        surfaces[0].heldFence?()
        #expect(reports == 1)
    }

    /// Or a cover that replaced another would be reported on screen before it is.
    @Test func aFenceFromASupersededRaiseIsDropped() {
        let (compositor, surfaces, _) = Self.plane(2)
        var first = 0, second = 0
        compositor.raiseCover(on: MonitorId(1), Self.bindings) { first += 1 }
        let stale = surfaces[0].heldFence
        compositor.raiseCover(on: MonitorId(1), Self.bindings) { second += 1 }

        stale?()
        #expect(first == 0 && second == 0)
        surfaces[0].heldFence?()
        #expect(first == 0 && second == 1)
    }

    /// Its overlay's display link is for a screen that's gone, so a fence on it would never fire.
    @Test func aDepartedDisplayIsNotWaitedOnAndIsNotRaised() {
        let (compositor, _, timeline) = Self.plane(2)
        compositor.isAttached = { $0 == MonitorId(1) }

        var reports = 0
        compositor.raiseCover(on: MonitorId(2), Self.otherBindings) { reports += 1 }
        #expect(timeline.entries.isEmpty)
        #expect(reports == 1)
    }

    /// Taking a cover down is always safe, and a display that left mustn't come back holding a stale
    /// photograph.
    @Test func aDismissalIsNotGatedOnBeingAttached() {
        let (compositor, _, timeline) = Self.plane(2)
        compositor.isAttached = { $0 == MonitorId(1) }
        compositor.dismiss(on: MonitorId(2), over: 0.2) { }
        #expect(timeline.entries == ["dismiss@2"])
    }

    /// A cover half down is still a cover, so `crossfadeDone` waits for *its* dissolve.
    @Test func theDismissalCompletesWhenItsOwnSurfaceHasFaded() {
        let (compositor, surfaces, _) = Self.plane(2)
        for surface in surfaces { surface.completesDismissal = false }
        var done = 0
        compositor.dismiss(on: MonitorId(1), over: 0.22) { done += 1 }
        #expect(surfaces[0].dismissedOver == 0.22)
        #expect(surfaces[1].dismissedOver == nil)

        surfaces[1].heldCompletion?()
        #expect(done == 0)
        surfaces[0].heldCompletion?()
        #expect(done == 1)
    }

    @Test func aRaiseForAnUnknownDisplayReportsAtOnce() {
        let (compositor, _, timeline) = Self.plane(1)
        var reports = 0
        compositor.raiseCover(on: MonitorId(9), Self.bindings) { reports += 1 }
        compositor.dismiss(on: MonitorId(9), over: 0.04) { reports += 1 }
        #expect(reports == 2)
        #expect(timeline.entries.isEmpty)
    }

    // Hot-plug — the display set changing under a live plane

    @Test func aSurfaceAddedForANewDisplayStartsRoutingAtOnce() {
        let (compositor, surfaces, timeline) = Self.plane(1)
        let arriving = RecordingSurface(timeline, "@2")
        compositor.setSurfaces([(MonitorId(1), surfaces[0]), (MonitorId(2), arriving)])

        compositor.raiseCover(on: MonitorId(2), Self.otherBindings) { }
        #expect(timeline.entries == ["raise@2(3)"])
    }

    /// Or a `setLayerFrame` for a screen that has gone would land on whichever surface took its place.
    @Test func retiringASurfaceDropsTheLayersMintedOnIt() {
        let (compositor, surfaces, timeline) = Self.plane(2)
        compositor.raiseCover(on: MonitorId(1), Self.bindings) { }
        compositor.raiseCover(on: MonitorId(2), Self.otherBindings) { }

        compositor.setSurfaces([(MonitorId(2), surfaces[1])])
        compositor.setLayerFrame(LayerId(1), to: .zero)
        compositor.setLayerFrame(LayerId(3), to: Rect(x: 5, y: 0, width: 1, height: 1))
        #expect(timeline.entries == ["raise@1(1,2)", "raise@2(3)", "blit@2(3@5)"])
    }

    @Test func aFenceFromARetiredSurfaceIsDropped() {
        let (compositor, surfaces, _) = Self.plane(2)
        var reports = 0
        compositor.raiseCover(on: MonitorId(1), Self.bindings) { reports += 1 }
        compositor.setSurfaces([(MonitorId(2), surfaces[1])])

        surfaces[0].heldFence?()
        #expect(reports == 0)
    }

    @Test func aSingleSurfacePlaneIsAPassThrough() {
        let timeline = Timeline()
        let surface = RecordingSurface(timeline, "")
        let compositor = Compositor(monitor: MonitorId(1), surface: surface)
        var onScreen = 0, done = 0
        compositor.raiseCover(on: MonitorId(1), Self.bindings) { onScreen += 1 }
        surface.heldFence?()
        compositor.dismiss(on: MonitorId(1), over: 0.04) { done += 1 }
        #expect(onScreen == 1 && done == 1)
        #expect(timeline.entries == ["raise(1,2)", "dismiss"])
    }
}
