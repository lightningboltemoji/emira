import CoreGraphics
import Foundation
import Testing
import EmiraCore
@testable import EmiraShell

@Suite @MainActor struct ScrimPlaneTests {

    final class RecordingSurface: ScrimSurface {
        private(set) var veils: [ScrimVeil] = []
        private(set) var desktop: CGImage?
        private(set) var isRetired = false

        private(set) var changes: [ScrimChange] = []
        func setVeils(_ veils: [ScrimVeil], change: ScrimChange) {
            self.veils = veils
            changes.append(change)
        }
        func setDesktop(_ image: CGImage?) { desktop = image }
        func retire() { isRetired = true }
        var isOnActiveSpace = true
    }

    @MainActor final class ManualScheduler: DelayScheduler {
        private var work: [@MainActor () -> Void] = []
        private(set) var scheduled = 0

        func schedule(after seconds: TimeInterval, _ work: @escaping @MainActor () -> Void) {
            scheduled += 1
            self.work.append(work)
        }

        @discardableResult
        func fire() -> Bool {
            let due = work
            work = []
            for item in due { item() }
            return !due.isEmpty
        }
    }

    final class InstantFilmer: DesktopFilmer {
        var answers = true
        private(set) var films: [(monitor: MonitorId, radius: Double?, strip: Rect?)] = []
        func film(desktopOf monitor: MonitorId, blurredBy radius: Double?, keeping strip: Rect?,
                  then: @escaping @MainActor (DesktopFilm) -> Void) {
            films.append((monitor, radius, strip))
            then(DesktopFilm(veiled: answers && radius != nil ? Self.pixel : nil,
                             strip: answers && strip != nil ? Self.pixel : nil))
        }
        static let pixel: CGImage = {
            let ctx = CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                space: CGColorSpaceCreateDeviceRGB(),
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            return ctx.makeImage()!
        }()
    }

    static let display = Rect(x: 0, y: 0, width: 1000, height: 800)
    static let monitor = MonitorId(1)

    static func atRest(_ radius: Double) -> CornerReading { CornerReading(radius: radius, isAtRest: true) }

    static func pane(_ number: CGWindowID, _ frame: Rect) -> StackedWindow {
        StackedWindow(number: number, frame: frame)
    }

    static func plane(stack: [StackedWindow], filmer: InstantFilmer = InstantFilmer(),
                      scheduler: ManualScheduler = ManualScheduler())
        -> (Scrims, RecordingSurface) {
        let surface = RecordingSurface()
        let scrims = Scrims(filmer: filmer,
                            identify: { WindowId(UInt64($0)) },
                            stack: { stack },
                            scheduler: scheduler,
                            build: { _, _, _ in surface })
        scrims.setDisplays([(monitor, display, 2)], geometry: ScreenGeometry(flipHeight: 800))
        return (scrims, surface)
    }

    @MainActor final class Stack {
        var panes: [StackedWindow]
        private(set) var reads = 0
        init(_ panes: [StackedWindow]) { self.panes = panes }
        func read() -> [StackedWindow] {
            reads += 1
            return panes
        }
    }

    static func plane(stack: Stack, filmer: InstantFilmer = InstantFilmer(),
                      scheduler: ManualScheduler = ManualScheduler())
        -> (Scrims, RecordingSurface) {
        let surface = RecordingSurface()
        let scrims = Scrims(filmer: filmer,
                            identify: { WindowId(UInt64($0)) },
                            stack: { stack.read() },
                            scheduler: scheduler,
                            build: { _, _, _ in surface })
        scrims.setDisplays([(monitor, display, 2)], geometry: ScreenGeometry(flipHeight: 800))
        return (scrims, surface)
    }

    static func binding(_ raw: UInt64, veil: Double = 0.3) -> ScrimBinding {
        ScrimBinding(window: WindowId(raw), veil: veil)
    }

    static func show(_ scrims: Scrims, _ bindings: [ScrimBinding], _ change: ScrimChange = .dissolve,
                     moving: Set<WindowId> = []) {
        scrims.setScrims(bindings, on: monitor, change: change, moving: moving)
    }

    static func shape(_ surface: RecordingSurface, _ raw: UInt64) -> CGPath? {
        surface.veils.first { $0.window == WindowId(raw) }?.shape
    }

    /// The point is in core (top-left) coordinates, as the fixtures are; the shapes are flipped.
    static func shows(_ surface: RecordingSurface, _ raw: UInt64, _ x: Double, _ y: Double) -> Bool {
        guard let shape = shape(surface, raw) else { return false }
        return shape.contains(CGPoint(x: x, y: display.maxY - y))
    }

    @Test func aWindowWithNothingBehindItIsDrawnAtItsVeil() {
        let frame = Rect(x: 0, y: 0, width: 400, height: 400)
        let (scrims, surface) = Self.plane(stack: [Self.pane(1, frame)])
        Self.show(scrims, [Self.binding(1)])
        #expect(surface.veils.map(\.window) == [WindowId(1)])
        #expect(surface.veils.map(\.veil) == [0.3])
        #expect(Self.shows(surface, 1, 200, 200))
        #expect(!Self.shows(surface, 1, 500, 200), "and nowhere the window is not")
        #expect(scrims.veil(of: WindowId(1)) == 0.3)
    }

    /// The convention every binding array carries. Nothing overlaps once the subtractions are made, so
    /// the order changes nothing drawn.
    @Test func theShapesComeBackBottomToTop() {
        let front = Rect(x: 0, y: 0, width: 100, height: 100)
        let back = Rect(x: 500, y: 0, width: 100, height: 100)
        let (scrims, surface) = Self.plane(stack: [Self.pane(1, front), Self.pane(2, back)])
        Self.show(scrims, [Self.binding(1), Self.binding(2)])
        #expect(surface.veils.map(\.window) == [WindowId(2), WindowId(1)])
    }

    /// Outside the corner is the window's own shadow, which a square shape would lighten by the veil.
    @Test func aWindowIsRoundedByItsMeasuredRadiusAndAnUnfilmedOneByTheFallback() {
        let measured = Rect(x: 0, y: 0, width: 400, height: 400)
        let unfilmed = Rect(x: 500, y: 0, width: 400, height: 400)
        let surface = RecordingSurface()
        let scrims = Scrims(filmer: InstantFilmer(),
                            identify: { WindowId(UInt64($0)) },
                            corner: { id, _ in id == WindowId(1) ? Self.atRest(17) : nil },
                            stack: { [Self.pane(1, measured), Self.pane(2, unfilmed)] },
                            build: { _, _, _ in surface })
        scrims.setDisplays([(Self.monitor, Self.display, 2)], geometry: ScreenGeometry(flipHeight: 800))
        Self.show(scrims, [Self.binding(1), Self.binding(2)])

        // 4 pt in from the corner: outside a 17 pt rounding, inside the 12 pt fallback.
        #expect(!Self.shows(surface, 1, 4, 4))
        #expect(Self.shows(surface, 2, 504, 4))
        #expect(Self.shows(surface, 1, 40, 40) && Self.shows(surface, 2, 540, 40))
    }

    @Test func anOpaqueWindowBehindDeclinesTheOneInFrontWhereItReaches() {
        let front = Rect(x: 0, y: 0, width: 400, height: 400)
        let behind = Rect(x: 200, y: 200, width: 400, height: 400)
        let (scrims, surface) = Self.plane(stack: [Self.pane(1, front), Self.pane(2, behind)])
        Self.show(scrims, [Self.binding(1)])           // 2 is opaque — the window being worked in

        #expect(Self.shows(surface, 1, 100, 100), "where the one in front stands on the desktop")
        #expect(!Self.shows(surface, 1, 300, 300), "and not where the opaque one lies under it")
        // Still drawn, in part, which is what the cover is told.
        #expect(scrims.veil(of: WindowId(1)) == 0.3)
    }

    /// A closed window stays on the glass for its app's teardown and nothing announces it leaving, so
    /// cut out like any other opaque pane it would leave a hole that outlives it.
    @Test func aPaneManagementHasLetGoOfIsOutOfTheWalkEntirely() {
        let front = Rect(x: 0, y: 0, width: 400, height: 400)
        let closing = Rect(x: 200, y: 200, width: 400, height: 400)
        let surface = RecordingSurface()
        let scrims = Scrims(filmer: InstantFilmer(),
                            // The registry drops a closed window's number at once, so the mask meets it
                            // as a window emira never managed.
                            identify: { $0 == 2 ? nil : WindowId(UInt64($0)) },
                            departed: { [2] },
                            stack: { [Self.pane(1, front), Self.pane(2, closing)] },
                            build: { _, _, _ in surface })
        scrims.setDisplays([(Self.monitor, Self.display, 2)], geometry: ScreenGeometry(flipHeight: 800))
        Self.show(scrims, [Self.binding(1)])

        #expect(Self.shows(surface, 1, 300, 300), "the veil crosses where the closing window stands")
        #expect(Self.shows(surface, 1, 100, 100))
    }

    /// No set comes when a window emira never managed leaves the glass; `WorldWatcher`'s sweep recuts.
    @Test func aRecutFollowsTheReadingAndAnUnchangedOnePaintsNothing() {
        let front = Rect(x: 0, y: 0, width: 400, height: 400)
        let foreign = Rect(x: 200, y: 200, width: 400, height: 400)
        let stack = Stack([Self.pane(1, front), Self.pane(9, foreign)])
        let (scrims, surface) = Self.plane(stack: stack)
        Self.show(scrims, [Self.binding(1)])
        #expect(!Self.shows(surface, 1, 300, 300), "declined while the foreign window is on the glass")
        let painted = surface.changes.count

        scrims.recut()
        #expect(surface.changes.count == painted, "the same reading paints nothing")

        stack.panes = [Self.pane(1, front)]
        scrims.recut()

        #expect(Self.shows(surface, 1, 300, 300), "and the veil closes over where it stood")
        #expect(surface.changes.last == .cut)
    }

    /// The strip is never clipped to fit beside a pin, so a column scrolled far enough runs under it.
    @Test func aColumnUnderAPinLeavesThePinsVeilWhole() {
        let pin = Rect(x: 0, y: 0, width: 500, height: 800)
        let under = Rect(x: 200, y: 0, width: 400, height: 800)
        let focused = Rect(x: 600, y: 0, width: 400, height: 800)
        let (scrims, surface) = Self.plane(stack: [Self.pane(1, pin),
                                                   Self.pane(3, focused),
                                                   Self.pane(2, under)])
        Self.show(scrims, [Self.binding(1), Self.binding(2)])

        #expect(Self.shows(surface, 1, 100, 400), "the pin where it stands on the desktop")
        #expect(Self.shows(surface, 1, 350, 400), "and over the column hidden under it")
        #expect(Self.shows(surface, 2, 550, 400), "the column where it shows")
        #expect(!Self.shows(surface, 2, 350, 400), "and not where the pin covers it")
    }

    // A window the core has written and the server has not yet moved. A pin's band is the one place no
    // cover hides that.

    /// The column focus has just left goes opaque in the set that teleports it, while the server still
    /// has it under the pin — so declining for it would cut the pin's veil to a sliver for a frame.
    @Test func aPaneTheServerHasNotCaughtUpWithDeclinesNothing() {
        let pin = Rect(x: 0, y: 0, width: 500, height: 800)
        let under = Rect(x: 200, y: 0, width: 400, height: 800)
        let (scrims, surface) = Self.plane(stack: [Self.pane(1, pin), Self.pane(2, under)])
        Self.show(scrims, [Self.binding(1)], .dissolve, moving: [WindowId(2)])

        #expect(Self.shows(surface, 1, 100, 400))
        #expect(Self.shows(surface, 1, 350, 400), "the pin keeps its veil over a window already on its way")
    }

    /// The reading moving is the one evidence available that the server has caught up.
    @Test func theDeclineComesBackOnceTheServerHasShownTheMove() {
        let pin = Rect(x: 0, y: 0, width: 500, height: 800)
        let stack = Stack([Self.pane(1, pin), Self.pane(2, Rect(x: 200, y: 0, width: 400, height: 800))])
        let scheduler = ManualScheduler()
        let (scrims, surface) = Self.plane(stack: stack, scheduler: scheduler)
        Self.show(scrims, [Self.binding(1)], .dissolve, moving: [WindowId(2)])
        #expect(Self.shows(surface, 1, 350, 400))

        // Somewhere that still overlaps, so the decline has work to do.
        stack.panes = [Self.pane(1, pin), Self.pane(2, Rect(x: 250, y: 0, width: 400, height: 800))]
        scheduler.fire()
        #expect(!Self.shows(surface, 1, 350, 400), "where the server has actually placed it, it declines")
        #expect(Self.shows(surface, 1, 100, 400), "and no further")
    }

    /// An app that refused the frame.
    @Test func aMoveTheServerNeverShowsIsGivenUpOnWhenTheWatchEnds() {
        let pin = Rect(x: 0, y: 0, width: 500, height: 800)
        let under = Rect(x: 200, y: 0, width: 400, height: 800)
        let scheduler = ManualScheduler()
        let (scrims, surface) = Self.plane(stack: [Self.pane(1, pin), Self.pane(2, under)],
                                           scheduler: scheduler)
        Self.show(scrims, [Self.binding(1)], .dissolve, moving: [WindowId(2)])
        #expect(Self.shows(surface, 1, 350, 400), "suspended while the move is outstanding")

        for _ in 0..<Scrims.settleQuiet { scheduler.fire() }
        #expect(!Self.shows(surface, 1, 350, 400), "and standing there for good, it declines again")
    }

    /// A column hanging off the screen runs through the corner every parked window is stacked in, where
    /// the overlap on the glass is a pixel wide.
    @Test func anOverlapBeyondTheScreenEdgeDoesNotDisqualifyTheWindowOnIt() {
        let scrimmed = Rect(x: 400, y: 0, width: 800, height: 700)
        let parked = Rect(x: 999, y: 650, width: 800, height: 700)
        let (scrims, surface) = Self.plane(stack: [Self.pane(1, scrimmed), Self.pane(2, parked)])
        Self.show(scrims, [Self.binding(1)])

        #expect(scrims.veil(of: WindowId(1)) == 0.3)
        #expect(Self.shows(surface, 1, 600, 300), "the window keeps the screen it is on")
        #expect(!Self.shows(surface, 1, 999.5, 680), "and loses only the sliver the nub reaches")
    }

    @Test func aWindowInFrontTakesItsOverlapOutToo() {
        let front = Rect(x: 0, y: 0, width: 200, height: 200)
        let scrimmed = Rect(x: 100, y: 100, width: 400, height: 400)
        let (scrims, surface) = Self.plane(stack: [Self.pane(9, front), Self.pane(1, scrimmed)])
        Self.show(scrims, [Self.binding(1)])

        #expect(scrims.veil(of: WindowId(1)) == 0.3)
        #expect(surface.veils.map(\.window) == [WindowId(1)], "the opaque one draws nothing of its own")
        #expect(Self.shows(surface, 1, 300, 300))
        #expect(!Self.shows(surface, 1, 150, 150))
    }

    @Test func anUnmanagedWindowIsAnOccluderAndDeclinesTheOneOverItWhereItReaches() {
        let scrimmed = Rect(x: 0, y: 0, width: 400, height: 400)
        let stranger = Rect(x: 100, y: 100, width: 100, height: 100)
        let surface = RecordingSurface()
        let scrims = Scrims(filmer: InstantFilmer(),
                            identify: { $0 == 1 ? WindowId(1) : nil },
                            stack: { [Self.pane(1, scrimmed), Self.pane(77, stranger)] },
                            build: { _, _, _ in surface })
        scrims.setDisplays([(Self.monitor, Self.display, 2)], geometry: ScreenGeometry(flipHeight: 800))
        Self.show(scrims, [Self.binding(1)])

        #expect(scrims.veil(of: WindowId(1)) == 0.3)
        #expect(Self.shows(surface, 1, 50, 50))
        #expect(!Self.shows(surface, 1, 150, 150))
        // Outside the stranger's own rounded corner the window beneath keeps its veil.
        #expect(Self.shows(surface, 1, 101, 101))
    }

    @Test func anUnmanagedWindowInFrontIsCutOutAtTheRadiusMeasuredForItsNumber() {
        let veiled = Rect(x: 0, y: 0, width: 800, height: 600)
        let dialog = Rect(x: 100, y: 100, width: 300, height: 200)
        let surface = RecordingSurface()
        let scrims = Scrims(filmer: InstantFilmer(),
                            identify: { $0 == 1 ? WindowId(1) : nil },
                            corner: { id, number in id == nil && number == 77 ? Self.atRest(17) : nil },
                            stack: { [Self.pane(77, dialog), Self.pane(1, veiled)] },
                            build: { _, _, _ in surface })
        scrims.setDisplays([(Self.monitor, Self.display, 2)], geometry: ScreenGeometry(flipHeight: 800))
        Self.show(scrims, [Self.binding(1)])

        #expect(!Self.shows(surface, 1, 140, 140), "the dialog is cut out of the veil")
        // 4 pt in from its corner: outside a 17 pt rounding, so still veiled — inside the 12 pt fallback's.
        #expect(Self.shows(surface, 1, 104, 104))
    }

    /// Every number on screen is named too, departed or not, so answers for windows gone can be dropped.
    @Test func aCutNamesTheWindowsItOutlinedAtAGuess() {
        let veiled = Rect(x: 0, y: 0, width: 800, height: 600)
        let dialog = Rect(x: 100, y: 100, width: 300, height: 200)
        let beside = Rect(x: 820, y: 0, width: 160, height: 200)
        let alone = Rect(x: 820, y: 300, width: 160, height: 200)
        let elsewhere = Rect(x: 2000, y: 0, width: 300, height: 200)
        var asked: [(guessed: [CGWindowID], onScreen: Set<CGWindowID>)] = []
        let surface = RecordingSurface()
        let scrims = Scrims(filmer: InstantFilmer(),
                            identify: { $0 <= 2 ? WindowId(UInt64($0)) : nil },
                            departed: { [66] },
                            corner: { id, _ in id == WindowId(1) ? Self.atRest(17) : nil },
                            stack: { [Self.pane(77, dialog), Self.pane(1, veiled), Self.pane(2, beside),
                                      Self.pane(99, alone), Self.pane(66, dialog),
                                      Self.pane(88, elsewhere)] },
                            build: { _, _, _ in surface })
        scrims.surveyCorners = { asked.append(($0, $1)) }
        scrims.setDisplays([(Self.monitor, Self.display, 2)], geometry: ScreenGeometry(flipHeight: 800))
        Self.show(scrims, [Self.binding(1), Self.binding(2)])

        // Not the measured window, nor one no veil touches, nor one departed or on no part of this display.
        #expect(asked.last?.guessed == [77, 2])
        #expect(asked.last?.onScreen == [77, 1, 2, 99, 66, 88])
    }

    @Test func aWindowReadOnlyAnimatingIsCutAtItsReadingAndStillSurveyed() {
        let veiled = Rect(x: 0, y: 0, width: 800, height: 600)
        let dialog = Rect(x: 100, y: 100, width: 300, height: 200)
        var asked: [CGWindowID] = []
        let surface = RecordingSurface()
        let scrims = Scrims(filmer: InstantFilmer(),
                            identify: { $0 <= 2 ? WindowId(UInt64($0)) : nil },
                            corner: { id, _ in
                                id == WindowId(1) ? Self.atRest(17) : CornerReading(radius: 17, isAtRest: false)
                            },
                            stack: { [Self.pane(2, dialog), Self.pane(1, veiled)] },
                            build: { _, _, _ in surface })
        scrims.surveyCorners = { guessed, _ in asked = guessed }
        scrims.setDisplays([(Self.monitor, Self.display, 2)], geometry: ScreenGeometry(flipHeight: 800))
        Self.show(scrims, [Self.binding(1)])

        // 4 pt in from the dialog's corner: outside its 17 pt rounding, inside the 12 pt fallback's.
        #expect(Self.shows(surface, 1, 104, 104))
        #expect(asked == [2])
    }

    @Test func aMeasuredRadiusCutsTheMaskAgain() {
        let veiled = Rect(x: 0, y: 0, width: 800, height: 600)
        let dialog = Rect(x: 100, y: 100, width: 300, height: 200)
        let measured = Shared<Double?>(nil)
        let surface = RecordingSurface()
        let scrims = Scrims(filmer: InstantFilmer(),
                            identify: { $0 == 1 ? WindowId(1) : nil },
                            corner: { id, _ in id == nil ? measured.value.map(Self.atRest) : nil },
                            stack: { [Self.pane(77, dialog), Self.pane(1, veiled)] },
                            build: { _, _, _ in surface })
        scrims.setDisplays([(Self.monitor, Self.display, 2)], geometry: ScreenGeometry(flipHeight: 800))
        Self.show(scrims, [Self.binding(1)])
        #expect(!Self.shows(surface, 1, 104, 104), "unmeasured: the fallback's 12 pt cuts the corner out")

        measured.value = 17
        scrims.cornersMeasured()
        #expect(Self.shows(surface, 1, 104, 104))
        #expect(surface.changes.last == .cut)
    }

    @Test func anUnmanagedWindowWhollyOnAScrimIsVeiledWithIt() {
        let scrimmed = Rect(x: 0, y: 0, width: 400, height: 400)
        let focused = Rect(x: 420, y: 0, width: 400, height: 400)
        let sheet = Rect(x: 100, y: 100, width: 200, height: 100)
        let surface = RecordingSurface()
        let scrims = Scrims(filmer: InstantFilmer(),
                            identify: { $0 == 77 ? nil : WindowId(UInt64($0)) },
                            stack: { [Self.pane(2, focused), Self.pane(77, sheet), Self.pane(1, scrimmed)] },
                            build: { _, _, _ in surface })
        scrims.setDisplays([(Self.monitor, Self.display, 2)], geometry: ScreenGeometry(flipHeight: 800))
        Self.show(scrims, [Self.binding(1)])

        #expect(surface.veils.map(\.window) == [WindowId(1)])
        #expect(Self.shows(surface, 1, 200, 150), "the sheet is veiled with the window it stands on")
    }

    @Test func anUnmanagedWindowPartlyOnAScrimOrOnAnOpaqueWindowStillOccludes() {
        let scrimmed = Rect(x: 0, y: 0, width: 400, height: 400)
        let focused = Rect(x: 420, y: 0, width: 400, height: 400)
        let popup = Rect(x: 350, y: 100, width: 150, height: 100)
        let dialog = Rect(x: 520, y: 100, width: 100, height: 100)
        let surface = RecordingSurface()
        let scrims = Scrims(filmer: InstantFilmer(),
                            identify: { $0 >= 77 ? nil : WindowId(UInt64($0)) },
                            stack: { [Self.pane(78, dialog), Self.pane(2, focused),
                                      Self.pane(77, popup), Self.pane(1, scrimmed)] },
                            build: { _, _, _ in surface })
        scrims.setDisplays([(Self.monitor, Self.display, 2)], geometry: ScreenGeometry(flipHeight: 800))
        Self.show(scrims, [Self.binding(1)])

        #expect(!Self.shows(surface, 1, 380, 150), "the popup overhangs, so it occludes")
        #expect(Self.shows(surface, 1, 200, 150))
    }

    /// A window just opened has a sheet's shape until a scan names it. A veiled window's sheet stands
    /// behind the window focus went to, so one in front of everything is an arrival.
    @Test func aStrangerInFrontOfEverythingOccludesTheVeilItLandedOn() {
        let scrimmed = Rect(x: 0, y: 0, width: 400, height: 400)
        let focused = Rect(x: 420, y: 0, width: 400, height: 400)
        let arrival = Rect(x: 100, y: 100, width: 200, height: 100)
        let surface = RecordingSurface()
        let scrims = Scrims(filmer: InstantFilmer(),
                            identify: { $0 == 77 ? nil : WindowId(UInt64($0)) },
                            stack: { [Self.pane(77, arrival), Self.pane(2, focused),
                                      Self.pane(1, scrimmed)] },
                            build: { _, _, _ in surface })
        scrims.setDisplays([(Self.monitor, Self.display, 2)], geometry: ScreenGeometry(flipHeight: 800))
        Self.show(scrims, [Self.binding(1)])

        #expect(!Self.shows(surface, 1, 200, 150), "the arrival is cut out of the veil")
        #expect(Self.shows(surface, 1, 50, 50))
    }

    /// The core names a set again once its moves have landed (`Engine.settleScrims`).
    @Test func theSameSetNamedAgainRepaintsWhereTheWindowServerNowHasTheWindows() {
        let scrimmed = Rect(x: 0, y: 0, width: 400, height: 400)
        let stale = Rect(x: 100, y: 100, width: 200, height: 200)
        let settled = Rect(x: 600, y: 0, width: 200, height: 200)
        let resized = Rect(x: 0, y: 0, width: 380, height: 400)
        let stack = Stack([Self.pane(9, stale), Self.pane(1, scrimmed)])
        let (scrims, surface) = Self.plane(stack: stack)
        Self.show(scrims, [Self.binding(1)])
        #expect(!Self.shows(surface, 1, 200, 200), "the occluder is where the window server had it")
        #expect(Self.shows(surface, 1, 40, 40))

        stack.panes = [Self.pane(9, settled), Self.pane(1, resized)]
        Self.show(scrims, [Self.binding(1)])
        #expect(Self.shows(surface, 1, 200, 200), "and where it has since landed")
        #expect(!Self.shows(surface, 1, 390, 200), "the see-through one moved too — it shrank")
        #expect(scrims.veil(of: WindowId(1)) == 0.3)
    }

    // The settle — the window server catches up after the write that moved it, and says nothing.

    @Test func aMaskIsCutAgainWhenTheWindowServerCatchesUp() {
        let scrimmed = Rect(x: 0, y: 0, width: 400, height: 400)
        let before = Rect(x: 600, y: 0, width: 200, height: 200)
        let after = Rect(x: 200, y: 200, width: 200, height: 200)
        let stack = Stack([Self.pane(9, before), Self.pane(1, scrimmed)])
        let clock = ManualScheduler()
        let (scrims, surface) = Self.plane(stack: stack, scheduler: clock)
        Self.show(scrims, [Self.binding(1)])
        #expect(Self.shows(surface, 1, 300, 300), "nothing is over it yet")

        stack.panes[0] = Self.pane(9, after)
        clock.fire()
        #expect(!Self.shows(surface, 1, 300, 300), "the mask followed the window server")
        #expect(surface.changes.last == .cut, "the veils did not move, only what is under them")
    }

    @Test func theWatchEndsWhenTheReadingStopsChanging() {
        let stack = Stack([Self.pane(1, Rect(x: 0, y: 0, width: 400, height: 400))])
        let clock = ManualScheduler()
        let (scrims, _) = Self.plane(stack: stack, scheduler: clock)
        Self.show(scrims, [Self.binding(1)])

        for _ in 0..<Scrims.settleQuiet { #expect(clock.fire(), "still watching") }
        #expect(!clock.fire(), "nothing new, often enough, and the watch is over")

        Self.show(scrims, [], .cut)
        #expect(!clock.fire(), "a set that draws nothing has no desktop to wait for")
    }

    /// Every re-read would wait on the cover's commit. The cut still happens, because the cover's
    /// stand-ins draw the veils it decides.
    @Test func aCoveredSetIsCutOnceAndWatchedWhenTheCoverLifts() {
        let stack = Stack([Self.pane(1, Rect(x: 0, y: 0, width: 400, height: 400))])
        let clock = ManualScheduler()
        let (scrims, _) = Self.plane(stack: stack, scheduler: clock)
        scrims.setCovered(true, on: Self.monitor)

        Self.show(scrims, [Self.binding(1)])
        #expect(stack.reads == 1)
        #expect(scrims.veil(of: WindowId(1)) == 0.3)
        #expect(!clock.fire(), "nothing is re-read under the cover")

        scrims.setCovered(false, on: Self.monitor)
        #expect(clock.fire(), "the lift is what the watch was waiting for")
        #expect(stack.reads == 2)
    }

    @Test func aRisingCoverDisownsAWatchInFlight() {
        let stack = Stack([Self.pane(1, Rect(x: 0, y: 0, width: 400, height: 400))])
        let clock = ManualScheduler()
        let (scrims, _) = Self.plane(stack: stack, scheduler: clock)
        Self.show(scrims, [Self.binding(1)])
        let read = stack.reads

        scrims.setCovered(true, on: Self.monitor)
        clock.fire()
        #expect(stack.reads == read)
        #expect(!clock.fire(), "and nothing is scheduled after it")
    }

    @Test func aReadingThatChangesKeepsTheWatchAlive() {
        let scrimmed = Rect(x: 0, y: 0, width: 400, height: 400)
        let stack = Stack([Self.pane(9, Rect(x: 600, y: 0, width: 100, height: 100)),
                           Self.pane(1, scrimmed)])
        let clock = ManualScheduler()
        let (scrims, _) = Self.plane(stack: stack, scheduler: clock)
        Self.show(scrims, [Self.binding(1)])

        for step in 0..<(Scrims.settleQuiet * 2) {
            // Over the see-through window throughout, so every reading cuts a different mask.
            stack.panes[0] = Self.pane(9, Rect(x: 100 + Double(step) * 10, y: 100, width: 100, height: 100))
            #expect(clock.fire(), "a desktop that is still moving is still watched (step \(step))")
        }
    }

    // The slow write — a window that moves whenever its app gets round to it.

    static func besideAMover() -> (stack: Stack, under: Rect, moved: Rect) {
        let under = Rect(x: 0, y: 0, width: 400, height: 400)
        return (Stack([Self.pane(9, Rect(x: 600, y: 0, width: 100, height: 100)), Self.pane(1, under)]),
                under, Rect(x: 100, y: 100, width: 100, height: 100))
    }

    @Test func aWriteStillOutKeepsTheWatchReadingPastQuiet() {
        let (stack, _, moved) = Self.besideAMover()
        let clock = ManualScheduler()
        let (scrims, surface) = Self.plane(stack: stack, scheduler: clock)
        let writing = Shared(true)
        scrims.isWriting = { writing.value }
        Self.show(scrims, [Self.binding(1)])

        for _ in 0..<(Scrims.settleQuiet * 3) { #expect(clock.fire(), "still waiting on the write") }
        #expect(Self.shows(surface, 1, 150, 150))

        stack.panes[0] = Self.pane(9, moved)
        #expect(clock.fire())
        #expect(!Self.shows(surface, 1, 150, 150), "the mask followed the window when it finally went")
        #expect(surface.changes.last == .cut)

        writing.value = false
        while clock.fire() {}
        #expect(!clock.fire(), "and it ends with the write")
    }

    /// A stale frame is a claim about the server catching up, not the app, so quiet still ends it.
    @Test func aStaleFrameStillEndsAtQuietWhileAWriteIsOut() {
        let pin = Rect(x: 300, y: 0, width: 100, height: 800)
        let under = Rect(x: 200, y: 0, width: 400, height: 800)
        let clock = ManualScheduler()
        let (scrims, surface) = Self.plane(stack: [Self.pane(1, pin), Self.pane(2, under)], scheduler: clock)
        scrims.isWriting = { true }
        Self.show(scrims, [Self.binding(1)], .dissolve, moving: [WindowId(2)])
        #expect(Self.shows(surface, 1, 350, 400))

        for _ in 0..<Scrims.settleQuiet { clock.fire() }
        #expect(!Self.shows(surface, 1, 350, 400))
        #expect(clock.fire(), "the write is still being watched")
    }

    /// Past its settle a watch is waiting on an app, which may take a second, so it yields to the frame
    /// loop as an arrival watch does.
    @Test func aWatchPastItsSettleReadsNothingWhileFramesArePainted() {
        let (stack, _, _) = Self.besideAMover()
        let clock = ManualScheduler()
        let (scrims, _) = Self.plane(stack: stack, scheduler: clock)
        let painting = Shared(false)
        scrims.isPainting = { painting.value }
        scrims.isWriting = { true }
        Self.show(scrims, [Self.binding(1)])
        for _ in 0...Scrims.settleQuiet { clock.fire() }

        painting.value = true
        let before = stack.reads
        #expect(clock.fire(), "still watching")
        #expect(stack.reads == before, "nothing read mid-frame")

        painting.value = false
        #expect(clock.fire())
        #expect(stack.reads == before + 1)
    }

    /// For a window leaving a mask with no set on the way: an app placing itself, or a write given up on
    /// landing after all.
    @Test func anExpectedMovementIsWatchedOntoTheMask() {
        let (stack, _, moved) = Self.besideAMover()
        let clock = ManualScheduler()
        let (scrims, surface) = Self.veiling(stack, clock)
        #expect(Self.shows(surface, 1, 150, 150))

        scrims.expectMovement()
        stack.panes[0] = Self.pane(9, moved)
        #expect(clock.fire())
        #expect(!Self.shows(surface, 1, 150, 150))
        #expect(surface.changes.last == .cut)
        while clock.fire() {}
    }

    /// Reports outrun readings: a watch restarted for each would be pushed back by every report and
    /// never read at all.
    @Test func anExpectedMovementExtendsTheWatchRunning() {
        let (stack, _, _) = Self.besideAMover()
        let clock = ManualScheduler()
        let (scrims, _) = Self.plane(stack: stack, scheduler: clock)
        Self.show(scrims, [Self.binding(1)])
        for _ in 0..<(Scrims.settleQuiet - 1) { clock.fire() }

        let read = stack.reads
        scrims.expectMovement()
        for _ in 0..<Scrims.settleQuiet { #expect(clock.fire(), "its quiet started over") }
        #expect(stack.reads == read + Scrims.settleQuiet, "one reading a tick: one watch")
        #expect(!clock.fire())
    }

    @Test func anExpectedMovementReadsNothingWithNoMaskToKeep() {
        let (stack, _, _) = Self.besideAMover()
        let clock = ManualScheduler()
        let (bare, _) = Self.plane(stack: stack, scheduler: clock)
        bare.expectMovement()
        #expect(stack.reads == 0)
        #expect(!clock.fire())

        let (covered, _) = Self.veiling(stack, clock)
        covered.setCovered(true, on: Self.monitor)
        let read = stack.reads
        covered.expectMovement()
        #expect(!clock.fire())
        #expect(stack.reads == read)
    }

    // The arrival — an app announces a window, and the window server shows it in its own time.

    static func veiling(_ stack: Stack, _ clock: ManualScheduler) -> (Scrims, RecordingSurface) {
        let (scrims, surface) = Self.plane(stack: stack, scheduler: clock)
        Self.show(scrims, [Self.binding(1)])
        while clock.fire() {}
        return (scrims, surface)
    }

    @Test func anAnnouncedWindowIsCutOutOfTheVeilItLandsOn() {
        let scrimmed = Rect(x: 0, y: 0, width: 400, height: 400)
        let stack = Stack([Self.pane(2, Rect(x: 420, y: 0, width: 400, height: 400)), Self.pane(1, scrimmed)])
        let clock = ManualScheduler()
        let (scrims, surface) = Self.veiling(stack, clock)

        scrims.expectArrival()
        clock.fire()
        #expect(Self.shows(surface, 1, 200, 150), "not on the glass yet")

        stack.panes.insert(Self.pane(9, Rect(x: 100, y: 100, width: 200, height: 100)), at: 0)
        clock.fire()
        #expect(!Self.shows(surface, 1, 200, 150), "cut out the reading it arrives in")
        #expect(surface.changes.last == .cut)
    }

    @Test func theArrivalWatchEndsOnceTheStackingHasMovedAndStoodStill() {
        let stack = Stack([Self.pane(1, Rect(x: 0, y: 0, width: 400, height: 400))])
        let clock = ManualScheduler()
        let (scrims, _) = Self.veiling(stack, clock)

        scrims.expectArrival()
        for _ in 0..<(Scrims.arrivalQuiet * 2) { #expect(clock.fire(), "nothing has arrived: still waiting") }

        stack.panes.insert(Self.pane(9, Rect(x: 500, y: 0, width: 100, height: 100)), at: 0)
        #expect(clock.fire(), "the arrival")
        for _ in 0..<Scrims.arrivalQuiet { #expect(clock.fire(), "still settling") }
        #expect(!clock.fire(), "and it stood still")
    }

    /// A second announcement replaces the first watch rather than adding one.
    @Test func anAnnouncementNothingAnswersIsGivenUpOn() {
        let stack = Stack([Self.pane(1, Rect(x: 0, y: 0, width: 400, height: 400))])
        let clock = ManualScheduler()
        let (scrims, _) = Self.veiling(stack, clock)

        scrims.expectArrival()
        scrims.expectArrival()
        var readings = 1
        while clock.fire() { readings += 1 }
        #expect(readings == Scrims.arrivalLimit)
    }

    @Test func anArrivalWatchReadsNothingWhileFramesArePainted() {
        let stack = Stack([Self.pane(1, Rect(x: 0, y: 0, width: 400, height: 400))])
        let clock = ManualScheduler()
        let (scrims, _) = Self.veiling(stack, clock)
        let painting = Shared(true)
        scrims.isPainting = { painting.value }
        let before = stack.reads

        scrims.expectArrival()
        #expect(clock.fire(), "still watching")
        #expect(stack.reads == before, "nothing read mid-frame")

        painting.value = false
        #expect(clock.fire())
        #expect(stack.reads == before + 1)
    }

    @Test func anAnnouncementWithNothingVeiledReadsNothing() {
        let stack = Stack([Self.pane(1, Rect(x: 0, y: 0, width: 400, height: 400))])
        let clock = ManualScheduler()
        let (scrims, _) = Self.plane(stack: stack, scheduler: clock)

        scrims.expectArrival()
        #expect(stack.reads == 0)
        #expect(!clock.fire())
    }

    // The hand, and the other display.

    @Test func aSetThatDrawsNothingIsTakenOffWithoutReadingTheStacking() {
        let scrimmed = Rect(x: 0, y: 0, width: 600, height: 600)
        let stack = Stack([Self.pane(9, Rect(x: 100, y: 100, width: 200, height: 200)),
                           Self.pane(1, scrimmed)])
        let (scrims, surface) = Self.plane(stack: stack)
        Self.show(scrims, [Self.binding(1)])
        let read = stack.reads

        Self.show(scrims, [], .cut)
        #expect(stack.reads == read, "nothing to mask, nothing to mask it against")
        #expect(surface.veils.isEmpty)
        #expect(surface.changes.last == .cut)
        #expect(scrims.veil(of: WindowId(1)) == 0)
    }

    @Test func aVeilSetBackDownIsCutWhereTheHeldWindowCameToRest() {
        let scrimmed = Rect(x: 0, y: 0, width: 600, height: 600)
        let picked = Rect(x: 100, y: 100, width: 200, height: 200)
        let dropped = Rect(x: 300, y: 250, width: 150, height: 120)
        let stack = Stack([Self.pane(9, picked), Self.pane(1, scrimmed)])
        let (scrims, surface) = Self.plane(stack: stack)
        Self.show(scrims, [Self.binding(1)])
        #expect(!Self.shows(surface, 1, 200, 200), "the float, where it was picked up")

        Self.show(scrims, [], .cut)
        #expect(surface.veils.isEmpty)

        stack.panes[0] = Self.pane(9, dropped)
        Self.show(scrims, [Self.binding(1)])
        #expect(Self.shows(surface, 1, 200, 200), "and where it came to rest")
        #expect(!Self.shows(surface, 1, 350, 300))
        #expect(surface.changes.last == .dissolve)
    }

    @Test func aSetForAnotherDisplayLeavesThisOneAlone() {
        let here = Rect(x: 0, y: 0, width: 400, height: 400)
        let (scrims, surface) = Self.plane(stack: [Self.pane(1, here)])
        Self.show(scrims, [Self.binding(1)])
        let painted = surface.changes.count

        scrims.setScrims([Self.binding(2)], on: MonitorId(2), change: .dissolve, moving: [])
        #expect(surface.changes.count == painted)
        #expect(surface.veils.map(\.veil) == [0.3])
        #expect(scrims.veil(of: WindowId(1)) == 0.3)
        #expect(scrims.veil(of: WindowId(2)) == 0)
    }

    // The photograph: a full-screen capture, taken only when a set will read it.

    static func filming(_ filmer: InstantFilmer = InstantFilmer()) -> (Scrims, RecordingSurface) {
        let (scrims, surface) = Self.plane(stack: [], filmer: filmer)
        scrims.setScrims([Self.binding(1)], on: Self.monitor, change: .cut, moving: [])
        return (scrims, surface)
    }

    @Test func aDisplayFilmsItsDesktopWhenTheFirstSetNamesIt() {
        let (_, surface) = Self.filming()
        #expect(surface.desktop != nil)
    }

    /// With the setting off no set ever arrives, so this is what off costs.
    @Test func aDisplayNobodyIsVeilingFilmsNothing() {
        let filmer = InstantFilmer()
        let (scrims, surface) = Self.plane(stack: [], filmer: filmer)
        scrims.desktopMayHaveChanged()
        #expect(filmer.films.isEmpty)
        #expect(surface.desktop == nil)
        // …and the cover asks the same question by asking for the backdrop, so it builds no veil layer.
        #expect(scrims.backdrop(of: Self.monitor) == nil)
    }

    /// An old desktop is a better backdrop than none. Driven through `setBlur`, the one refilm the
    /// throttle does not hold back.
    @Test func aFailedFilmLeavesTheStandingPhotographAlone() {
        let filmer = InstantFilmer()
        let (scrims, surface) = Self.filming(filmer)
        #expect(surface.desktop != nil)
        filmer.answers = false
        scrims.setBlur(5)
        #expect(filmer.films.count == 2)
        #expect(surface.desktop != nil)
    }

    /// A desktop that declines to be filmed at all (no Screen Recording grant) would otherwise be asked
    /// again at every cover that comes down and every set the core names.
    @Test func aFilmThatFailedStillPacesTheNextOne() {
        let filmer = InstantFilmer()
        let (scrims, _) = Self.filming(filmer)
        filmer.answers = false
        scrims.setBlur(5)
        let attempts = filmer.films.count
        scrims.desktopMayHaveChanged()
        #expect(filmer.films.count == attempts)
    }

    // Out of sight. A display showing a full-screen window's Space films as black where the desktop was.

    final class HeldFilmer: DesktopFilmer {
        private(set) var pending: [@MainActor (DesktopFilm) -> Void] = []
        func film(desktopOf monitor: MonitorId, blurredBy radius: Double?, keeping strip: Rect?,
                  then: @escaping @MainActor (DesktopFilm) -> Void) {
            pending.append(then)
        }
    }

    @Test func aDesktopOutOfSightIsNotFilmed() {
        let filmer = InstantFilmer()
        let (scrims, surface) = Self.filming(filmer)
        let held = surface.desktop
        scrims.setDesktopShown(false, on: Self.monitor)
        scrims.setBlur(5)
        scrims.desktopMayHaveChanged()
        #expect(filmer.films.count == 1)
        #expect(surface.desktop === held)
    }

    @Test func aFilmInFlightWhenTheDesktopGoesIsTurnedAway() throws {
        let filmer = HeldFilmer()
        let surface = RecordingSurface()
        let scrims = Scrims(filmer: filmer, identify: { WindowId(UInt64($0)) }, stack: { [] },
                            scheduler: ManualScheduler(), build: { _, _, _ in surface })
        scrims.setDisplays([(Self.monitor, Self.display, 2)], geometry: ScreenGeometry(flipHeight: 800))
        scrims.setScrims([Self.binding(1)], on: Self.monitor, change: .cut, moving: [])
        let answer = try #require(filmer.pending.first)
        scrims.setDesktopShown(false, on: Self.monitor)
        answer(DesktopFilm(veiled: InstantFilmer.pixel, strip: nil))
        #expect(surface.desktop == nil)
    }

    @Test func theDesktopBackIsFilmedOnceItIsOnTheGlass() {
        let filmer = InstantFilmer()
        let clock = ManualScheduler()
        let (scrims, _) = Self.plane(stack: [], filmer: filmer, scheduler: clock)
        scrims.setScrims([Self.binding(1)], on: Self.monitor, change: .cut, moving: [])
        scrims.setDesktopShown(false, on: Self.monitor)
        scrims.setDesktopShown(true, on: Self.monitor)
        #expect(filmer.films.count == 1)
        while clock.fire() {}
        #expect(filmer.films.count == 2)
        scrims.desktopMayHaveChanged()
        #expect(filmer.films.count == 2)
    }

    /// The core hears the desktop is back as macOS starts bringing it back, and the server lists none
    /// of its windows until macOS has.
    @Test func theHoldLastsUntilTheScrimIsOnTheActiveSpace() {
        let here = Rect(x: 100, y: 100, width: 400, height: 300)
        let stack = Stack([Self.pane(1, here)])
        let clock = ManualScheduler()
        let (scrims, surface) = Self.plane(stack: stack, scheduler: clock)
        Self.show(scrims, [Self.binding(1)], .cut)
        let held = surface.veils
        let painted = surface.changes.count

        scrims.setDesktopShown(false, on: Self.monitor)
        stack.panes = []
        surface.isOnActiveSpace = false
        scrims.setDesktopShown(true, on: Self.monitor)
        scrims.recut()
        clock.fire()
        #expect(surface.changes.count == painted)
        #expect(surface.veils == held)

        stack.panes = [Self.pane(1, here)]
        surface.isOnActiveSpace = true
        while clock.fire() {}
        #expect(surface.veils == held)
        #expect(Self.shows(surface, 1, 200, 200))
    }

    /// For a few frames after macOS has shown the desktop, the server still has the window that was full
    /// screen at that size, in front of the neighbours it is landing beside.
    @Test func theHoldLastsUntilTheReadingStandsStill() {
        let here = Rect(x: 100, y: 100, width: 400, height: 300)
        let slot = Rect(x: 550, y: 100, width: 400, height: 300)
        let stack = Stack([Self.pane(2, slot), Self.pane(1, here)])
        let clock = ManualScheduler()
        let (scrims, surface) = Self.plane(stack: stack, scheduler: clock)
        Self.show(scrims, [Self.binding(1)], .cut)
        while clock.fire() {}
        scrims.setDesktopShown(false, on: Self.monitor)

        stack.panes = [Self.pane(2, Self.display), Self.pane(1, here)]   // still drawn full screen
        scrims.setDesktopShown(true, on: Self.monitor)
        clock.fire()
        clock.fire()
        #expect(Self.shows(surface, 1, 200, 200))
        stack.panes = [Self.pane(2, slot), Self.pane(1, here)]           // the server catches up
        while clock.fire() { #expect(Self.shows(surface, 1, 200, 200)) }
        #expect(Self.shows(surface, 1, 200, 200))
    }

    /// The reading of a full-screen Space lists none of the desktop's windows, so a cut against it would
    /// take every veil off.
    @Test func aDesktopOutOfSightHoldsItsMask() {
        let here = Rect(x: 100, y: 100, width: 400, height: 300)
        let stack = Stack([Self.pane(1, here)])
        let (scrims, surface) = Self.plane(stack: stack)
        Self.show(scrims, [Self.binding(1)], .cut)
        let held = surface.veils
        let painted = surface.changes.count
        #expect(!held.isEmpty)

        scrims.setDesktopShown(false, on: Self.monitor)
        stack.panes = []
        scrims.recut()
        Self.show(scrims, [Self.binding(1)], .cut)
        #expect(surface.changes.count == painted)
        #expect(surface.veils == held)
    }

    /// The window going full screen grows over its neighbours in the reading a few milliseconds before the
    /// core says why.
    @Test func aDesktopGoingOutOfSightHoldsTheMaskItLastStoodStillAt() {
        let here = Rect(x: 100, y: 100, width: 400, height: 300)
        let stack = Stack([Self.pane(1, here)])
        let clock = ManualScheduler()
        let (scrims, surface) = Self.plane(stack: stack, scheduler: clock)
        Self.show(scrims, [Self.binding(1)], .cut)
        while clock.fire() {}                                     // the watch sees it stand still
        let still = surface.veils
        #expect(Self.shows(surface, 1, 200, 200))

        stack.panes = [Self.pane(2, Self.display), Self.pane(1, here)]   // a window grows over it
        scrims.expectMovement()
        clock.fire()
        #expect(!Self.shows(surface, 1, 200, 200))

        scrims.setDesktopShown(false, on: Self.monitor)
        #expect(surface.veils == still)
    }

    /// A watch can stand still on a reading that lags, and only a recut puts the mask right.
    @Test func aRecutIsWhatTheHoldKeeps() {
        let here = Rect(x: 100, y: 100, width: 400, height: 300)
        let stack = Stack([Self.pane(1, here)])
        let clock = ManualScheduler()
        let (scrims, surface) = Self.plane(stack: stack, scheduler: clock)
        Self.show(scrims, [Self.binding(1)], .cut)
        stack.panes = [Self.pane(2, Self.display), Self.pane(1, here)]   // lagging, and standing still
        while clock.fire() {}
        #expect(!Self.shows(surface, 1, 200, 200))

        stack.panes = [Self.pane(1, here)]                                // caught up, with no set to say so
        scrims.recut()
        #expect(Self.shows(surface, 1, 200, 200))
        while clock.fire() {}

        scrims.setDesktopShown(false, on: Self.monitor)
        #expect(Self.shows(surface, 1, 200, 200))
    }

    @Test func whatAnArrivalStoodStillAtIsWhatTheHoldKeeps() {
        let here = Rect(x: 100, y: 100, width: 400, height: 300)
        let stack = Stack([Self.pane(1, here)])
        let clock = ManualScheduler()
        let (scrims, surface) = Self.plane(stack: stack, scheduler: clock)
        Self.show(scrims, [Self.binding(1)], .cut)
        while clock.fire() {}

        scrims.expectArrival()
        stack.panes.insert(Self.pane(9, Rect(x: 150, y: 150, width: 100, height: 100)), at: 0)
        while clock.fire() {}
        #expect(!Self.shows(surface, 1, 200, 200))

        scrims.setDesktopShown(false, on: Self.monitor)
        #expect(!Self.shows(surface, 1, 200, 200))
        #expect(Self.shows(surface, 1, 400, 300))
    }

    @Test func theCutAWatchEndsOnIsWhatTheHoldKeeps() {
        let pin = Rect(x: 0, y: 0, width: 500, height: 800)
        let under = Rect(x: 200, y: 0, width: 400, height: 800)
        let clock = ManualScheduler()
        let (scrims, surface) = Self.plane(stack: [Self.pane(1, pin), Self.pane(2, under)], scheduler: clock)
        Self.show(scrims, [Self.binding(1)], .dissolve, moving: [WindowId(2)])
        while clock.fire() {}
        #expect(!Self.shows(surface, 1, 350, 400))

        scrims.setDesktopShown(false, on: Self.monitor)
        #expect(!Self.shows(surface, 1, 350, 400))
    }

    @Test func theDesktopBackIsCutAgainstWhatTheServerShows() {
        let stack = Stack([Self.pane(1, Rect(x: 100, y: 100, width: 400, height: 300))])
        let clock = ManualScheduler()
        let (scrims, surface) = Self.plane(stack: stack, scheduler: clock)
        Self.show(scrims, [Self.binding(1)], .cut)
        scrims.setDesktopShown(false, on: Self.monitor)
        let moved = Rect(x: 500, y: 100, width: 400, height: 300)
        stack.panes = [Self.pane(1, moved)]
        scrims.setDesktopShown(true, on: Self.monitor)
        while clock.fire() {}
        #expect(Self.shows(surface, 1, 600, 200))
        #expect(!Self.shows(surface, 1, 200, 200))
    }

    // The frost. The blur is baked into the film, so the radius has to reach the filmer.

    /// A new radius makes the standing photograph wrong, not stale, so it skips the throttle.
    @Test func aNewRadiusRefilmsEveryDisplayAtOnce() {
        let filmer = InstantFilmer()
        let (scrims, _) = Self.filming(filmer)
        #expect(filmer.films.map(\.radius) == [0])
        scrims.setBlur(5)
        #expect(filmer.films.map(\.radius) == [0, 5])
    }

    @Test func theRadiusItAlreadyHasFilmsNothing() {
        let filmer = InstantFilmer()
        let (scrims, _) = Self.filming(filmer)
        scrims.setBlur(0)
        #expect(filmer.films.count == 1)
    }

    @Test func aNewRadiusFilmsNothingOnADisplayNobodyIsVeiling() {
        let filmer = InstantFilmer()
        let (scrims, _) = Self.plane(stack: [], filmer: filmer)
        scrims.setBlur(5)
        #expect(filmer.films.isEmpty)
    }

    /// The set arrives before the surface, as on a real desktop: `screensChanged` reaches the core
    /// first so every cover is closed against the surface that raised it, and only then are the displays
    /// swapped.
    @Test func aDisplayBuiltAfterTheRadiusWasSetFilmsAtIt() {
        let filmer = InstantFilmer()
        let (scrims, _) = Self.plane(stack: [], filmer: filmer)
        scrims.setBlur(5)
        scrims.setScrims([Self.binding(1)], on: MonitorId(2), change: .cut, moving: [])
        #expect(filmer.films.isEmpty)
        scrims.setDisplays([(MonitorId(2), Self.display, 2)],
                           geometry: ScreenGeometry(flipHeight: 800))
        #expect(filmer.films.last?.radius == 5)
    }

    @Test func retiringTakesEverySurfaceOffTheScreen() {
        let (scrims, surface) = Self.plane(stack: [])
        scrims.retireAll()
        #expect(surface.isRetired)
    }

    // Dissolve or cut — the core's word, carried through.

    static let left = Rect(x: 0, y: 0, width: 400, height: 700)
    static let right = Rect(x: 500, y: 0, width: 400, height: 700)

    @Test func theChangeThePlanePaintsIsTheOneTheCoreNamed() {
        let stack = Stack([Self.pane(1, Self.left), Self.pane(2, Self.right)])
        let (scrims, surface) = Self.plane(stack: stack)
        Self.show(scrims, [Self.binding(1)])
        #expect(surface.changes.last == .dissolve)

        // The same set again, against a stacking that moved *over* it: the core's word for that is a cut.
        stack.panes[1] = Self.pane(2, Rect(x: 200, y: 0, width: 400, height: 700))
        let painted = surface.changes.count
        Self.show(scrims, [Self.binding(1)], .cut)
        #expect(surface.changes.count > painted, "the mask was repainted at all")
        #expect(surface.changes.last == .cut)

        // And a veil moving is a dissolve, whatever the rectangles did — including the last one going,
        // which is focus landing on the window that was see-through.
        Self.show(scrims, [Self.binding(2)])
        #expect(surface.changes.last == .dissolve)
        Self.show(scrims, [])
        #expect(surface.veils.isEmpty)
        #expect(surface.changes.last == .dissolve)
    }
}

@Suite struct ScrimFrostTests {

    static func square(_ size: Int) -> CGImage {
        let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8,
                            bytesPerRow: size * 4, space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue
                                | CGBitmapInfo.byteOrder32Big.rawValue)!
        ctx.setFillColor(gray: 1, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: size, height: size))
        ctx.setFillColor(gray: 0, alpha: 1)
        ctx.fill(CGRect(x: size / 4, y: size / 4, width: size / 2, height: size / 2))
        return ctx.makeImage()!
    }

    /// Redrawn into a known layout: the channel order of an image Core Image made is not ours to assume.
    static func sample(_ image: CGImage, x: Int, y: Int) -> (light: Int, alpha: Int)? {
        let w = image.width, h = image.height
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8,
                                  bytesPerRow: w * 4, space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue
                                      | CGBitmapInfo.byteOrder32Big.rawValue)
        else { return nil }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        guard let data = ctx.data, x >= 0, x < w, y >= 0, y < h else { return nil }
        let pixel = data.bindMemory(to: UInt8.self, capacity: w * h * 4) + (y * w * 4 + x * 4)
        return (light: Int(pixel[1]), alpha: Int(pixel[0]))
    }

    @Test func aHardEdgeComesOutSoft() throws {
        let image = try #require(frosted(Self.square(64), sigma: 6))
        #expect(image.width == 64 && image.height == 64)
        let inside = try #require(Self.sample(image, x: 32, y: 32))   // was black
        let outside = try #require(Self.sample(image, x: 46, y: 32))  // was white, 2 pt clear
        #expect(inside.light > 20)
        #expect(outside.light < 250)
    }

    /// Unclamped, the blur reads transparency in from beyond the screen and leaves a see-through band
    /// down every side of the display.
    @Test func theDisplaysOwnEdgesStayOpaque() throws {
        let image = try #require(frosted(Self.square(64), sigma: 6))
        for (x, y) in [(0, 0), (63, 0), (0, 63), (63, 63), (32, 0), (0, 32)] {
            #expect(Self.sample(image, x: x, y: y)?.alpha == 255)
        }
    }

    @Test func aRadiusOfZeroIsNotAskedFor() throws {
        let raw = Self.square(64)
        #expect(frosted(raw, sigma: 0) === raw)
    }

}

@Suite struct ScrimShadeTests {

    static func grey(_ level: Int) -> CGImage {
        let ctx = CGContext(data: nil, width: 4, height: 4, bitsPerComponent: 8, bytesPerRow: 16,
                            space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue
                                | CGBitmapInfo.byteOrder32Big.rawValue)!
        ctx.setFillColor(gray: CGFloat(level) / 255, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: 4, height: 4))
        return ctx.makeImage()!
    }

    /// As the window server composites it: source-over, premultiplied, in encoded values.
    static func composite(window: Double, desktop: Int, veil v: Double) throws -> Double {
        let image = try #require(shaded(grey(desktop)))
        let pixel = try #require(ScrimFrostTests.sample(image, x: 1, y: 1))
        let alpha = Double(pixel.alpha) / 255, colour = Double(pixel.light) / 255
        return window * (1 - v * alpha) + v * colour
    }

    /// On white the setting's number means what it says.
    @Test func aWhiteWindowIsVeiledAsAMixWouldVeilIt() throws {
        for desktop in [0, 64, 128, 200, 255] {
            let mixed = 0.5 + 0.5 * Double(desktop) / 255
            #expect(abs(try Self.composite(window: 1, desktop: desktop, veil: 0.5) - mixed) < 1.5 / 255)
        }
    }

    @Test func aBlackWindowShowsOnlyTheMixingShare() throws {
        let shown = try Self.composite(window: 0, desktop: 200, veil: 0.5)
        #expect(abs(shown - 0.5 * (1 - veilShade) * 200 / 255) < 1.5 / 255)
    }

    @Test func noChannelExceedsItsAlpha() throws {
        for desktop in [0, 128, 255] {
            let image = try #require(shaded(Self.grey(desktop)))
            let pixel = try #require(ScrimFrostTests.sample(image, x: 2, y: 2))
            #expect(pixel.light <= pixel.alpha)
        }
    }

    @Test func aShadeOfZeroIsTheFilmItself() {
        let raw = Self.grey(90)
        #expect(shaded(raw, by: 0) === raw)
    }
}
