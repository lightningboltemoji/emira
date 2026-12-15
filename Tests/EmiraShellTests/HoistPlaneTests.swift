import CoreGraphics
import Foundation
import Testing
import EmiraCore
@testable import EmiraShell

@Suite @MainActor struct HoistPlaneTests {

    final class RecordingSurface: HoistSurface {
        let window: WindowId
        private(set) var frame: Rect
        private(set) var isRevealed = false
        private(set) var log: [String] = []
        private var hasImage = false
        private var wantsReveal = false

        var handle: Int { Int(window.raw) }

        init(window: WindowId, frame: Rect) {
            self.window = window
            self.frame = frame
        }

        func place(at frame: Rect) { self.frame = frame; log.append("place") }
        func order(above handle: Int) { log.append("order>\(handle)") }
        func release() { log.append("release") }

        func setImage(_ image: CGImage) {
            log.append(hasImage ? "refresh" : "image")
            hasImage = true
            if wantsReveal { reveal() }
        }

        func reveal() {
            wantsReveal = true
            guard hasImage, !isRevealed else { return }
            isRevealed = true
            log.append("reveal")
        }

        func conceal(over duration: TimeInterval, completion: @escaping @MainActor () -> Void) {
            wantsReveal = false
            guard isRevealed else { return completion() }
            isRevealed = false
            log.append("conceal")
            completion()
        }

        func retire() {
            isRevealed = false
            wantsReveal = false
            log.append("retire")
        }
    }

    final class FakeProbe: StackProbe {
        var covered = false
        private(set) var asks = 0
        var over: [WindowId: [WindowId]] = [:]
        var holding = false
        private(set) var readings = 0
        private var held: [@MainActor () -> Void] = []

        func isCovered(_ window: WindowId, within frame: Rect, orBy others: Set<WindowId>,
                       then: @escaping @MainActor (Bool) -> Void) {
            asks += 1
            then(covered)
        }

        func windowsOver(_ windows: Set<WindowId>,
                         then: @escaping @MainActor ([WindowId: [WindowId]]?) -> Void) {
            readings += 1
            guard holding else { return then(over.filter { windows.contains($0.key) }) }
            held.append { [self] in then(over.filter { windows.contains($0.key) }) }
        }

        func release() {
            let due = held
            held = []
            for answer in due { answer() }
        }
    }

    final class HeldFilmer: SurfaceFilmer {
        private(set) var films: [WindowId] = []
        private var pending: [@MainActor (CapturedSurface?) -> Void] = []

        func film(_ window: WindowId, on monitor: MonitorId,
                  then: @escaping @MainActor (CapturedSurface?) -> Void) {
            films.append(window)
            pending.append(then)
        }

        func deliver() {
            let due = pending
            pending = []
            for then in due { then(CapturedSurface(image: Self.pixel, frame: .zero)) }
        }

        static let pixel: CGImage = {
            let context = CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8,
                                    bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(),
                                    bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue)!
            return context.makeImage()!
        }()
    }

    final class ManualScheduler: DelayScheduler {
        private var work: [@MainActor () -> Void] = []

        func schedule(after seconds: TimeInterval, _ work: @escaping @MainActor () -> Void) {
            self.work.append(work)
        }

        func fire() {
            let due = work
            work = []
            for item in due { item() }
        }
    }

    static let monitor = MonitorId(1)
    static let frame = Rect(x: 100, y: 100, width: 300, height: 200)

    static func harness(refresh: TimeInterval = HoistPanels.refreshInterval)
        -> (HoistPanels, HeldFilmer, FakeProbe, ManualScheduler, () -> [WindowId: RecordingSurface]) {
        let filmer = HeldFilmer()
        let probe = FakeProbe()
        let scheduler = ManualScheduler()
        final class Box { var made: [WindowId: RecordingSurface] = [:] }
        let box = Box()
        // The fence reads a real clock, so the grace is short.
        let panels = HoistPanels(filmer: filmer, probe: probe, scheduler: scheduler,
                                 grace: 0.01, refresh: refresh) { window, frame, _, _, _ in
            let surface = RecordingSurface(window: window, frame: frame)
            box.made[window] = surface
            return surface
        }
        panels.setDisplays(geometry: ScreenGeometry(flipHeight: 1000), scales: [monitor: 2])
        return (panels, filmer, probe, scheduler, { box.made })
    }

    static func binding(_ raw: UInt64, _ state: HoistState = .covered,
                        _ frame: Rect = HoistPlaneTests.frame) -> HoistBinding {
        HoistBinding(window: WindowId(raw), monitor: monitor, frame: frame, state: state)
    }

    // Standby

    @Test func aStandbyFloatIsFilmedAndStaysInvisible() {
        let (panels, filmer, _, _, made) = Self.harness()
        panels.setHoists([Self.binding(1, .standby)], feedback: .nowhere)
        filmer.deliver()

        #expect(filmer.films == [WindowId(1)])
        #expect(made()[WindowId(1)]?.isRevealed == false)
        #expect(made()[WindowId(1)]?.log == ["place", "order>0", "image"])
    }

    @Test func buryingAStandbyFloatRevealsItWithoutFilmingFirst() {
        let (panels, filmer, _, _, made) = Self.harness()
        panels.setHoists([Self.binding(1, .standby)], feedback: .nowhere)
        filmer.deliver()
        panels.setHoists([Self.binding(1, .covered)], feedback: .nowhere)

        let surface = made()[WindowId(1)]!
        #expect(surface.isRevealed)
        #expect(surface.log.firstIndex(of: "reveal")! < (surface.log.firstIndex(of: "refresh") ?? .max))
    }

    @Test func aRevealBeforeThePixelsExistIsOwedAndThenPaid() {
        let (panels, filmer, _, _, made) = Self.harness()
        panels.setHoists([Self.binding(1, .standby)], feedback: .nowhere)
        panels.setHoists([Self.binding(1, .covered)], feedback: .nowhere)
        #expect(made()[WindowId(1)]?.isRevealed == false)

        filmer.deliver()
        #expect(made()[WindowId(1)]?.isRevealed == true)
    }

    // The release fence

    /// The core lets a float go on an AX focus report, which says the app moved its focus, not that
    /// the raise has reached the glass.
    @Test func aReleasedPictureStaysUpWhileTheWindowServerSaysItIsStillCovered() {
        let (panels, filmer, probe, scheduler, made) = Self.harness()
        panels.setHoists([Self.binding(1, .covered)], feedback: .nowhere)
        filmer.deliver()
        let surface = made()[WindowId(1)]!

        probe.covered = true
        panels.setHoists([Self.binding(1, .standby)], feedback: .nowhere)
        #expect(surface.log.contains("release"))          // clicks let go at once…
        #expect(surface.isRevealed)                       // …picture held

        scheduler.fire()
        #expect(probe.asks == 2)
        #expect(surface.isRevealed)

        probe.covered = false
        scheduler.fire()
        #expect(!surface.isRevealed)
        #expect(surface.log.contains("conceal"))
    }

    @Test func anUncoveredFloatConcealsWithoutWaiting() {
        let (panels, filmer, probe, _, made) = Self.harness()
        panels.setHoists([Self.binding(1, .covered)], feedback: .nowhere)
        filmer.deliver()
        probe.covered = false
        panels.setHoists([Self.binding(1, .standby)], feedback: .nowhere)

        #expect(made()[WindowId(1)]!.log == ["place", "order>0", "image", "reveal",
                                             "place", "order>0", "release", "conceal"])
        #expect(probe.asks == 1)
    }

    /// An activation the system refused leaves the float really behind, and a picture the core has
    /// dropped would be a second opinion about what is on the screen.
    @Test func aFenceThatNeverClearsGivesUp() {
        let (panels, filmer, probe, scheduler, made) = Self.harness()
        panels.setHoists([Self.binding(1, .covered)], feedback: .nowhere)
        filmer.deliver()
        probe.covered = true
        panels.setHoists([Self.binding(1, .standby)], feedback: .nowhere)

        let surface = made()[WindowId(1)]!
        let start = Date()
        while Date().timeIntervalSince(start) < 0.2, !surface.log.contains("conceal") {
            scheduler.fire()
        }
        #expect(surface.log.contains("conceal"))
    }

    @Test func aFloatBuriedAgainMidReleaseKeepsItsPictureUp() {
        let (panels, filmer, probe, scheduler, made) = Self.harness()
        panels.setHoists([Self.binding(1, .covered)], feedback: .nowhere)
        filmer.deliver()
        probe.covered = true
        panels.setHoists([Self.binding(1, .standby)], feedback: .nowhere)
        panels.setHoists([Self.binding(1, .covered)], feedback: .nowhere)

        let surface = made()[WindowId(1)]!
        #expect(surface.isRevealed)
        #expect(made().count == 1)
        #expect(filmer.films == [WindowId(1)])

        // The fence it left behind mustn't take it down.
        probe.covered = false
        scheduler.fire()
        #expect(surface.isRevealed)
        #expect(!surface.log.contains("conceal"))
    }

    // Teardown

    @Test func aFloatTheCoreStopsNamingIsRetired() {
        let (panels, filmer, probe, _, made) = Self.harness()
        panels.setHoists([Self.binding(1, .covered)], feedback: .nowhere)
        filmer.deliver()
        probe.covered = false
        panels.setHoists([], feedback: .nowhere)

        #expect(made()[WindowId(1)]!.log.last == "retire")
    }

    /// Quitting is the one exit that waits for nothing: there is no desktop left to hand back to.
    @Test func retireAllTakesDownAPictureMidFenceToo() {
        let (panels, filmer, probe, _, made) = Self.harness()
        panels.setHoists([Self.binding(1, .covered)], feedback: .nowhere)
        filmer.deliver()
        probe.covered = true
        panels.setHoists([], feedback: .nowhere)      // fence pending

        panels.retireAll()
        #expect(made()[WindowId(1)]!.log.last == "retire")
    }

    // The diff

    /// Bottom to top. Handle `0` is the front of the level.
    @Test func theSetIsStackedInTheOrderItArrives() {
        let (panels, _, _, _, made) = Self.harness()
        panels.setHoists([Self.binding(1), Self.binding(2)], feedback: .nowhere)

        #expect(made()[WindowId(1)]!.log.contains("order>0"))
        #expect(made()[WindowId(2)]!.log.contains("order>1"))
    }

    @Test func aFloatThatMovedIsNotRefilmed() {
        let (panels, filmer, _, _, made) = Self.harness()
        panels.setHoists([Self.binding(1)], feedback: .nowhere)
        let moved = Rect(x: 500, y: 400, width: 300, height: 200)
        panels.setHoists([Self.binding(1, .covered, moved)], feedback: .nowhere)

        #expect(filmer.films == [WindowId(1)])
        #expect(made()[WindowId(1)]!.frame == moved)
    }

    @Test func aFloatThatResizedIsRefilmed() {
        let (panels, filmer, _, _, _) = Self.harness()
        panels.setHoists([Self.binding(1)], feedback: .nowhere)
        panels.setHoists([Self.binding(1, .covered, Rect(x: 100, y: 100, width: 400, height: 260))],
                         feedback: .nowhere)

        #expect(filmer.films == [WindowId(1), WindowId(1)])
    }

    // A picture kept honest

    /// A still filmed the moment a window appeared can be one its app hadn't drawn yet.
    @Test func aBurialIsFilmedAgainOnceTheCapturePlaneIsIdle() {
        let (panels, filmer, _, scheduler, made) = Self.harness()
        panels.setHoists([Self.binding(1, .standby)], feedback: .nowhere)
        filmer.deliver()
        scheduler.fire()                                  // the opening's second look
        filmer.deliver()
        #expect(filmer.films == [WindowId(1), WindowId(1)])

        let idle = Shared(false)
        panels.isIdle = { idle.value }
        panels.setHoists([Self.binding(1, .covered)], feedback: .nowhere)
        #expect(made()[WindowId(1)]!.isRevealed)
        scheduler.fire()                                  // the settle passes; a cover is still filming
        #expect(filmer.films.count == 2)
        idle.value = true
        scheduler.fire()
        filmer.deliver()
        #expect(filmer.films.count == 3)
        #expect(made()[WindowId(1)]!.log.last == "refresh")
    }

    /// Paced, since covers come down in bursts.
    @Test func aShowingPictureIsRefreshedWhenTheDesktopSettles() {
        let (panels, filmer, _, scheduler, _) = Self.harness(refresh: 0)
        panels.setHoists([Self.binding(1, .covered), Self.binding(2, .standby)], feedback: .nowhere)
        filmer.deliver()
        scheduler.fire()                                  // the openings' second looks
        filmer.deliver()
        let before = filmer.films
        panels.desktopSettled()
        scheduler.fire()
        #expect(filmer.films == before + [WindowId(1)])   // the one showing, not the one standing by

        let (paced, pacedFilmer, _, pacedScheduler, _) = Self.harness()
        paced.setHoists([Self.binding(1, .covered)], feedback: .nowhere)
        pacedFilmer.deliver()
        let filmed = pacedFilmer.films.count
        paced.desktopSettled()
        pacedScheduler.fire()
        #expect(pacedFilmer.films.count == filmed + 1)    // the opening's look, and no refresh on top
    }

    @Test func aPictureOfAWindowItsIdNoLongerNamesIsFilmedAgain() {
        let (panels, filmer, _, scheduler, _) = Self.harness()
        panels.setHoists([Self.binding(1, .covered)], feedback: .nowhere)
        filmer.deliver()
        scheduler.fire()
        filmer.deliver()
        let before = filmer.films.count

        panels.forgetPicture(of: WindowId(1))
        scheduler.fire()
        #expect(filmer.films.count == before + 1)
    }

    // The audit

    static func recording() -> (EventSink, () -> [Event]) {
        final class Box { var events: [Event] = [] }
        let box = Box()
        return (EventSink { box.events.append($0) }, { box.events })
    }

    @Test func aCoveredFloatWithNothingOverItIsReported() {
        let (panels, _, probe, scheduler, _) = Self.harness()
        let (sink, events) = Self.recording()
        probe.over = [WindowId(1): []]
        panels.setHoists([Self.binding(1, .covered)], feedback: sink)
        scheduler.fire()
        #expect(events() == [.stackRead(WindowId(1), over: [])])
    }

    /// A focus report that went missing.
    @Test func aStandbyFloatWithSomethingOverItIsReportedOnce() {
        let (panels, _, probe, scheduler, _) = Self.harness()
        let (sink, events) = Self.recording()
        probe.over = [WindowId(1): [WindowId(7)]]
        panels.setHoists([Self.binding(1, .standby)], feedback: sink)
        scheduler.fire()
        scheduler.fire()                                  // the next round reads the same desktop
        #expect(events() == [.stackRead(WindowId(1), over: [WindowId(7)])])
    }

    @Test func anAgreeingReadingIsNotReported() {
        let (panels, _, probe, scheduler, _) = Self.harness()
        let (sink, events) = Self.recording()
        probe.over = [WindowId(1): [WindowId(7)], WindowId(2): []]
        panels.setHoists([Self.binding(1, .covered), Self.binding(2, .standby)], feedback: sink)
        scheduler.fire()
        #expect(probe.readings > 0)
        #expect(events().isEmpty)
    }

    /// The reading is behind the core while a focus of ours is still on its way, and while a new set
    /// arrived during the read — either would correct the record backwards.
    @Test func aReadingTheCoreHasMovedPastIsDropped() {
        let (panels, _, probe, scheduler, _) = Self.harness()
        let (sink, events) = Self.recording()
        probe.over = [WindowId(1): []]

        let settling = Shared(true)
        panels.isFocusSettling = { settling.value }
        panels.setHoists([Self.binding(1, .covered)], feedback: sink)
        scheduler.fire()
        #expect(probe.readings == 0)

        settling.value = false
        probe.holding = true
        scheduler.fire()
        #expect(probe.readings == 1)
        panels.setHoists([Self.binding(1, .covered, Rect(x: 120, y: 100, width: 300, height: 200))],
                         feedback: sink)
        probe.release()
        #expect(events().isEmpty)
    }

    /// A reading waits on our own frames.
    @Test func noReadingWhileATransitionPaints() {
        let (panels, _, probe, scheduler, _) = Self.harness()
        panels.isPainting = { true }
        panels.setHoists([Self.binding(1, .covered)], feedback: .nowhere)
        scheduler.fire()
        scheduler.fire()
        #expect(probe.readings == 0)
    }
}
