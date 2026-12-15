import ApplicationServices
import CoreGraphics
import Foundation
import Testing
import EmiraCore
@testable import EmiraShell

// Every `capture` is answered exactly once: the core raises the cover on the last `captureReady`, and
// nothing rescues a dropped ack, since the hold timer starts at the raise.

@Suite @MainActor struct CaptureServiceTests {

    static let display = MonitorId(1)

    /// Sinks are kept per batch: the interesting race is a superseded batch that answers anyway. Pieces
    /// can be sent one at a time, since a real batch's stills arrive about 10 ms apart.
    @MainActor final class ManualCapturer: SurfaceCapturer {
        private(set) var requests: [[CaptureRequest]] = []
        /// `nil` when a batch grows a cover rather than opening one.
        private(set) var bases: [BaseRequest?] = []
        var baseRequested: [Bool] { bases.map { $0 != nil } }
        private struct Sink {
            let piece: @MainActor (CapturePiece) -> Void
            let done: @MainActor () -> Void
        }
        private var sinks: [Sink] = []

        func capture(_ requests: [CaptureRequest], base: BaseRequest?,
                     piece: @escaping @MainActor (CapturePiece) -> Void,
                     done: @escaping @MainActor () -> Void) {
            self.requests.append(requests)
            self.bases.append(base)
            sinks.append(Sink(piece: piece, done: done))
        }

        func sendBase(batch: Int? = nil) {
            sink(batch)?.piece(.base(Self.image))
        }

        /// `pixels` matters only to the cache, which won't keep a still it can't shrink.
        func send(_ id: WindowId, size: Size = Size(width: 100, height: 100), pixels: Int = 1,
                  isWhole: Bool = true, batch: Int? = nil) {
            sink(batch)?.piece(.window(id, Self.surface(id, size, pixels: pixels, isWhole: isWhole)))
        }

        func close(batch: Int? = nil) {
            sink(batch)?.done()
        }

        func answer(with windows: [WindowId] = [], base: Bool = true, batch: Int? = nil) {
            let index = batch ?? sinks.count - 1
            guard sinks.indices.contains(index) else { return }
            if base, baseRequested[index] { sendBase(batch: index) }
            for id in windows { send(id, batch: index) }
            close(batch: index)
        }

        func answerAgain() { answer(with: []) }

        private func sink(_ batch: Int?) -> Sink? {
            let index = batch ?? sinks.count - 1
            return sinks.indices.contains(index) ? sinks[index] : nil
        }

        /// A distinct image per call, or a stand-in and the capture that replaces it couldn't be told apart.
        static func surface(_ id: WindowId, _ size: Size = Size(width: 100, height: 100),
                            pixels: Int = 1, isWhole: Bool = true) -> CapturedSurface {
            CapturedSurface(image: makeImage(side: pixels),
                            frame: Rect(x: Double(id.raw), y: 0,
                                        width: size.width, height: size.height),
                            isWhole: isWhole)
        }

        static let image: CGImage = makeImage()

        /// One pixel by default: a still that can't be shrunk is one the cache declines to keep.
        static func makeImage(side: Int = 1) -> CGImage {
            let context = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8,
                                    bytesPerRow: side * 4, space: CGColorSpaceCreateDeviceRGB(),
                                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            return context.makeImage()!
        }
    }

    @MainActor final class ManualScheduler: DelayScheduler {
        private var work: [(TimeInterval, @MainActor () -> Void)] = []

        func schedule(after seconds: TimeInterval, _ work: @escaping @MainActor () -> Void) {
            self.work.append((seconds, work))
        }

        var scheduledDelays: [TimeInterval] { work.map(\.0) }

        func fire() {
            let due = work
            work.removeAll()
            for (_, item) in due { item() }
        }
    }

    @MainActor final class EventLog {
        private(set) var events: [Event] = []
        /// Run at each event, so a test can inspect the store *at the moment of the ack*.
        var onEvent: (@MainActor () -> Void)?
        lazy var sink = EventSink { [self] event in
            events.append(event)
            onEvent?()
        }

        var capturedIds: [WindowId] {
            events.compactMap { if case .captureReady(let id) = $0 { id } else { nil } }
        }
    }

    static func registry(_ ids: [UInt64]) -> WindowRegistry {
        let registry = WindowRegistry()
        for id in ids {
            _ = registry.adopt(
                ObservedWindow(pid: 100, bundleId: "com.test.app", title: "w\(id)", role: .standard,
                               frame: Rect(x: 0, y: 0, width: 100, height: 100), isMinimized: false),
                element: AXWindow(AXUIElementCreateApplication(pid_t(id))),   // distinct per window
                number: CGWindowID(id))
        }
        return registry
    }

    static func service(_ ids: [UInt64], mode: CoverMode = .exact,
                        cache: SurfaceCache = SurfaceCache(reducer: .inline))
        -> (CaptureService, ManualCapturer, ManualScheduler, EventLog) {
        let capturer = ManualCapturer()
        let scheduler = ManualScheduler()
        let service = CaptureService(registry: registry(ids), capturer: capturer,
                                     scheduler: scheduler, cache: cache, mode: mode,
                                     deadline: 0.25)
        return (service, capturer, scheduler, EventLog())
    }

    // Every capture is answered, exactly once

    @Test func aBatchAcksEveryWindowItWasGiven() {
        let (service, capturer, _, log) = Self.service([1, 2, 3])
        service.capture(windows: [WindowId(1), WindowId(2), WindowId(3)], feedback: log.sink)
        #expect(log.events.isEmpty)
        capturer.answer(with: [WindowId(1), WindowId(2), WindowId(3)])

        #expect(log.capturedIds == [WindowId(1), WindowId(2), WindowId(3)])
    }

    @Test func aWindowTheRegistryNeverKnewIsStillAcked() {
        let (service, capturer, _, log) = Self.service([1])
        service.capture(windows: [WindowId(1), WindowId(2)], feedback: log.sink)

        #expect(capturer.requests.first?.map(\.id) == [WindowId(1)])
        capturer.answer(with: [WindowId(1)])

        #expect(log.capturedIds == [WindowId(1), WindowId(2)])
        #expect(service.surface(for: WindowId(2)) == nil)
    }

    @Test func aHeadBatchCutsWhatTheTarpHidesFromItsBase() {
        let capturer = ManualCapturer()
        let service = CaptureService(registry: Self.registry([1, 5]), capturer: capturer,
                                     scheduler: ManualScheduler(), deadline: 0.25)
        service.concealed = { [5] }
        service.capture(windows: [WindowId(1)], feedback: EventLog().sink)
        #expect(capturer.bases.last == BaseRequest(concealed: [5]))
    }

    /// AX destroys a window's element before the window server has finished fading it out.
    @Test func aHeadBatchCutsDepartedWindowsFromItsBase() {
        let registry = Self.registry([1, 2])
        let capturer = ManualCapturer()
        let service = CaptureService(registry: registry, capturer: capturer,
                                     scheduler: ManualScheduler(), deadline: 0.25)
        let log = EventLog()
        registry.forget(WindowId(2))                                  // closed, still fading

        service.capture(windows: [WindowId(1)], feedback: log.sink)

        #expect(capturer.requests.last?.map(\.number) == [1])
        #expect(capturer.bases.last == BaseRequest(departed: [2]))
        capturer.answer(with: [WindowId(1)])

        service.capture(windows: [WindowId(1)], feedback: log.sink)
        #expect(capturer.bases.count == 2)
        #expect(capturer.bases[1] == nil)
    }

    /// A head batch that times out has nothing to cover with, so this one grows an open cover.
    @Test func aCapturerThatNeverAnswersIsBoundedByTheDeadline() {
        let (service, capturer, scheduler, log) = Self.service([1, 2, 3])
        service.capture(windows: [WindowId(1)], feedback: log.sink)
        capturer.answer(with: [WindowId(1)])
        service.capture(windows: [WindowId(2), WindowId(3)], feedback: log.sink)
        #expect(scheduler.scheduledDelays == [0.25, 0.25])
        #expect(log.capturedIds == [WindowId(1)])

        scheduler.fire()
        #expect(log.capturedIds == [WindowId(1), WindowId(2), WindowId(3)])
        #expect(service.surface(for: WindowId(2)) == nil)
    }

    /// A second `captureReady` would re-raise the cover.
    @Test func aLateAnswerAfterTheDeadlineDoesNotAckASecondTime() {
        let (service, capturer, scheduler, log) = Self.service([1, 2])
        service.capture(windows: [WindowId(1)], feedback: log.sink)
        capturer.answer(with: [WindowId(1)])
        service.capture(windows: [WindowId(2)], feedback: log.sink)
        scheduler.fire()
        #expect(log.capturedIds == [WindowId(1), WindowId(2)])

        capturer.answer(with: [WindowId(2)], batch: 1)
        #expect(log.capturedIds == [WindowId(1), WindowId(2)])
        // The deadline settles acks, not entitlement: the cover is still up, so the still is its to paint.
        #expect(service.surface(for: WindowId(2)) != nil)
    }

    @Test func theDeadlineAfterTheCapturerAnsweredAcksNothingFurther() {
        let (service, capturer, scheduler, log) = Self.service([1])
        service.capture(windows: [WindowId(1)], feedback: log.sink)
        capturer.answer(with: [WindowId(1)])
        scheduler.fire()

        #expect(log.capturedIds == [WindowId(1)])
    }

    @Test func aCapturerThatAnswersTwiceIsAbsorbed() {
        let (service, capturer, _, log) = Self.service([1])
        service.capture(windows: [WindowId(1)], feedback: log.sink)
        capturer.answer(with: [WindowId(1)])
        capturer.answerAgain()

        #expect(log.capturedIds == [WindowId(1)])
    }

    /// A retarget before the cover is up. Superseding the first batch instead would raise the cover
    /// with every window already on screen blank.
    @Test func twoBatchesInFlightEachPayTheirOwnAcks() {
        let (service, capturer, _, log) = Self.service([1, 2])
        service.capture(windows: [WindowId(1)], feedback: log.sink)      // batch 0 — opens the cover
        service.capture(windows: [WindowId(2)], feedback: log.sink)      // batch 1 — grows it

        #expect(log.events.isEmpty)
        capturer.answer(with: [WindowId(2)], batch: 1)          // out of order, on purpose
        #expect(log.capturedIds == [WindowId(2)])
        capturer.answer(with: [WindowId(1)], batch: 0)
        #expect(log.capturedIds == [WindowId(2), WindowId(1)])
        #expect(service.surface(for: WindowId(1)) != nil)
        #expect(service.surface(for: WindowId(2)) != nil)
    }

    @Test func aBatchThatAnswersAfterItWasAlreadyResolvedDoesNothing() {
        let (service, capturer, scheduler, log) = Self.service([1, 2])
        service.capture(windows: [WindowId(1)], feedback: log.sink)      // batch 0
        service.capture(windows: [WindowId(2)], feedback: log.sink)      // batch 1
        capturer.answer(with: [WindowId(1)], batch: 0)
        scheduler.fire()
        #expect(log.capturedIds == [WindowId(1), WindowId(2)])

        capturer.answer(with: [WindowId(2)], batch: 1)
        #expect(log.capturedIds == [WindowId(1), WindowId(2)])
    }

    // The cover session: one base, one lifetime

    /// The first batch's windows have already teleported, so a second base would carry them, frozen,
    /// behind their own sliding layers.
    @Test func onlyTheBatchThatOpensACoverTakesABase() {
        let (service, capturer, _, log) = Self.service([1, 2, 3])
        service.capture(windows: [WindowId(1), WindowId(2)], feedback: log.sink)
        service.capture(windows: [WindowId(3)], feedback: log.sink)

        #expect(capturer.baseRequested == [true, false])
        capturer.answer(with: [WindowId(1), WindowId(2)], batch: 0)
        capturer.answer(with: [WindowId(3)], base: false, batch: 1)
        #expect(service.base(of: Self.display) != nil)
        #expect(service.surface(for: WindowId(3)) != nil)
    }

    /// What a corner survey waits on.
    @Test func thePlaneIsIdleOnlyWithNothingOut() {
        let (service, capturer, _, log) = Self.service([1, 2])
        #expect(service.isIdle)

        service.film(WindowId(1), on: Self.display) { _ in }
        #expect(!service.isIdle, "a film holds the window server too")
        capturer.close()
        #expect(service.isIdle)

        service.capture(windows: [WindowId(2)], feedback: log.sink)
        #expect(!service.isIdle)
        capturer.answer(with: [WindowId(2)])
        #expect(!service.isIdle, "the cover it opened is still up")
        _ = service.closeCover()
        #expect(service.isIdle)
    }

    /// Or a transition would inherit the previous one's stills for any window it didn't film.
    @Test func closingTheCoverStartsTheNextBatchFresh() {
        let (service, capturer, _, log) = Self.service([1, 2])
        service.capture(windows: [WindowId(1)], feedback: log.sink)
        capturer.answer(with: [WindowId(1)])
        #expect(service.surface(for: WindowId(1)) != nil)

        _ = service.closeCover()
        service.capture(windows: [WindowId(2)], feedback: log.sink)

        #expect(capturer.baseRequested == [true, true])
        #expect(service.surface(for: WindowId(1)) == nil)
        #expect(service.base(of: Self.display) == nil)
    }

    /// A command can arrive inside the cross-fade, which is why `discard` takes a token.
    @Test func aStaleTokenCannotFreeTheNextCoversStills() {
        let (service, capturer, _, log) = Self.service([1, 2])
        service.capture(windows: [WindowId(1)], feedback: log.sink)
        capturer.answer(with: [WindowId(1)])
        let token = service.closeCover()

        service.capture(windows: [WindowId(2)], feedback: log.sink)
        capturer.answer(with: [WindowId(2)], batch: 1)
        service.discard(token)

        #expect(service.surface(for: WindowId(2)) != nil)
        #expect(service.base(of: Self.display) != nil)
    }

    // No pixels ⇒ no cover (never a black one)

    /// The overlay's own fill is black.
    @Test func aHeadBatchWithNoBaseAsksTheCoreNotToCover() {
        let (service, _, scheduler, log) = Self.service([1, 2])
        service.capture(windows: [WindowId(1), WindowId(2)], feedback: log.sink)
        scheduler.fire()

        #expect(log.events == [.coverUnavailable(MonitorId(1))])
        #expect(log.capturedIds.isEmpty)
    }

    @Test func anAbandonedCoverLeavesTheNextBatchToOpenAFreshOne() {
        let (service, capturer, scheduler, log) = Self.service([1, 2])
        service.capture(windows: [WindowId(1)], feedback: log.sink)
        scheduler.fire()
        #expect(log.events == [.coverUnavailable(MonitorId(1))])

        service.capture(windows: [WindowId(2)], feedback: log.sink)
        #expect(capturer.baseRequested == [true, true])
        capturer.answer(with: [WindowId(2)], batch: 1)
        #expect(log.capturedIds == [WindowId(2)])
    }

    /// Its acks are still owed, but its images are of another cover's desktop.
    @Test func aBatchOutlivingItsCoverKeepsItsPixelsToItself() {
        let (service, capturer, _, log) = Self.service([1, 2, 3])
        service.capture(windows: [WindowId(1)], feedback: log.sink)       // batch 0 — head
        service.capture(windows: [WindowId(2)], feedback: log.sink)       // batch 1 — grows it, stays out
        capturer.answer(with: [], base: false, batch: 0)         // the head came back with nothing
        #expect(log.events == [.coverUnavailable(MonitorId(1))])

        service.capture(windows: [WindowId(3)], feedback: log.sink)       // batch 2 — a fresh cover
        capturer.answer(with: [WindowId(3)], batch: 2)
        capturer.answer(with: [WindowId(2)], batch: 1)           // the abandoned cover's batch, at last

        #expect(service.surface(for: WindowId(2)) == nil)
        #expect(service.surface(for: WindowId(3)) != nil)
        #expect(log.capturedIds == [WindowId(3), WindowId(2)])
    }

    @Test func anExtendingBatchWithNoBaseIsJustAMissingStill() {
        let (service, capturer, _, log) = Self.service([1, 2])
        service.capture(windows: [WindowId(1)], feedback: log.sink)
        capturer.answer(with: [WindowId(1)])
        service.capture(windows: [WindowId(2)], feedback: log.sink)
        capturer.answer(with: [], base: false, batch: 1)         // its still failed

        #expect(log.capturedIds == [WindowId(1), WindowId(2)])
        #expect(!log.events.contains(.coverUnavailable(MonitorId(1))))
        #expect(service.base(of: Self.display) != nil)
    }

    /// The head of a transition is invisible to frames-per-transition, which starts counting at the
    /// raise, so each batch reports its own cost and misses.
    @Test func everyBatchReportsWhatItCostAndWhatItMissed() {
        let (service, capturer, scheduler, log) = Self.service([1, 2, 3])
        var reports: [CaptureReport] = []
        service.onBatchResolved = { reports.append($0) }

        service.capture(windows: [WindowId(1), WindowId(2)], feedback: log.sink)
        capturer.answer(with: [WindowId(1)])                     // 2's still failed
        #expect(reports.count == 1)
        #expect(reports[0].windows == 2)
        #expect(reports[0].missing == 1)
        #expect(reports[0].isHead)
        #expect(!reports[0].timedOut)

        service.capture(windows: [WindowId(3)], feedback: log.sink)       // grows the cover
        scheduler.fire()
        #expect(reports.count == 2)
        #expect(!reports[1].isHead)
        #expect(reports[1].timedOut)
    }

    // Ordering: images before acks

    /// The last `captureReady` re-enters the pump synchronously and comes back out as `raiseCover`,
    /// which reads the store. Acking first would raise the cover over an empty cache.
    @Test func theStoreIsPopulatedBeforeTheFirstAckIsDelivered() {
        let (service, capturer, _, log) = Self.service([1, 2])
        var seen: [Bool] = []
        log.onEvent = { seen.append(service.surface(for: WindowId(1)) != nil && service.base(of: Self.display) != nil) }

        service.capture(windows: [WindowId(1), WindowId(2)], feedback: log.sink)
        capturer.answer(with: [WindowId(1), WindowId(2)])

        #expect(seen == [true, true])               // true already at the *first* ack, not just the last
    }

    @Test func aSurfaceCarriesTheFrameItWasCapturedFrom() {
        let (service, capturer, _, log) = Self.service([7])
        service.capture(windows: [WindowId(7)], feedback: log.sink)
        capturer.answer(with: [WindowId(7)])

        #expect(service.surface(for: WindowId(7))?.frame == Rect(x: 7, y: 0, width: 100, height: 100))
    }

    @Test func discardEmptiesTheStore() {
        let (service, capturer, _, log) = Self.service([1])
        service.capture(windows: [WindowId(1)], feedback: log.sink)
        capturer.answer(with: [WindowId(1)])
        #expect(service.surface(for: WindowId(1)) != nil)

        service.discard(service.closeCover())
        #expect(service.surface(for: WindowId(1)) == nil)
        #expect(service.base(of: Self.display) == nil)
    }

    @Test func aFailedStillIsAckedAndLeavesNoSurface() {
        let (service, capturer, _, log) = Self.service([1, 2])
        service.capture(windows: [WindowId(1), WindowId(2)], feedback: log.sink)
        capturer.answer(with: [WindowId(1)])        // 2's capture failed

        #expect(log.capturedIds == [WindowId(1), WindowId(2)])
        #expect(service.surface(for: WindowId(1)) != nil)
        #expect(service.surface(for: WindowId(2)) == nil)
    }
}

/// Synthetic images, because two mistakes look plausible: Core Graphics draws from a bottom-left
/// origin into a top-down buffer, and the alpha byte's position depends on a bitmap-info flag.
@Suite struct CornerRadiusTests {

    /// What a `desktopIndependentWindow` capture of a real window looks like at its corners.
    static func window(radius: CGFloat, size: CGSize, scale: CGFloat = 1) -> CGImage {
        let pixels = CGSize(width: size.width * scale, height: size.height * scale)
        let context = CGContext(data: nil, width: Int(pixels.width), height: Int(pixels.height),
                                bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpaceCreateDeviceRGB(),
                                bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue
                                    | CGBitmapInfo.byteOrder32Big.rawValue)!
        context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        let rect = CGRect(origin: .zero, size: pixels)
        context.addPath(CGPath(roundedRect: rect, cornerWidth: radius * scale,
                               cornerHeight: radius * scale, transform: nil))
        context.fillPath()
        return context.makeImage()!
    }

    static func retagged(_ image: CGImage, as name: CFString) -> CGImage? {
        guard let space = CGColorSpace(name: name) else { return nil }
        if space.model == .rgb { return image.copy(colorSpace: space) }
        let (width, height) = (image.width, image.height)
        let argb = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                             space: CGColorSpaceCreateDeviceRGB(),
                             bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue
                                 | CGBitmapInfo.byteOrder32Big.rawValue)!
        argb.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        let source = argb.data!.bindMemory(to: UInt8.self, capacity: width * height * 4)
        var grey = [UInt8](repeating: 0, count: width * height * 2)
        for pixel in 0..<(width * height) {
            grey[pixel * 2] = source[pixel * 4]
            grey[pixel * 2 + 1] = source[pixel * 4]
        }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 16, bytesPerRow: width * 2,
                       space: space, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                       provider: CGDataProvider(data: Data(grey) as CFData)!, decode: nil, shouldInterpolate: false,
                       intent: .defaultIntent)
    }

    @Test(arguments: [CGColorSpace.displayP3, CGColorSpace.sRGB, CGColorSpace.genericGrayGamma2_2].map { $0 as String })
    func aStillReadsAlikeInAnyColourSpace(_ name: String) throws {
        let whole = Self.window(radius: 12, size: CGSize(width: 400, height: 300))
        let holed = Self.unpainting(whole, 100, onRight: true)
        let retagged = try #require(Self.retagged(whole, as: name as CFString))
        #expect(CapturedSurface.measuredCorner(of: retagged, scale: 1)
                == CapturedSurface.measuredCorner(of: whole, scale: 1))
        #expect(CapturedSurface.measuredCorner(of: retagged, scale: 1) != nil)
        #expect(CapturedSurface.measuredWhole(of: retagged))
        #expect(!CapturedSurface.measuredWhole(of: try #require(Self.retagged(holed, as: name as CFString))))
    }

    @Test(arguments: [0.0, 6.0, 10.0, 12.0, 16.0, 26.0])
    func theRadiusIsReadBackOffTheAlpha(radius: Double) {
        let image = Self.window(radius: CGFloat(radius), size: CGSize(width: 400, height: 300))
        let measured = CapturedSurface.measuredCorner(of: image, scale: 1)?.radius
        #expect(measured != nil)
        #expect(abs((measured ?? -1) - radius) <= 0.25)
    }

    @Test func theRadiusIsScaleIndependent() {
        let oneX = Self.window(radius: 12, size: CGSize(width: 400, height: 300), scale: 1)
        let twoX = Self.window(radius: 12, size: CGSize(width: 400, height: 300), scale: 2)
        #expect(abs((CapturedSurface.measuredCorner(of: oneX, scale: 1)?.radius ?? -1) - 12) <= 0.25)
        #expect(abs((CapturedSurface.measuredCorner(of: twoX, scale: 2)?.radius ?? -1) - 12) <= 0.25)
    }

    @Test func itMeasuresTheTopCornerNotTheBottom() {
        let size = CGSize(width: 400, height: 300)
        let context = CGContext(data: nil, width: 400, height: 300, bitsPerComponent: 8,
                                bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue
                                    | CGBitmapInfo.byteOrder32Big.rawValue)!
        context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        // Core Graphics' origin is bottom-left, so this rounds the image's *bottom* corners and leaves
        // the top square.
        context.addPath(CGPath(roundedRect: CGRect(origin: .zero, size: size),
                               cornerWidth: 20, cornerHeight: 20, transform: nil))
        context.addRect(CGRect(x: 0, y: 100, width: 400, height: 200))
        context.fillPath()
        #expect(CapturedSurface.measuredCorner(of: context.makeImage()!, scale: 1)?.radius == 0)
    }

    @Test func anOpaqueSurfaceHasNoAnswer() {
        let image = Self.window(radius: 0, size: CGSize(width: 400, height: 300))
        // A square window answers 0; `nil` is for a capture no real window produces.
        #expect(CapturedSurface.measuredCorner(of: image, scale: 1)?.radius == 0)

        let blank = CGContext(data: nil, width: 400, height: 300, bitsPerComponent: 8, bytesPerRow: 0,
                              space: CGColorSpaceCreateDeviceRGB(),
                              bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue
                                  | CGBitmapInfo.byteOrder32Big.rawValue)!
        #expect(CapturedSurface.measuredCorner(of: blank.makeImage()!, scale: 1)?.radius == nil)
    }

    /// What an app that paints only what's on screen hands back for a column hanging off the display.
    static func unpainting(_ image: CGImage, _ points: Double, onRight: Bool,
                           scale: CGFloat = 1) -> CGImage {
        let width = image.width, height = image.height
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue
                                    | CGBitmapInfo.byteOrder32Big.rawValue)!
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        // `.copy` rather than a blend: the band has to come out at alpha 0, not at the image's alpha
        // multiplied by something.
        context.setBlendMode(.copy)
        context.setFillColor(CGColor(gray: 0, alpha: 0))
        let band = points * scale
        context.fill(CGRect(x: onRight ? CGFloat(width) - band : 0, y: 0,
                            width: band, height: CGFloat(height)))
        return context.makeImage()!
    }

    /// One probe alone reads unpainted window as corner and answers a plausible wrong radius.
    @Test(arguments: [1.0, 2.0, 4.0, 8.0, 32.0, 100.0], [false, true])
    func anUnpaintedEdgeDoesNotInflateTheRadius(unpainted: Double, onRight: Bool) {
        let whole = Self.window(radius: 12, size: CGSize(width: 400, height: 300))
        let image = Self.unpainting(whole, unpainted, onRight: onRight)
        let measured = CapturedSurface.measuredCorner(of: image, scale: 1)?.radius
        #expect(measured != nil)
        #expect(abs((measured ?? -1) - 12) <= 0.25)
    }

    /// The window server draws a window it animates open inside a one-pixel clear border.
    static func bordered(_ image: CGImage, sides: Bool, ends: Bool) -> CGImage {
        let (dx, dy) = (sides ? 1 : 0, ends ? 1 : 0)
        let context = CGContext(data: nil, width: image.width + 2 * dx, height: image.height + 2 * dy,
                                bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue
                                    | CGBitmapInfo.byteOrder32Big.rawValue)!
        context.draw(image, in: CGRect(x: dx, y: dy, width: image.width, height: image.height))
        return context.makeImage()!
    }

    @Test(arguments: [(true, false), (false, true), (true, true)])
    func aWindowFilmedOpeningMeasuresItsOwnCorner(sides: Bool, ends: Bool) {
        let whole = Self.window(radius: 17, size: CGSize(width: 400, height: 300), scale: 2)
        let image = Self.bordered(whole, sides: sides, ends: ends)
        let measured = CapturedSurface.measuredCorner(of: image, scale: 2)
        #expect(abs((measured?.radius ?? -1) - 17) <= 0.25)
        #expect(measured?.isAtRest == false, "a window drawn inside a border is not at rest")
    }

    /// A fractional inset antialiases to a rim only part clear, as a window drawn at a fractional
    /// position inside its surface does.
    static func inset(_ inset: CGFloat, top: Bool = true, sides: Bool = true, bottom: Bool = true,
                      radius: CGFloat = 17, alpha: CGFloat = 1) -> CGImage {
        let (width, height) = (800, 600)
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue
                                    | CGBitmapInfo.byteOrder32Big.rawValue)!
        context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: alpha))
        // Core Graphics' origin is bottom-left, so the image's top is the rect's `maxY`.
        let x = sides ? inset : 0, y = bottom ? inset : 0
        let rect = CGRect(x: x, y: y, width: CGFloat(width) - 2 * x,
                          height: CGFloat(height) - y - (top ? inset : 0))
        context.addPath(CGPath(roundedRect: rect, cornerWidth: radius * 2, cornerHeight: radius * 2,
                               transform: nil))
        context.fillPath()
        return context.makeImage()!
    }

    /// Read as corner, a rim a quarter of a pixel deep would be 20 pt of a 17 pt corner.
    @Test(arguments: [0.25, 0.5, 1.0, 1.5, 2.0])
    func aBorderIsReadPastWhateverItsWidth(inset: Double) {
        for (top, sides, bottom) in [(true, true, true), (true, false, true), (false, true, false)] {
            let measured = CapturedSurface.measuredCorner(
                of: Self.inset(CGFloat(inset), top: top, sides: sides, bottom: bottom), scale: 2)
            #expect(abs((measured?.radius ?? -1) - 17) <= 0.25, "\(inset) px: \(top), \(sides), \(bottom)")
            #expect(measured?.isAtRest == false)
        }
    }

    /// Both corners show what is along the top, so a border there needs no partner at the bottom.
    @Test func aBorderAlongTheTopAloneIsReadPast() {
        let measured = CapturedSurface.measuredCorner(of: Self.inset(1, sides: false, bottom: false),
                                                      scale: 2)
        #expect(abs((measured?.radius ?? -1) - 17) <= 0.25)
        #expect(measured?.isAtRest == false)
    }

    /// A margin wider than the window server draws is unpainted or translucent window, not border.
    @Test func aBorderWiderThanTheWindowServerDrawsIsNotReadPast() {
        #expect(CapturedSurface.measuredCorner(of: Self.inset(3), scale: 2) == nil)
    }

    /// A fade is clear everywhere at once, which no corner is: a window going away is not one to read.
    @Test func aFadingWindowIsNotACorner() {
        #expect(CapturedSurface.measuredCorner(of: Self.inset(0, alpha: 0.98), scale: 2) == nil)
    }

    /// A band on one side is the app's, not the window server's.
    @Test func aWindowDrawnInsideNoBorderIsAtRest() {
        #expect(CapturedSurface.measuredCorner(of: Self.inset(0), scale: 2)?.isAtRest == true)
        let whole = Self.window(radius: 12, size: CGSize(width: 400, height: 300))
        let banded = Self.unpainting(whole, 2, onRight: true)
        #expect(CapturedSurface.measuredCorner(of: banded, scale: 1)?.isAtRest == true)
    }

    /// A block reaching the next corner would read that corner's clear as border.
    @Test(arguments: [(400.0, 48.0), (400.0, 60.0), (400.0, 80.0), (400.0, 100.0), (400.0, 106.0),
                      (100.0, 400.0), (48.0, 400.0)])
    func aShortWindowIsReadWithinItsOwnHalf(width: Double, height: Double) {
        let whole = Self.window(radius: 17, size: CGSize(width: width, height: height), scale: 2)
        let resting = CapturedSurface.measuredCorner(of: whole, scale: 2)
        #expect(abs((resting?.radius ?? -1) - 17) <= 0.25)
        #expect(resting?.isAtRest == true)
        let opening = CapturedSurface.measuredCorner(of: Self.bordered(whole, sides: true, ends: true),
                                                     scale: 2)
        #expect(abs((opening?.radius ?? -1) - 17) <= 0.25)
        #expect(opening?.isAtRest == false)
    }

    /// Clear inside both blocks, short of their edges and far strips, is more than any corner leaves there.
    @Test func aBlockClearPastItsCornerIsNotACorner() {
        let whole = Self.window(radius: 12, size: CGSize(width: 400, height: 300))
        let context = CGContext(data: nil, width: 400, height: 300, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpaceCreateDeviceRGB(),
                                bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue
                                    | CGBitmapInfo.byteOrder32Big.rawValue)!
        context.draw(whole, in: CGRect(x: 0, y: 0, width: 400, height: 300))
        context.clear(CGRect(x: 10, y: 240, width: 50, height: 50))
        context.clear(CGRect(x: 340, y: 240, width: 50, height: 50))
        #expect(CapturedSurface.measuredCorner(of: context.makeImage()!, scale: 1) == nil)
    }

    /// At rest wins, and the first where both are alike.
    @Test func theReadingARoundingTakesIsOneAtRest() {
        let opening = CornerReading(radius: 17.04, isAtRest: false)
        let resting = CornerReading(radius: 17.15, isAtRest: true)
        #expect(CornerReading.preferred(opening, resting) == resting)
        #expect(CornerReading.preferred(resting, opening) == resting)
        #expect(CornerReading.preferred(resting, CornerReading(radius: 12, isAtRest: true)) == resting)
        #expect(CornerReading.preferred(opening, CornerReading(radius: 12, isAtRest: false)) == opening)
        #expect(CornerReading.preferred(nil, opening) == opening)
        #expect(CornerReading.preferred(opening, nil) == opening)
        #expect(CornerReading.preferred(nil, nil) == nil)
    }

    /// A column too wide for the viewport has no honest corner left. Unpainted edges only add to the
    /// deficit, so the answer may inflate or refuse, but never shrink.
    @Test func unpaintedEdgesNeverUnderReport() {
        let whole = Self.window(radius: 12, size: CGSize(width: 400, height: 300))
        let image = Self.unpainting(Self.unpainting(whole, 4, onRight: false), 4, onRight: true)
        let measured = CapturedSurface.measuredCorner(of: image, scale: 1)?.radius
        #expect(measured == nil || (measured ?? 0) >= 12 - 0.25)
    }
}

/// The sizes are ones ScreenCaptureKit returned: a child films its whole family, and a parent films the
/// union of itself and a child reaching past its edge.
@Suite struct SurfaceStillTests {
    @Test func aStillThatIsItsWindowMatchesTheScaleItIsDrawnAt() {
        let frame = CGRect(x: 303, y: 267, width: 1314, height: 762)
        #expect(isSurface(CGSize(width: 2628, height: 1524), of: frame, at: 2))
        #expect(isSurface(CGSize(width: 1314, height: 762), of: frame, at: 1))
        #expect(!isSurface(CGSize(width: 1314, height: 762), of: frame, at: 2))
    }

    @Test func aFrameAtFractionalPointsStillMatches() {
        #expect(isSurface(CGSize(width: 2689, height: 2354),
                          of: CGRect(x: 0, y: 0, width: 1344.36, height: 1177), at: 2))
    }

    @Test func aWindowFilmedWhileOpeningStillMatches() {
        // Filmed at its final 400×300 while the window list still said 398×298.
        #expect(isSurface(CGSize(width: 800, height: 600),
                          of: CGRect(x: 1474, y: 246, width: 398, height: 298), at: 2))
    }

    @Test func aChildFilmedWithItsParentDoesNot() {
        // Zoom's "Join meeting", 400×441 on screen, filmed as its 1314×710 main window.
        #expect(!isSurface(CGSize(width: 2628, height: 1420),
                           of: CGRect(x: 760, y: 402, width: 400, height: 441), at: 2))
    }

    @Test func aParentFilmedWithAChildPastItsEdgeDoesNot() {
        // 1000×700 with a 400-wide child hanging 150 pt off the right: one axis grows, the other does not.
        #expect(!isSurface(CGSize(width: 2300, height: 1400),
                           of: CGRect(x: 400, y: 200, width: 1000, height: 700), at: 2))
    }

    /// The scale is the one the window is drawn at, not whichever whole number the pixels divide into.
    @Test func aFamilyAWholeMultipleOfItsChildIsNotTheChildAtAFinerScale() {
        // A 400×300 child of an 800×600 parent, filmed at 2× with its family: the child's frame at 4×.
        #expect(!isSurface(CGSize(width: 1600, height: 1200),
                           of: CGRect(x: 0, y: 0, width: 400, height: 300), at: 2))
    }

    static let frame = CGRect(x: 200, y: 437, width: 600, height: 432)

    static func kept(_ sizes: [CGSize?], carryingChildren: Bool = true) async
        -> (still: SurfaceStill?, asked: [Bool]) {
        var asked: [Bool] = [], sizes = sizes
        let still = await keptStill(of: frame, at: 2, carryingChildren: carryingChildren) { withChildren in
            asked.append(withChildren)
            guard let size = sizes.removeFirst() else { return nil }
            return CGContext(data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8,
                             bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                             bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue)?.makeImage()
        }
        return (still, asked)
    }

    @Test func aStillThatIsItsWindowIsTheOneTake() async {
        let (still, asked) = await Self.kept([CGSize(width: 1200, height: 864)])
        #expect(asked == [true])
        #expect(still?.scale == 2)
        #expect(still?.isExact == true)
        #expect(still?.needsAlone == false)
    }

    /// An opening window is drawn at its final size while its frame lags: near enough to stand in for it,
    /// and too far to be the window at rest.
    @Test func aWindowFilmedWhileOpeningIsNotAtRest() async {
        let (still, asked) = await Self.kept([CGSize(width: 1216, height: 876)])
        #expect(asked == [true])
        #expect(still?.scale == 2)
        #expect(still?.isExact == false)
        #expect(isExactly(CGSize(width: 2689, height: 2354),
                          of: CGRect(x: 0, y: 0, width: 1344.36, height: 1177), at: 2))
    }

    /// The sizes are the probe's: a parent with a child 150 pt past its edge, with and without it.
    @Test func aFamilyIsRetakenAloneAndKeptSo() async {
        let (still, asked) = await Self.kept([CGSize(width: 1500, height: 864),
                                              CGSize(width: 1200, height: 864)])
        #expect(asked == [true, false])
        #expect(still?.image.width == 1200)
        #expect(still?.scale == 2)
        #expect(still?.needsAlone == true)
    }

    /// A frame read before the window was resized fits neither take. Its children were not the trouble, so it
    /// keeps the still that carries them and is never filmed alone for it.
    @Test func aWindowResizedSinceItsFrameWasReadKeepsItsChildren() async {
        let (still, asked) = await Self.kept([CGSize(width: 1360, height: 864),
                                              CGSize(width: 1360, height: 866)])
        #expect(asked == [true, false])
        #expect(still?.image.height == 864, "the still taken with its children")
        #expect(still?.scale == nil)
        #expect(still?.needsAlone == false)
    }

    @Test func aRetakeThatFailsKeepsTheFirst() async {
        let (still, _) = await Self.kept([CGSize(width: 1500, height: 864), nil])
        #expect(still?.image.width == 1500)
        #expect(still?.needsAlone == false)
    }

    @Test func aWindowFilmedAloneIsOneTakeWhateverItHolds() async {
        let (still, asked) = await Self.kept([CGSize(width: 1500, height: 864)], carryingChildren: false)
        #expect(asked == [false])
        #expect(still?.scale == nil)
        #expect(still?.needsAlone == false)
    }

    @Test func aFirstTakeThatFailsIsNoStill() async {
        let (still, asked) = await Self.kept([nil])
        #expect(asked == [true])
        #expect(still == nil)
    }
}

/// A window's own rounded corners are transparent too, and every real still has them.
@Suite struct WholeStillTests {

    typealias Window = CornerRadiusTests

    @Test(arguments: [0.0, 12.0, 26.0])
    func aWindowsOwnCornersAreNotAHole(radius: Double) {
        let big = Window.window(radius: CGFloat(radius), size: CGSize(width: 400, height: 300))
        #expect(CapturedSurface.measuredWhole(of: big))
        // A corner is a far larger share of a small window, which is where a false positive would show.
        let small = Window.window(radius: CGFloat(radius), size: CGSize(width: 120, height: 90))
        #expect(CapturedSurface.measuredWhole(of: small))
    }

    /// A twentieth of the width is the resolution.
    @Test(arguments: [20.0, 40.0, 100.0, 200.0], [false, true])
    func anUnpaintedBandIsAHole(unpainted: Double, onRight: Bool) {
        let whole = Window.window(radius: 12, size: CGSize(width: 400, height: 300))
        let holed = Window.unpainting(whole, unpainted, onRight: onRight)
        #expect(CapturedSurface.measuredWhole(of: whole))
        #expect(!CapturedSurface.measuredWhole(of: holed))
    }

    /// What a window filmed before it ever drew looks like.
    @Test func anEntirelyUnpaintedStillIsAHole() {
        let blank = CGContext(data: nil, width: 400, height: 300, bitsPerComponent: 8, bytesPerRow: 0,
                              space: CGColorSpaceCreateDeviceRGB(),
                              bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue
                                  | CGBitmapInfo.byteOrder32Big.rawValue)!
        #expect(!CapturedSurface.measuredWhole(of: blank.makeImage()!))
    }
}

@Suite @MainActor struct CoverModeTests {

    typealias Capturer = CaptureServiceTests.ManualCapturer
    typealias Log = CaptureServiceTests.EventLog

    /// Big enough to reduce, since a photograph that can't be isn't kept. Minted at 0, below every batch
    /// the service runs, or a stand-in would never be overtaken by its own refresh.
    static func warm(_ id: WindowId, _ size: Size) -> SurfaceCache {
        let cache = SurfaceCache(keepsStills: true, reducer: .inline)
        cache.record(Capturer.surface(id, size, pixels: 40), mintedAt: 0, for: id, pinnedBy: nil)
        return cache
    }

    static func refreshed(_ log: Log) -> [WindowId] {
        log.events.compactMap { if case .captureRefreshed(let id) = $0 { id } else { nil } }
    }

    static let size = Size(width: 800, height: 600)

    @Test func aKeptStillAnswersForItsWindowWithoutWaiting() {
        let cache = Self.warm(WindowId(1), Self.size)
        let (service, capturer, _, log) = CaptureServiceTests.service([1, 2], mode: .immediate,
                                                                     cache: cache)
        service.capture([CaptureTarget(id: WindowId(1), size: Self.size),
                         CaptureTarget(id: WindowId(2), size: Self.size)], feedback: log.sink)

        capturer.sendBase()
        #expect(log.capturedIds == [WindowId(1)])
        #expect(service.surface(for: WindowId(1)) != nil)

        capturer.send(WindowId(2), size: Self.size)
        #expect(log.capturedIds == [WindowId(1), WindowId(2)])
        #expect(Self.refreshed(log).isEmpty)
    }

    /// A raise before the base would paint the overlay's black fill over the desktop.
    @Test func aStandInStillWaitsForTheBase() {
        let cache = Self.warm(WindowId(1), Self.size)
        let (service, capturer, _, log) = CaptureServiceTests.service([1], mode: .immediate,
                                                                     cache: cache)
        service.capture([CaptureTarget(id: WindowId(1), size: Self.size)], feedback: log.sink)

        #expect(log.events.isEmpty)
        capturer.sendBase()
        #expect(log.capturedIds == [WindowId(1)])
    }

    /// A second `captureReady` would re-raise the cover.
    @Test func aStoodInWindowsOwnStillArrivesAsARefresh() {
        let cache = Self.warm(WindowId(1), Self.size)
        let (service, capturer, _, log) = CaptureServiceTests.service([1], mode: .immediate,
                                                                     cache: cache)
        service.capture([CaptureTarget(id: WindowId(1), size: Self.size)], feedback: log.sink)
        capturer.sendBase()
        let standIn = service.surface(for: WindowId(1))

        capturer.send(WindowId(1), size: Self.size)
        #expect(log.capturedIds == [WindowId(1)])
        #expect(Self.refreshed(log) == [WindowId(1)])
        #expect(service.surface(for: WindowId(1))?.image !== standIn?.image)
    }

    /// The store declines a holed still, so a repaint would cross-fade to the same pixels.
    @Test func aHoledStillDoesNotAskForARepaint() {
        let cache = Self.warm(WindowId(1), Self.size)
        var report: CaptureReport?
        let (service, capturer, _, log) = CaptureServiceTests.service([1], mode: .immediate,
                                                                     cache: cache)
        service.onBatchResolved = { report = $0 }
        service.capture([CaptureTarget(id: WindowId(1), size: Self.size)], feedback: log.sink)
        capturer.sendBase()
        let standIn = service.surface(for: WindowId(1))

        capturer.send(WindowId(1), size: Self.size, isWhole: false)
        capturer.close()

        #expect(log.capturedIds == [WindowId(1)])
        #expect(Self.refreshed(log).isEmpty)
        #expect(service.surface(for: WindowId(1))?.image === standIn?.image, "still the kept pixels")
        #expect(report?.standing == 1)
    }

    /// The raise reads the store and finds the window's own pixels already there.
    @Test func aStillThatBeatsTheRaiseReplacesTheStandInSilently() {
        let cache = Self.warm(WindowId(1), Self.size)
        let (service, capturer, _, log) = CaptureServiceTests.service([1], mode: .immediate,
                                                                     cache: cache)
        service.capture([CaptureTarget(id: WindowId(1), size: Self.size)], feedback: log.sink)

        capturer.send(WindowId(1), size: Self.size)
        #expect(log.events.isEmpty)
        capturer.sendBase()
        #expect(log.capturedIds == [WindowId(1)])
        #expect(Self.refreshed(log).isEmpty)
    }

    /// Two acks for one window would raise the cover twice.
    @Test func aPieceDeliveredTwiceBeforeTheBaseIsStillOneAck() {
        let (service, capturer, _, log) = CaptureServiceTests.service([1], mode: .exact)
        service.capture(windows: [WindowId(1)], feedback: log.sink)

        capturer.send(WindowId(1))
        capturer.send(WindowId(1))
        capturer.sendBase()

        #expect(log.capturedIds == [WindowId(1)])
    }

    /// A repaint would name a layer of another transition, with nothing behind it to paint.
    @Test func aStandInOutlivingItsCoverDoesNotAskForARefresh() {
        let cache = Self.warm(WindowId(1), Self.size)
        let (service, capturer, _, log) = CaptureServiceTests.service([1, 2], mode: .immediate,
                                                                     cache: cache)
        service.capture([CaptureTarget(id: WindowId(1), size: Self.size)], feedback: log.sink)
        capturer.sendBase()                                  // batch 0's stand-in is acked
        #expect(log.capturedIds == [WindowId(1)])

        _ = service.closeCover()
        service.capture([CaptureTarget(id: WindowId(2), size: Self.size)], feedback: log.sink)
        capturer.answer(with: [WindowId(2)], batch: 1)       // a whole new cover claims the store

        capturer.send(WindowId(1), size: Self.size, batch: 0)   // …and the old batch answers at last
        #expect(Self.refreshed(log).isEmpty)
        #expect(service.surface(for: WindowId(1)) == nil)
    }

    @Test func theWindowsTheGateWaitsOnAreFilmedFirst() {
        let cache = Self.warm(WindowId(1), Self.size)
        let (service, capturer, _, log) = CaptureServiceTests.service([1, 2, 3], mode: .immediate,
                                                                     cache: cache)
        service.capture([CaptureTarget(id: WindowId(1), size: Self.size),
                         CaptureTarget(id: WindowId(2), size: Self.size),
                         CaptureTarget(id: WindowId(3), size: Self.size)], feedback: log.sink)

        #expect(capturer.requests.first?.map(\.id) == [WindowId(2), WindowId(3), WindowId(1)])
    }

    /// The deadline settles a batch's acks, not its refreshes.
    @Test func aStandInOvertakenAfterTheDeadlineIsStillRepainted() {
        let cache = Self.warm(WindowId(1), Self.size)
        let (service, capturer, scheduler, log) = CaptureServiceTests.service([1, 2], mode: .immediate,
                                                                             cache: cache)
        service.capture([CaptureTarget(id: WindowId(1), size: Self.size),
                         CaptureTarget(id: WindowId(2), size: Self.size)], feedback: log.sink)
        capturer.sendBase()
        scheduler.fire()                                     // 2 never landed; the deadline acks it
        #expect(log.capturedIds == [WindowId(1), WindowId(2)])

        capturer.send(WindowId(1), size: Self.size)
        #expect(Self.refreshed(log) == [WindowId(1)])
        #expect(log.capturedIds.count == 2, "still one ack each")
    }

    /// A still pinned during the cross-fade would outlive the `discard` meant to release it.
    @Test func aLateStillAfterTheCoverClosedAsksForNoRepaint() {
        let cache = Self.warm(WindowId(1), Self.size)
        let (service, capturer, scheduler, log) = CaptureServiceTests.service([1], mode: .immediate,
                                                                             cache: cache)
        service.capture([CaptureTarget(id: WindowId(1), size: Self.size)], feedback: log.sink)
        capturer.sendBase()
        scheduler.fire()
        service.discard(service.closeCover())

        capturer.send(WindowId(1), size: Self.size, pixels: 40)
        #expect(Self.refreshed(log).isEmpty)
        #expect(service.surface(for: WindowId(1)) == nil, "kept, but no cover may paint it")
    }

    // Keeping a still for the next cover

    @Test func aWindowRestingAtANewSizeIsFilmedForTheNextCover() {
        let cache = Self.warm(WindowId(1), Self.size)
        let (service, capturer, _, _) = CaptureServiceTests.service([1, 2], mode: .immediate, cache: cache)
        cache.record(Capturer.surface(WindowId(2), Self.size, pixels: 40), mintedAt: 0, for: WindowId(2),
                     pinnedBy: nil)

        service.keep([CaptureTarget(id: WindowId(1), size: Self.size)], on: CaptureServiceTests.display)
        #expect(capturer.requests.isEmpty, "a still that fits is enough")

        let wider = Size(width: 1000, height: 600)
        service.keep([CaptureTarget(id: WindowId(2), size: wider)], on: CaptureServiceTests.display)
        #expect(capturer.requests.map { $0.map(\.id) } == [[WindowId(2)]])
        #expect(capturer.bases == [nil], "a film for no cover takes no base")

        capturer.send(WindowId(2), size: wider, pixels: 40)
        capturer.close()
        #expect(cache.surface(for: WindowId(2), at: wider) != nil)
        #expect(service.surface(for: WindowId(2)) == nil, "kept, and painted by no cover")
    }

    @Test func aStoreKeepingNoStillsFilmsNothing() {
        let (service, capturer, _, _) = CaptureServiceTests.service([1], mode: .exact)
        service.keep([CaptureTarget(id: WindowId(1), size: Self.size)], on: CaptureServiceTests.display)
        #expect(capturer.requests.isEmpty)
    }

    // Keeping the kept stills fresh

    @MainActor final class Clock {
        var now = Date(timeIntervalSince1970: 0)
        func advance(_ seconds: TimeInterval) { now += seconds }
    }

    /// The state a cover coming down leaves behind.
    static func kept(_ ids: [UInt64], mode: CoverMode = .immediateFresh)
        -> (CaptureService, Capturer, CaptureServiceTests.ManualScheduler, Clock, SurfaceCache) {
        let clock = Clock()
        let cache = SurfaceCache(keepsStills: true, reducer: .inline, now: { clock.now })
        for id in ids.map(WindowId.init) {
            cache.record(Capturer.surface(id, size, pixels: 40), mintedAt: 0, for: id, pinnedBy: nil)
        }
        let (service, capturer, scheduler, _) = CaptureServiceTests.service(ids, mode: mode, cache: cache)
        service.keep(ids.map { CaptureTarget(id: WindowId($0), size: size) }, on: CaptureServiceTests.display)
        return (service, capturer, scheduler, clock, cache)
    }

    @Test func immediateFreshFilmsTheKeptWindowsAgainOneAtATime() {
        let (service, capturer, scheduler, clock, cache) = Self.kept([1, 2])
        #expect(capturer.requests.isEmpty, "stills that fit need no film to be kept")

        clock.advance(CaptureService.refreshInterval)
        scheduler.fire()
        #expect(capturer.requests.map { $0.map(\.id) } == [[WindowId(1)]])
        #expect(capturer.bases == [nil], "a film for no cover takes no base")

        capturer.send(WindowId(1), size: Self.size, pixels: 40)
        capturer.close()
        #expect(capturer.requests.map { $0.map(\.id) } == [[WindowId(1)], [WindowId(2)]])
        capturer.send(WindowId(2), size: Self.size, pixels: 40)
        capturer.close()

        #expect(cache.age(of: WindowId(1)) == 0)
        #expect(cache.age(of: WindowId(2)) == 0)
        #expect(scheduler.scheduledDelays == [CaptureService.refreshInterval], "…and it goes round again")
        #expect(service.isIdle)
    }

    /// A still younger than half the interval is a cover's film or the last refresh's own, and is left.
    @Test func aYoungStillIsLeftAlone() {
        let (service, capturer, scheduler, clock, _) = Self.kept([1])
        clock.advance(CaptureService.refreshInterval / 2 - 0.1)
        withExtendedLifetime(service) { scheduler.fire() }
        #expect(capturer.requests.isEmpty)
        #expect(scheduler.scheduledDelays == [CaptureService.refreshInterval])
    }

    @Test func nothingIsRefreshedWithNobodyAtTheInput() {
        let (service, capturer, scheduler, clock, _) = Self.kept([1])
        service.secondsSinceInput = { CaptureService.refreshAttention }
        clock.advance(10 * CaptureService.refreshInterval)
        withExtendedLifetime(service) { scheduler.fire() }
        #expect(capturer.requests.isEmpty)
        #expect(scheduler.scheduledDelays == [CaptureService.refreshInterval])
    }

    /// A cover's batch is the latency anyone feels.
    @Test func aRefreshGivesWayToACover() {
        let (service, capturer, scheduler, clock, _) = Self.kept([1, 2])
        clock.advance(CaptureService.refreshInterval)
        scheduler.fire()
        service.capture([CaptureTarget(id: WindowId(2), size: Self.size)], feedback: Log().sink)
        capturer.send(WindowId(1), size: Self.size, pixels: 40, batch: 0)
        capturer.close(batch: 0)

        #expect(capturer.requests.map { $0.map(\.id) } == [[WindowId(1)], [WindowId(2)]],
                "the cover's batch, and no film after it")
        #expect(capturer.bases.last != nil)
    }

    /// A window gone to another workspace is parked, and filming it there would trade its stand-in
    /// for a sliver's.
    @Test func aNewSetReplacesTheLast() {
        let (service, capturer, scheduler, clock, _) = Self.kept([1])
        service.keep([], on: CaptureServiceTests.display)
        clock.advance(CaptureService.refreshInterval)
        withExtendedLifetime(service) { scheduler.fire() }
        #expect(capturer.requests.isEmpty)
        #expect(scheduler.scheduledDelays == [CaptureService.refreshInterval], "the clock ran, with nothing due")
    }

    @Test func onlyImmediateFreshRefreshes() {
        let (_, immediateCapturer, immediateScheduler, immediateClock, _) = Self.kept([1], mode: .immediate)
        immediateClock.advance(CaptureService.refreshInterval)
        #expect(immediateScheduler.scheduledDelays.isEmpty)
        immediateScheduler.fire()
        #expect(immediateCapturer.requests.isEmpty)

        let (service, capturer, scheduler, clock, _) = Self.kept([1])
        service.mode = .immediate
        clock.advance(CaptureService.refreshInterval)
        withExtendedLifetime(service) { scheduler.fire() }
        #expect(capturer.requests.isEmpty)
        #expect(scheduler.scheduledDelays.isEmpty)
    }

    // When a kept still may not stand in

    @Test func aStillFilmedAtAnotherSizeDoesNotStandIn() {
        let cache = Self.warm(WindowId(1), Size(width: 400, height: 600))
        let (service, capturer, _, log) = CaptureServiceTests.service([1], mode: .immediate,
                                                                     cache: cache)
        service.capture([CaptureTarget(id: WindowId(1), size: Self.size)], feedback: log.sink)

        capturer.sendBase()
        #expect(log.events.isEmpty)
        capturer.send(WindowId(1), size: Self.size)
        #expect(log.capturedIds == [WindowId(1)])
        #expect(Self.refreshed(log).isEmpty)
    }

    /// A reconfiguration moves every working area at once, so a window back at its old size would
    /// stand in with pixels of a desktop that no longer exists.
    @Test func aDisplayChangeDropsEveryKeptStill() {
        let cache = Self.warm(WindowId(1), Self.size)
        let (service, capturer, _, log) = CaptureServiceTests.service([1], mode: .immediate,
                                                                     cache: cache)
        service.forgetKeptStills()
        service.capture([CaptureTarget(id: WindowId(1), size: Self.size)], feedback: log.sink)

        capturer.sendBase()
        #expect(log.events.isEmpty, "nothing stood in, so the base alone acks nobody")
        capturer.send(WindowId(1), size: Self.size)
        #expect(log.capturedIds == [WindowId(1)])
        #expect(Self.refreshed(log).isEmpty, "…and a window that never stood in never refreshes")
    }

    @Test func anEmptyCacheIsSimplyTheOldLatency() {
        let (service, capturer, _, log) = CaptureServiceTests.service([1], mode: .immediate)
        service.capture([CaptureTarget(id: WindowId(1), size: Self.size)], feedback: log.sink)

        capturer.sendBase()
        #expect(log.events.isEmpty)
        capturer.send(WindowId(1), size: Self.size)
        #expect(log.capturedIds == [WindowId(1)])
    }

    @Test func exactNeverStandsIn() {
        let cache = Self.warm(WindowId(1), Self.size)
        let (service, capturer, _, log) = CaptureServiceTests.service([1], mode: .exact, cache: cache)
        service.capture([CaptureTarget(id: WindowId(1), size: Self.size)], feedback: log.sink)

        capturer.sendBase()
        #expect(log.events.isEmpty)
        #expect(service.surface(for: WindowId(1)) == nil)
        capturer.send(WindowId(1), size: Self.size)
        #expect(log.capturedIds == [WindowId(1)])
    }

    /// A still can land before its base in any mode; acking it could raise a one-window cover with no base.
    @Test func exactAlsoHoldsItsAcksForTheBase() {
        let (service, capturer, _, log) = CaptureServiceTests.service([1], mode: .exact)
        service.capture(windows: [WindowId(1)], feedback: log.sink)

        capturer.send(WindowId(1))
        #expect(log.events.isEmpty)
        capturer.sendBase()
        #expect(log.capturedIds == [WindowId(1)])
    }

    /// A stand-in buys the raise, not the transition; unfilmed, a window could show the same stale
    /// pixels for the daemon's life.
    @Test func aStoodInWindowIsStillCaptured() {
        let cache = Self.warm(WindowId(1), Self.size)
        let (service, capturer, _, log) = CaptureServiceTests.service([1], mode: .immediate,
                                                                     cache: cache)
        service.capture([CaptureTarget(id: WindowId(1), size: Self.size)], feedback: log.sink)

        #expect(capturer.requests.first?.map(\.id) == [WindowId(1)])
    }

    /// The head latency is when the batch stopped *blocking the raise*, not when it finished — and
    /// under `.immediate` the gap between those is the entire feature.
    @Test func theReportSeparatesTheGateFromTheBatch() {
        let cache = Self.warm(WindowId(1), Self.size)
        let (service, capturer, _, log) = CaptureServiceTests.service([1], mode: .immediate,
                                                                     cache: cache)
        var reports: [CaptureReport] = []
        service.onBatchResolved = { reports.append($0) }
        service.capture([CaptureTarget(id: WindowId(1), size: Self.size)], feedback: log.sink)

        capturer.sendBase()
        capturer.send(WindowId(1), size: Self.size)
        capturer.close()

        let report = reports[0]
        #expect(report.gate != nil)
        #expect(report.base != nil)
        #expect(report.gate! <= report.elapsed)
        #expect(report.standing == 1)                   // built from the kept still
    }

    /// `stoodIn` counts matches, not layers: a stand-in overtaken before the gate opened bought nothing.
    @Test func standInsOvertakenBeforeTheGateAreReportedAsNotStanding() {
        let cache = Self.warm(WindowId(1), Self.size)
        let (service, capturer, _, log) = CaptureServiceTests.service([1], mode: .immediate,
                                                                     cache: cache)
        var reports: [CaptureReport] = []
        service.onBatchResolved = { reports.append($0) }
        service.capture([CaptureTarget(id: WindowId(1), size: Self.size)], feedback: log.sink)

        capturer.send(WindowId(1), size: Self.size)
        capturer.sendBase()
        capturer.close()

        #expect(reports[0].stoodIn == 1)
        #expect(reports[0].standing == 0)
    }

    @Test func aBatchThatNeverOpensItsGateReportsNone() {
        let (service, capturer, scheduler, log) = CaptureServiceTests.service([1, 2], mode: .exact)
        service.capture(windows: [WindowId(1)], feedback: log.sink)
        capturer.answer(with: [WindowId(1)])
        var reports: [CaptureReport] = []
        service.onBatchResolved = { reports.append($0) }

        service.capture(windows: [WindowId(2)], feedback: log.sink)   // grows the cover, never answers
        scheduler.fire()

        #expect(reports[0].gate == nil)
        #expect(reports[0].timedOut)
    }

    // The seam between a cover's own pixels and the ones the next cover raises over

    /// Reducing again would fade a window that never re-enters a cold scope to nothing, one
    /// transition at a time.
    @Test func aPhotographStoodInAndReleasedAgainIsNotReducedTwice() {
        let cache = Self.warm(WindowId(1), Self.size)       // filmed at 40, kept at 10
        let (service, capturer, _, log) = CaptureServiceTests.service([1], mode: .immediate,
                                                                     cache: cache)
        #expect(cache.anySurface(for: WindowId(1))?.image.width == 10)

        service.capture([CaptureTarget(id: WindowId(1), size: Self.size)], feedback: log.sink)
        capturer.sendBase()
        service.discard(service.closeCover())

        #expect(cache.anySurface(for: WindowId(1))?.image.width == 10)
    }

    /// A cover's photographs are released by its own `discard` or, when a key is pressed inside the
    /// cross-fade, by the head batch that overtook it.
    @Test func theNextCoverStandsInWithTheFilmBeforeItOnEitherPath() {
        /// Two covers film the window, at 80 pixels and then 40, and a third raises over what they
        /// left. A store one film behind answers 20 where 10 is right.
        func standIn(fadingLate: Bool) -> Int? {
            let cache = SurfaceCache(keepsStills: true, reducer: .inline)
            let (service, capturer, _, log) = CaptureServiceTests.service([1], mode: .immediate,
                                                                          cache: cache)
            var fading: CoverToken?
            for (batch, pixels) in [80, 40].enumerated() {
                service.capture([CaptureTarget(id: WindowId(1), size: Self.size)], feedback: log.sink)
                // The previous cross-fade lands *after* the press that overtook it, so its `discard` is
                // refused by the generation guard and the release that counted was the head batch's own.
                if let fading { service.discard(fading) }
                capturer.sendBase(batch: batch)
                capturer.send(WindowId(1), size: Self.size, pixels: pixels, batch: batch)
                capturer.close(batch: batch)
                let token = service.closeCover()
                if fadingLate { fading = token } else { service.discard(token) }
            }
            service.capture([CaptureTarget(id: WindowId(1), size: Self.size)], feedback: log.sink)
            return service.surface(for: WindowId(1))?.image.width
        }

        #expect(standIn(fadingLate: false) == 10)       // the fade landed before the next press
        #expect(standIn(fadingLate: true) == 10)        // …and inside it
    }

    /// Otherwise a window pinned by one display's cover and stood in by another's is reduced again while
    /// the first is still showing it.
    @Test func aStandInDoesNotWriteTheStore() {
        let left = MonitorId(1), right = MonitorId(2)
        let cache = SurfaceCache(keepsStills: true, reducer: .inline)
        let a = Capturer(), b = Capturer(), log = Log()
        let service = CaptureService(registry: CaptureServiceTests.registry([1]),
                                     capturers: [(left, a), (right, b)],
                                     scheduler: CaptureServiceTests.ManualScheduler(),
                                     cache: cache, mode: .immediate, deadline: 0.25)

        service.capture([CaptureTarget(id: WindowId(1), size: Self.size)], on: left, feedback: log.sink)
        a.sendBase()
        a.send(WindowId(1), size: Self.size, pixels: 40)         // the left cover's own film
        #expect(service.surface(for: WindowId(1))?.image.width == 40)

        // The right display's cover stands the same photograph in — and never films it, so nothing
        // overtakes the stand-in.
        service.capture([CaptureTarget(id: WindowId(1), size: Self.size)], on: right, feedback: log.sink)
        b.sendBase()
        #expect(service.surface(for: WindowId(1))?.image.width == 40)

        service.discard(service.closeCover(on: left))
        #expect(service.surface(for: WindowId(1))?.image.width == 40, "the right cover is still showing it")

        service.discard(service.closeCover(on: right))
        #expect(cache.anySurface(for: WindowId(1))?.image.width == 10, "reduced once, by the last holder")
    }

    /// Nothing may paint it, but forgetting it would cost the next transition a capture.
    @Test func aPieceArrivingAfterItsBatchIsStillAPhotograph() {
        let cache = SurfaceCache(keepsStills: true, reducer: .inline)
        let (service, capturer, scheduler, log) = CaptureServiceTests.service([1], mode: .immediate,
                                                                             cache: cache)
        service.capture([CaptureTarget(id: WindowId(1), size: Self.size)], feedback: log.sink)
        scheduler.fire()
        capturer.send(WindowId(1), size: Self.size, pixels: 40)

        #expect(service.surface(for: WindowId(1)) == nil)
        service.capture([CaptureTarget(id: WindowId(1), size: Self.size)], feedback: log.sink)
        #expect(service.surface(for: WindowId(1))?.image.width == 10)
    }

    @Test func aPieceArrivingAfterItsCoverWasSupersededIsStillAPhotograph() {
        let cache = SurfaceCache(keepsStills: true, reducer: .inline)
        let (service, capturer, _, log) = CaptureServiceTests.service([1, 2], mode: .immediate,
                                                                     cache: cache)
        service.capture([CaptureTarget(id: WindowId(1), size: Self.size)], feedback: log.sink)
        _ = service.closeCover()
        service.capture([CaptureTarget(id: WindowId(2), size: Self.size)], feedback: log.sink)
        capturer.answer(with: [WindowId(2)], batch: 1)          // a whole new cover claims the display
        capturer.send(WindowId(1), size: Self.size, pixels: 40, batch: 0)   // …and batch 0 answers

        #expect(service.surface(for: WindowId(1)) == nil)
        service.discard(service.closeCover())
        service.capture([CaptureTarget(id: WindowId(1), size: Self.size)], feedback: log.sink)
        #expect(service.surface(for: WindowId(1))?.image.width == 10)
    }

    /// A film is dated by the batch that took it, not by when it landed, or a slow batch's piece would
    /// replace the film a newer cover raises over and be stretched into the window's new geometry.
    @Test func aSupersededFilmDoesNotReplaceTheOneTheCoverIsShowing() {
        let cache = SurfaceCache(keepsStills: true, reducer: .inline)
        let (service, capturer, _, log) = CaptureServiceTests.service([1], mode: .immediate,
                                                                     cache: cache)
        // A cover opens and its capturer goes slow: the film of the window is still out.
        service.capture([CaptureTarget(id: WindowId(1), size: Self.size)], feedback: log.sink)
        capturer.sendBase(batch: 0)
        _ = service.closeCover()

        // A press inside the cross-fade opens the next cover, which films the window itself.
        service.capture([CaptureTarget(id: WindowId(1), size: Self.size)], feedback: log.sink)
        capturer.sendBase(batch: 1)
        capturer.send(WindowId(1), size: Self.size, pixels: 40, batch: 1)
        #expect(service.surface(for: WindowId(1))?.image.width == 40)

        // …and only now does the first batch answer, with the window at the size it has left behind.
        capturer.send(WindowId(1), size: Size(width: 123, height: 45), pixels: 80, batch: 0)

        #expect(service.surface(for: WindowId(1))?.image.width == 40, "the newer film stands")
        #expect(service.surface(for: WindowId(1))?.frame.width == Self.size.width,
                "…so the raise builds its layer at the geometry it is placing")
    }

    @Test func theReportCountsTheStandIns() {
        let cache = Self.warm(WindowId(1), Self.size)
        let (service, capturer, _, log) = CaptureServiceTests.service([1, 2], mode: .immediate,
                                                                     cache: cache)
        var reports: [CaptureReport] = []
        service.onBatchResolved = { reports.append($0) }
        service.capture([CaptureTarget(id: WindowId(1), size: Self.size),
                         CaptureTarget(id: WindowId(2), size: Self.size)], feedback: log.sink)
        capturer.answer(with: [WindowId(1), WindowId(2)])

        #expect(reports.count == 1)
        #expect(reports[0].windows == 2)
        #expect(reports[0].stoodIn == 1)
        #expect(reports[0].missing == 0)
    }
}

@Suite @MainActor struct SurfaceCacheTests {

    typealias Capturer = CaptureServiceTests.ManualCapturer

    /// A still 4 points wide would reduce to one, so these are big enough to survive the ratio.
    static func surface(_ id: UInt64, width: Int = 400, height: Int = 300,
                        radius: Double? = 12, isAtRest: Bool = true, isWhole: Bool = true) -> CapturedSurface {
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue
                                    | CGBitmapInfo.byteOrder32Little.rawValue)!
        context.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return CapturedSurface(image: context.makeImage()!,
                               frame: Rect(x: 0, y: 0, width: Double(width), height: Double(height)),
                               corner: radius.map { CornerReading(radius: $0, isAtRest: isAtRest) },
                               isWhole: isWhole)
    }

    // The reduction lands later

    @MainActor final class ManualReducer {
        private var pending: [(CapturedSurface, @MainActor @Sendable (CapturedSurface?) -> Void)] = []
        var reducer: Reducer { Reducer { [self] surface, done in pending.append((surface, done)) } }
        var inFlight: Int { pending.count }

        func land() {
            let due = pending
            pending.removeAll()
            for (surface, done) in due { done(SurfaceCache.reduced(surface)) }
        }
    }

    /// Between release and reduction the store serves the full photograph, and the budget doesn't count it.
    @Test func aReleaseIsImmediateAndItsReductionLandsLater() {
        let manual = ManualReducer()
        let cache = SurfaceCache(keepsStills: true, reducer: manual.reducer)
        cache.record(Self.surface(1), mintedAt: 1, for: WindowId(1), pinnedBy: MonitorId(1))

        cache.unpin(MonitorId(1))
        #expect(cache.pinnedSurface(for: WindowId(1)) == nil)
        #expect(cache.anySurface(for: WindowId(1))?.image.width == 400)
        #expect(cache.byteCount == 0)
        #expect(manual.inFlight == 1)

        manual.land()
        #expect(cache.anySurface(for: WindowId(1))?.image.width == 100)
        #expect(cache.byteCount > 0)
    }

    @Test func aReductionIsTakenOnlyByTheFilmItWasMadeFrom() {
        let manual = ManualReducer()
        let cache = SurfaceCache(keepsStills: true, reducer: manual.reducer)
        cache.record(Self.surface(1), mintedAt: 1, for: WindowId(1), pinnedBy: MonitorId(1))
        cache.unpin(MonitorId(1))

        cache.record(Self.surface(1, width: 800, height: 600), mintedAt: 2, for: WindowId(1),
                     pinnedBy: nil)
        #expect(manual.inFlight == 2)
        manual.land()                                   // the older reduction lands first

        #expect(cache.anySurface(for: WindowId(1))?.image.width == 200)
    }

    @Test func aPhotographPinnedAgainBeforeItsReductionLandsStaysWhole() {
        let manual = ManualReducer()
        let cache = SurfaceCache(keepsStills: true, reducer: manual.reducer)
        cache.record(Self.surface(1), mintedAt: 1, for: WindowId(1), pinnedBy: MonitorId(1))
        cache.unpin(MonitorId(1))

        cache.pin(WindowId(1), to: MonitorId(1))
        manual.land()
        #expect(cache.pinnedSurface(for: WindowId(1))?.image.width == 400)

        cache.unpin(MonitorId(1))
        manual.land()
        #expect(cache.anySurface(for: WindowId(1))?.image.width == 100)
    }

    // Who wants a still kept

    static func kept(_ id: WindowId, at size: Size) -> SurfaceCache {
        let cache = SurfaceCache(keepsStills: true, reducer: .inline)
        cache.record(Capturer.surface(id, size, pixels: 40), mintedAt: 0, for: id, pinnedBy: nil)
        return cache
    }

    /// `CoverMode.immediate` and a preview guide drawing stills each want one; off, the last cover to
    /// let go forgets the photograph instead of reducing it.
    @Test func aCoverKeepsItsPhotographOnlyWhenSomethingWantsIt() {
        func kept(_ keepsStills: Bool) -> Int {
            let cache = SurfaceCache(keepsStills: keepsStills, reducer: .inline)
            let (service, capturer, _, log) = CaptureServiceTests.service([1], cache: cache)
            service.capture(windows: [WindowId(1)], feedback: log.sink)
            capturer.sendBase()
            capturer.send(WindowId(1), pixels: 40)       // big enough to survive the reduction
            capturer.close()
            service.discard(service.closeCover())
            return cache.count
        }
        #expect(kept(true) == 1)
        #expect(kept(false) == 0)
    }

    /// At a guide's scale staleness is invisible and a hole is not, so a guide takes a still whatever
    /// size it was filmed at.
    @Test func theSizeAgnosticReadIgnoresAMatchTheCoverWouldRefuse() {
        let cache = Self.kept(WindowId(1), at: Size(width: 800, height: 600))

        #expect(cache.surface(for: WindowId(1), at: Size(width: 400, height: 600)) == nil)
        #expect(cache.anySurface(for: WindowId(1)) != nil)
        #expect(cache.anySurface(for: WindowId(2)) == nil)
    }

    @Test func aStillIsReturnedOnlyAtTheSizeItWasFilmedAt() {
        let cache = Self.kept(WindowId(1), at: Size(width: 800, height: 600))

        #expect(cache.surface(for: WindowId(1), at: Size(width: 800, height: 600)) != nil)
        #expect(cache.surface(for: WindowId(1), at: Size(width: 400, height: 600)) == nil)
        #expect(cache.surface(for: WindowId(1), at: Size(width: 800, height: 300)) == nil)
        #expect(cache.surface(for: WindowId(2), at: Size(width: 800, height: 600)) == nil)
    }

    /// AX and ScreenCaptureKit describe one rectangle to different precisions, so an exact comparison
    /// would miss on windows that never changed. The same slack the identity join allows.
    @Test func roundingBetweenTheTwoSubsystemsStillMatches() {
        let cache = Self.kept(WindowId(1), at: Size(width: 800, height: 600))

        #expect(cache.surface(for: WindowId(1), at: Size(width: 801, height: 599)) != nil)
        #expect(cache.surface(for: WindowId(1), at: Size(width: 805, height: 600)) == nil)
    }

    @Test func positionIsNotPartOfTheMatch() {
        let cache = SurfaceCache(keepsStills: true, reducer: .inline)
        let filmed = Capturer.surface(WindowId(1), Size(width: 800, height: 600), pixels: 40)
        cache.record(CapturedSurface(image: filmed.image,
                                     frame: Rect(x: 4000, y: 12, width: 800, height: 600)),
                     mintedAt: 1, for: WindowId(1), pinnedBy: nil)

        #expect(cache.surface(for: WindowId(1), at: Size(width: 800, height: 600)) != nil)
    }

    @Test func aReducedStillIsSmallerAndKeepsWhatTheLayerNeeds() throws {
        let full = Self.surface(1, width: 400, height: 300)
        let small = try #require(SurfaceCache.reduced(full))

        #expect(small.image.width == 100)               // 400 × 0.25
        #expect(small.image.height == 75)
        // The frame is in *points* and describes the window, not the raster — so it does not shrink.
        #expect(small.frame == full.frame)
        // Carried, never re-measured: `measuredCorner` inverts an alpha deficit against the scale
        // the still was filmed at, and this image is no longer at it.
        #expect(small.corner == CornerReading(radius: 12, isAtRest: true))
    }

    /// `WindowAnimation.stretch` derives the layer's drop shadow from the alpha outside its corners.
    @Test func reductionKeepsAnAlphaChannel() throws {
        let small = try #require(SurfaceCache.reduced(Self.surface(1)))
        let alpha = small.image.alphaInfo
        #expect(alpha == .premultipliedFirst || alpha == .premultipliedLast || alpha == .first
                    || alpha == .last)
    }

    /// A copy that is neither affordable nor visibly stale is worth less than the miss it becomes.
    @Test func aStillThatCannotShrinkIsNotKept() {
        #expect(SurfaceCache.reduced(Self.surface(1, width: 1, height: 1)) == nil)
        #expect(SurfaceCache.reduced(Self.surface(1), by: 1.0) == nil)
    }

    @Test func theOldestStillsAreDroppedAtTheBudget() throws {
        let one = try #require(SurfaceCache.reduced(Self.surface(1)))
        let cache = SurfaceCache(budget: 2 * one.image.height * one.image.bytesPerRow,
                                 keepsStills: true, reducer: .inline)

        cache.record(Self.surface(1), mintedAt: 1, for: WindowId(1), pinnedBy: nil)
        cache.record(Self.surface(2), mintedAt: 2, for: WindowId(2), pinnedBy: nil)
        #expect(cache.count == 2)

        cache.record(Self.surface(3), mintedAt: 3, for: WindowId(3), pinnedBy: nil)
        #expect(cache.count == 2)
        #expect(cache.surface(for: WindowId(1), at: one.frame.size) == nil)
        #expect(cache.surface(for: WindowId(2), at: one.frame.size) != nil)
        #expect(cache.surface(for: WindowId(3), at: one.frame.size) != nil)
    }

    @Test func keepingAWindowTwiceDoesNotDoubleCountIt() {
        let cache = SurfaceCache(keepsStills: true, reducer: .inline)
        cache.record(Self.surface(1), mintedAt: 1, for: WindowId(1), pinnedBy: nil)
        let after = cache.byteCount

        cache.record(Self.surface(1), mintedAt: 2, for: WindowId(1), pinnedBy: nil)
        #expect(cache.count == 1)
        #expect(cache.byteCount == after)
    }

    /// Dropping it would blank a layer in a live cover; the budget is over what may be dropped.
    @Test func evictionSkipsThePhotographsACoverIsShowing() throws {
        let one = try #require(SurfaceCache.reduced(Self.surface(1)))
        let budget = one.image.height * one.image.bytesPerRow
        let cache = SurfaceCache(budget: budget, keepsStills: true, reducer: .inline)
        cache.record(Self.surface(1), mintedAt: 1, for: WindowId(1), pinnedBy: MonitorId(1))  // a cover's own

        for id in UInt64(2)...4 {
            cache.record(Self.surface(id), mintedAt: Int(id), for: WindowId(id), pinnedBy: nil)
        }

        #expect(cache.pinnedSurface(for: WindowId(1)) != nil)
        #expect(cache.pinnedSurface(for: WindowId(1))?.image.width == 400)
        #expect(cache.count == 2)
        #expect(cache.byteCount == budget)
    }

    /// The film the store keeps is the one a later stand-in raises over.
    @Test func theOlderOfTwoLateFilmsLosesWhicheverOrderTheyLandIn() {
        func held(newerFirst: Bool) -> Double? {
            let cache = SurfaceCache(keepsStills: true, reducer: .inline)
            let older = (Self.surface(1, width: 400, height: 300), 7)
            let newer = (Self.surface(1, width: 800, height: 600), 9)
            for (surface, mint) in newerFirst ? [newer, older] : [older, newer] {
                cache.record(surface, mintedAt: mint, for: WindowId(1), pinnedBy: nil)
            }
            return cache.anySurface(for: WindowId(1))?.frame.width
        }

        #expect(held(newerFirst: false) == 800)
        #expect(held(newerFirst: true) == 800)
    }

    /// A cover answered late may paint what the store holds, a better photograph than the one it
    /// arrived with.
    @Test func anOvertakenFilmStillRecordsItsEntitlement() {
        let cache = SurfaceCache(keepsStills: true, reducer: .inline)
        cache.record(Self.surface(1, width: 800, height: 600), mintedAt: 9, for: WindowId(1),
                     pinnedBy: nil)
        #expect(cache.pinnedSurface(for: WindowId(1)) == nil)

        cache.record(Self.surface(1, width: 400, height: 300), mintedAt: 7, for: WindowId(1),
                     pinnedBy: MonitorId(1))

        #expect(cache.pinnedSurface(for: WindowId(1))?.frame.width == 800, "the newer film, and painted")
        #expect(cache.byteCount == 0, "…pinned, so the budget is no longer about it")
    }

    /// Bouncing focus between two columns wider than half the viewport films each whole as it leaves
    /// and holed as it returns.
    @Test func aHoledFilmLosesToAWholeOneTheSameSize() {
        let cache = SurfaceCache(keepsStills: true, reducer: .inline)
        cache.record(Self.surface(1), mintedAt: 1, for: WindowId(1), pinnedBy: nil)

        let took = cache.record(Self.surface(1, isWhole: false), mintedAt: 2, for: WindowId(1),
                                pinnedBy: nil)

        #expect(took == false)
        #expect(cache.anySurface(for: WindowId(1))?.isWhole == true, "the whole film is still the one held")
    }

    /// Or a column left hanging off the edge would stand in with its last whole film for good.
    @Test func aWholeFilmPastItsShelfLifeLosesToANewerHoledOne() {
        var clock = Date(timeIntervalSince1970: 0)
        let cache = SurfaceCache(keepsStills: true, reducer: .inline, now: { clock })
        cache.record(Self.surface(1), mintedAt: 1, for: WindowId(1), pinnedBy: nil)

        clock += SurfaceCache.wholeShelfLife - 1
        #expect(!cache.record(Self.surface(1, isWhole: false), mintedAt: 2, for: WindowId(1), pinnedBy: nil))

        clock += 2
        #expect(cache.record(Self.surface(1, isWhole: false), mintedAt: 3, for: WindowId(1), pinnedBy: nil))
        #expect(cache.anySurface(for: WindowId(1))?.isWhole == false)
    }

    @Test func aDroppedPhotographIsGone() {
        let cache = SurfaceCache(keepsStills: true, reducer: .inline)
        cache.record(Self.surface(1), mintedAt: 1, for: WindowId(1), pinnedBy: MonitorId(1))
        cache.drop(WindowId(1))
        #expect(cache.anySurface(for: WindowId(1)) == nil)
        #expect(cache.surface(for: WindowId(1), at: Self.surface(1).frame.size) == nil)
    }

    /// A whole film of the wrong size stands in for nothing, so holding it leaves the cover with neither.
    @Test func aHoledFilmOfANewSizeIsTakenAnyway() {
        let cache = SurfaceCache(keepsStills: true, reducer: .inline)
        cache.record(Self.surface(1, width: 400, height: 300), mintedAt: 1, for: WindowId(1),
                     pinnedBy: nil)

        let took = cache.record(Self.surface(1, width: 800, height: 600, isWhole: false), mintedAt: 2,
                                for: WindowId(1), pinnedBy: nil)

        #expect(took)
        #expect(cache.anySurface(for: WindowId(1))?.frame.width == 800)
    }

    /// A cover with no photograph at all shows the base through where the window was.
    @Test func aHoledFilmIsTakenWithNothingBetterHeld() {
        let cache = SurfaceCache(keepsStills: true, reducer: .inline)

        #expect(cache.record(Self.surface(1, isWhole: false), mintedAt: 1, for: WindowId(1),
                             pinnedBy: nil))
        #expect(cache.anySurface(for: WindowId(1)) != nil)

        let second = Self.surface(1, radius: 17, isWhole: false)
        #expect(cache.record(second, mintedAt: 2, for: WindowId(1), pinnedBy: nil))
        #expect(cache.corner(of: WindowId(1))?.radius == 17, "the newer of two holed films")
    }

    /// Declining the pixels is not declining the entitlement.
    @Test func aHoledFilmStillRecordsItsEntitlement() {
        let cache = SurfaceCache(keepsStills: true, reducer: .inline)
        cache.record(Self.surface(1), mintedAt: 1, for: WindowId(1), pinnedBy: nil)
        #expect(cache.pinnedSurface(for: WindowId(1)) == nil)

        cache.record(Self.surface(1, isWhole: false), mintedAt: 2, for: WindowId(1),
                     pinnedBy: MonitorId(1))

        #expect(cache.pinnedSurface(for: WindowId(1))?.isWhole == true, "the whole film, and painted")
    }

    /// Carried rather than re-read off a quarter-size copy.
    @Test func theReductionCarriesWhetherTheStillIsWhole() {
        let holed = Self.surface(1, isWhole: false)
        #expect(SurfaceCache.reduced(holed)?.isWhole == false)
        #expect(SurfaceCache.reduced(Self.surface(1))?.isWhole == true)
    }

    @Test func aRadiusOutlivesThePhotographItWasMeasuredOff() {
        let cache = SurfaceCache(keepsStills: false, reducer: .inline)
        cache.record(Self.surface(1, radius: 17), mintedAt: 1, for: WindowId(1), pinnedBy: MonitorId(1))
        cache.unpin(MonitorId(1))

        #expect(cache.anySurface(for: WindowId(1)) == nil)
        #expect(cache.corner(of: WindowId(1))?.radius == 17)
        #expect(cache.corner(of: WindowId(2))?.radius == nil)
    }

    /// Recency is the radius's own, because its photograph may be gone.
    @Test func aRadiusIsReplacedOnlyByALaterMeasurement() {
        let cache = SurfaceCache(keepsStills: false, reducer: .inline)
        cache.record(Self.surface(1, radius: 17), mintedAt: 9, for: WindowId(1), pinnedBy: nil)
        cache.record(Self.surface(1, radius: nil), mintedAt: 10, for: WindowId(1), pinnedBy: nil)
        cache.record(Self.surface(1, radius: 12), mintedAt: 7, for: WindowId(1), pinnedBy: nil)
        #expect(cache.corner(of: WindowId(1))?.radius == 17)

        cache.record(Self.surface(1, radius: 0), mintedAt: 11, for: WindowId(1), pinnedBy: nil)
        #expect(cache.corner(of: WindowId(1))?.radius == 0)
    }

    @Test func aReadingAtRestOutranksAnyTakenAnimating() {
        let cache = SurfaceCache(keepsStills: false, reducer: .inline)
        cache.record(Self.surface(1, radius: 17.04, isAtRest: false), mintedAt: 1, for: WindowId(1),
                     pinnedBy: nil)
        #expect(cache.corner(of: WindowId(1)) == CornerReading(radius: 17.04, isAtRest: false))
        cache.record(Self.surface(1, radius: 17.1, isAtRest: false), mintedAt: 3, for: WindowId(1),
                     pinnedBy: nil)
        cache.record(Self.surface(1, radius: 16, isAtRest: false), mintedAt: 2, for: WindowId(1),
                     pinnedBy: nil)
        #expect(cache.corner(of: WindowId(1))?.radius == 17.1, "the newer batch, not the later arrival")

        // Slower to land than the opening still after it, and the window's corner all the same.
        cache.record(Self.surface(1, radius: 17.15), mintedAt: 2, for: WindowId(1), pinnedBy: nil)
        cache.record(Self.surface(1, radius: 27, isAtRest: false), mintedAt: 4, for: WindowId(1),
                     pinnedBy: nil)
        #expect(cache.corner(of: WindowId(1)) == CornerReading(radius: 17.15, isAtRest: true))
    }

    @Test func theReductionCarriesWhetherTheWindowWasAtRest() {
        #expect(SurfaceCache.reduced(Self.surface(1, isAtRest: false))?.corner?.isAtRest == false)
        #expect(SurfaceCache.reduced(Self.surface(1))?.corner?.isAtRest == true)
    }

    /// A radius is in points and belongs to the window, so it outlives a display change.
    @Test func clearingDropsEverythingNoCoverIsShowing() {
        let cache = SurfaceCache(keepsStills: true, reducer: .inline)
        cache.record(Self.surface(1), mintedAt: 1, for: WindowId(1), pinnedBy: nil)
        cache.record(Self.surface(2), mintedAt: 2, for: WindowId(2), pinnedBy: MonitorId(1))
        cache.removeAll()

        #expect(cache.count == 1)
        #expect(cache.pinnedSurface(for: WindowId(2)) != nil)
        #expect(cache.byteCount == 0)
        #expect(cache.corner(of: WindowId(1))?.radius == 12)
    }
}

@Suite @MainActor struct MultiDisplayCaptureTests {

    typealias ManualCapturer = CaptureServiceTests.ManualCapturer
    typealias ManualScheduler = CaptureServiceTests.ManualScheduler
    typealias EventLog = CaptureServiceTests.EventLog
    static let left = MonitorId(1), right = MonitorId(2)

    static func service() -> (CaptureService, ManualCapturer, ManualCapturer, EventLog) {
        let a = ManualCapturer(), b = ManualCapturer()
        let service = CaptureService(registry: CaptureServiceTests.registry([1, 2]),
                                     capturers: [(left, a), (right, b)],
                                     scheduler: ManualScheduler(), deadline: 0.25)
        return (service, a, b, EventLog())
    }

    /// An `SCShareableContent` fetch is a window-server round trip at the head of a transition.
    @Test func aBatchAsksOnlyTheDisplayItsCoverIsOver() {
        let (service, a, b, log) = Self.service()
        service.capture(windows: [WindowId(1), WindowId(2)], on: Self.left, feedback: log.sink)

        #expect(a.requests.last?.map(\.id) == [WindowId(1), WindowId(2)])
        #expect(a.baseRequested == [true])
        #expect(b.requests.isEmpty)
    }

    /// Each display's capturer carries the backing scale a cross-display move needs.
    @Test func aCoverOnTheSecondDisplayIsFilmedByTheSecondCapturer() {
        let (service, a, b, log) = Self.service()
        service.capture(windows: [WindowId(1)], on: Self.right, feedback: log.sink)

        #expect(b.requests.last?.map(\.id) == [WindowId(1)])
        #expect(b.baseRequested == [true])
        #expect(a.requests.isEmpty)
    }

    /// A cover raised before its base would show its display's black fill.
    @Test func noAckLeavesTheBatchUntilItsOwnBaseHasLanded() {
        let (service, a, _, log) = Self.service()
        service.capture(windows: [WindowId(1)], on: Self.left, feedback: log.sink)

        a.send(WindowId(1))
        #expect(log.events.isEmpty)

        a.sendBase()
        #expect(log.events == [.captureReady(WindowId(1))])
        #expect(service.base(of: Self.left) != nil)
        #expect(service.base(of: Self.right) == nil)
    }

    @Test func aHeadBatchMissingItsBaseAbandonsOnlyItsOwnCover() {
        let (service, a, b, log) = Self.service()
        service.capture(windows: [WindowId(1)], on: Self.left, feedback: log.sink)
        a.answer(with: [WindowId(1)])

        let second = EventLog()
        service.capture(windows: [WindowId(2)], on: Self.right, feedback: second.sink)
        b.send(WindowId(2))
        b.close()

        #expect(second.events == [.coverUnavailable(Self.right)])
        #expect(service.base(of: Self.right) == nil)
        #expect(service.base(of: Self.left) != nil)
        #expect(service.surface(for: WindowId(1)) != nil)
    }

    /// A window can be owed by two covers, so the release is per owner rather than a sweep.
    @Test func closingOneCoverLeavesTheOtherDisplaysStillsAlone() {
        let (service, a, b, log) = Self.service()
        service.capture(windows: [WindowId(1)], on: Self.left, feedback: log.sink)
        a.answer(with: [WindowId(1)])
        service.capture(windows: [WindowId(2)], on: Self.right, feedback: log.sink)
        b.answer(with: [WindowId(2)])

        service.discard(service.closeCover(on: Self.left))
        #expect(service.surface(for: WindowId(1)) == nil)
        #expect(service.surface(for: WindowId(2)) != nil)
        #expect(service.base(of: Self.right) != nil)
    }

    @Test func aStillTwoCoversShareOutlivesTheFirstOfThem() {
        let (service, a, b, log) = Self.service()
        service.capture(windows: [WindowId(1)], on: Self.left, feedback: log.sink)
        a.answer(with: [WindowId(1)])
        service.capture(windows: [WindowId(1)], on: Self.right, feedback: log.sink)
        b.answer(with: [WindowId(1)])

        service.discard(service.closeCover(on: Self.left))
        #expect(service.surface(for: WindowId(1)) != nil)
        service.discard(service.closeCover(on: Self.right))
        #expect(service.surface(for: WindowId(1)) == nil)
    }

    @Test func aDepartedDisplayIsNotOwedABaseItCannotProduce() {
        let (service, _, b, log) = Self.service()
        service.isAttached = { $0 == Self.left }
        service.capture(windows: [WindowId(1)], on: Self.right, feedback: log.sink)

        #expect(b.requests.isEmpty)
        #expect(log.events == [.coverUnavailable(Self.right)])
    }

    @Test func growingACoverTakesNoBaseAndStillResolves() {
        let (service, a, _, log) = Self.service()
        service.capture(windows: [WindowId(1)], on: Self.left, feedback: log.sink)
        a.answer(with: [WindowId(1)])

        let growth = EventLog()
        service.capture(windows: [WindowId(2)], on: Self.left, feedback: growth.sink)
        #expect(a.baseRequested == [true, false])
        a.send(WindowId(2), batch: 1)
        #expect(growth.events == [.captureReady(WindowId(2))])
    }

    @Test func aCoverSessionIsPerDisplay() {
        let (service, a, b, log) = Self.service()
        service.capture(windows: [WindowId(1)], on: Self.left, feedback: log.sink)
        a.answer(with: [WindowId(1)])
        service.capture(windows: [WindowId(2)], on: Self.right, feedback: log.sink)
        b.answer(with: [WindowId(2)])

        service.capture(windows: [WindowId(1)], on: Self.left, feedback: log.sink)
        #expect(a.baseRequested == [true, false])
        #expect(b.baseRequested == [true])
    }

    // Hot-plug — the capturers changing under a live store

    @Test func aCapturerAddedForANewDisplayTakesItsOwnBatches() {
        let (service, a, _, log) = Self.service()
        let arriving = ManualCapturer()
        service.setCapturers([(Self.left, a), (MonitorId(3), arriving)])

        service.capture(windows: [WindowId(1)], on: MonitorId(3), feedback: log.sink)
        #expect(arriving.requests.last?.map(\.id) == [WindowId(1)])
        #expect(a.requests.isEmpty)
    }

    /// Or a re-plugged id at a new resolution would raise its first cover over the desktop as it was.
    @Test func aRetiredDisplayLosesItsBaseAndItsOpenCover() {
        let (service, a, b, log) = Self.service()
        service.capture(windows: [WindowId(1)], on: Self.left, feedback: log.sink)
        a.answer(with: [WindowId(1)])
        #expect(service.base(of: Self.left) != nil)

        service.setCapturers([(Self.right, b)])
        #expect(service.base(of: Self.left) == nil)

        service.setCapturers([(Self.left, a), (Self.right, b)])
        service.capture(windows: [WindowId(2)], on: Self.left, feedback: EventLog().sink)
        #expect(a.baseRequested == [true, true])
    }

    @Test func aStillTheOtherDisplayIsStillShowingSurvivesTheRetirement() {
        let (service, a, b, log) = Self.service()
        service.capture(windows: [WindowId(1)], on: Self.left, feedback: log.sink)
        a.answer(with: [WindowId(1)])
        service.capture(windows: [WindowId(1)], on: Self.right, feedback: log.sink)
        b.answer(with: [WindowId(1)])

        service.setCapturers([(Self.right, b)])
        #expect(service.surface(for: WindowId(1)) != nil)
    }
}

/// A scan adopting a desktop asks for a batch per window before the cover is up, so the opening batch's
/// base cuts all of them.
@Suite struct BaseCutTests {

    @Test func anOpeningBatchCutsEveryBatchThatGrowsItInTheSameTurn() {
        let cuts = baseCuts([([1], true), ([2], false), ([3, 4], false)])
        #expect(cuts == [[1, 2, 3, 4], [], []])
    }

    /// A batch asked for ahead of the opening one belongs to a cover already up, and a second opening
    /// batch is a second cover: neither is the first base's to cut.
    @Test func aBaseCutsOnlyItsOwnCover() {
        let cuts = baseCuts([([1], false), ([2], true), ([3], false), ([4], true), ([5], false)])
        #expect(cuts == [[], [2, 3], [], [4, 5], []])
    }

    @Test func aTurnWithNoOpeningBatchCutsNothing() {
        #expect(baseCuts([([1], false), ([2], false)]) == [[], []])
        #expect(baseCuts([]).isEmpty)
    }
}

/// At a size no still was ever filmed at, so nothing kept can stand in.
extension CaptureService {
    func capture(windows ids: [WindowId], on monitor: MonitorId = MonitorId(1),
                 feedback: EventSink) {
        capture(ids.map { CaptureTarget(id: $0, size: .zero) }, on: monitor, feedback: feedback)
    }

    func capture(_ targets: [CaptureTarget], feedback: EventSink) {
        capture(targets, on: MonitorId(1), feedback: feedback)
    }

    func closeCover() -> CoverToken { closeCover(on: MonitorId(1)) }
}

@Suite @MainActor struct WindowCardTests {

    /// `0` is `kCGWindowSharingNone`.
    @Test func aWindowKeptOutOfCaptureIsReadAsOne() {
        let key = kCGWindowSharingState as String
        #expect(refusesCapture([key: 0]))
        #expect(!refusesCapture([key: 1]))
        #expect(!refusesCapture([:]))
    }

    @Test func aCardIsTheWindowsFrameOpaqueInsideItsCorners() throws {
        let card = try #require(WindowCard.image(size: Size(width: 460, height: 260), scale: 2,
                                                 title: "Sign In Required", app: nil))
        #expect(card.width == 920 && card.height == 520)
        #expect(Self.alpha(of: card, x: 460, y: 260) == 255)
        #expect(Self.alpha(of: card, x: 0, y: 0) == 0)
        #expect(CapturedSurface.measuredWhole(of: card))
        // Cut at the radius every plane uses for a corner nothing has read, so a stand-in of it fits.
        let corner = try #require(CapturedSurface.measuredCorner(of: card, scale: 2))
        #expect(abs(corner.radius - Double(WindowCard.radius)) < 1.5)
    }

    @Test func aWindowWithNoAreaHasNoCard() {
        #expect(WindowCard.image(size: Size(width: 0, height: 200), scale: 2, title: "x", app: nil) == nil)
        #expect(WindowCard.image(size: Size(width: 200, height: 200), scale: 0, title: "x", app: nil) == nil)
    }

    @Test func aCardTooShortForItsIconStillStandsIn() throws {
        let strip = try #require(WindowCard.image(size: Size(width: 300, height: 30), scale: 2,
                                                  title: "Sign In Required", app: .current))
        #expect(Self.alpha(of: strip, x: 300, y: 30) == 255)
    }

    private static func alpha(of image: CGImage, x: Int, y: Int) -> UInt8 {
        var pixel = [UInt8](repeating: 0, count: 4)
        let context = CGContext(data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                space: CGColorSpaceCreateDeviceRGB(),
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.draw(image, in: CGRect(x: -x, y: y - image.height + 1, width: image.width, height: image.height))
        return pixel[3]
    }
}
